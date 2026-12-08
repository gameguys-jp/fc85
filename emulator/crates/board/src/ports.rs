//! Data Fabric のポートの側の部品（仕様書 §05・§06、fabric.md §08）。
//!
//! 段階 2 の最初に作ったもの：
//! - port 0：Staging RAM 64 KiB。番地は byte。16 bit のアクセスは bit 0 を無視し、8 bit のアクセスは
//!   偶数番地が上位バイト（big-endian。DR-046 (3)）。CPU の側との時分割は数えない（Fabric は S の
//!   スロットだけで使う）。
//! - port 2：DOC 子基板がないときの本体 DAC の FIFO（64×16）。
//! - port 3・4：DSP の入力・出力の FIFO（64×16）。port 5：ADPCM の入力の FIFO（64×8）。
//! - port 6・7：Temporal RAM 64 KiB の書込み・読出し。ポインタは独立で、64 KiB で回る。
//! - port 9：文字 ROM 32 KiB。bit 15 を無視する。
//! - port 10：音声入力の FIFO（64×8。拡張基板があるとき）。
//! - port 8：映像入力基板（拡張）の Capture RAM の読む側の面（`capture`。DR-209）。`modules` の bit 8 が
//!   基板のあるなし。入力の V 同期は、ケーブルで本体の出力を戻したとき本体のフィールドの頭。
//!
//! - port 1：ACRTC の DMA。ACRTC と VRAM は `acrtc`（`AcrtcBridge`）が持ち、スロットごとに進める。
//! - 音声クロック（TRIGGER 3）と、DOC 子基板がないときの本体 DAC（port 2 の FIFO を読む）。`audio`。
//! - ADPCM のアダプタ（port 5 の FIFO を MSM5205 へ。TRIGGER 5 の V̄C̄K̄）。`adpcm`。
//! - DSP のアダプタ（port 3・4 の FIFO と TMS32010、プログラム RAM）。`dsp`。
//! - DOC 子基板（`doc` が true のとき）：ES5503 と波形 RAM、port 2 のアダプタ P2A。`doc`（`DocBoard`）。
//!   68000 から DOC の窓へのバスサイクルは `doc_host_begin`（段階 3 のブリッジ）。
//!
//! まだないもの（`ready` は 0、アクセスは何もしない）：port 11〜15（拡張）。

use crate::acrtc::AcrtcBridge;
use crate::adpcm::AdpcmPort;
use crate::audio::{AudioClock, DAC_SIGMA, MainDac};
use crate::capture::{Capture, Source};
use crate::doc::{self, DocBoard, HostDone};
use crate::dsp::DspPort;
use crate::fabric::{Access, Dir, HostReply, PortReply, Ports};
use crate::fifo::Fifo;
use fc85_core::time::{SLOT, Time};
use serde::{Deserialize, Serialize};

/// Temporal RAM（HM6264×8、8 bit。仕様書 §05・§07、DR-031、DR-067）。
///
/// - 書込み（port 6）と読出し（port 7）のポインタは独立の 16 bit のカウンタで、64 KiB で回る。
/// - 書いていない番地を読むと、電源投入時の SRAM の中身が出る。HM6264 の電源投入時の中身は資料に
///   ないので、決まった擬似乱数の模様にする [P][V]。前の周の値が残っていればそれが出る。
/// - Data Fabric は 1 スロットに 1 回しかアクセスしないので、書込みと読出しが同時に同じ番地に
///   来ることはない。同じ番地は、スロットの順に書いてから読めば新しい値、読んでから書けば古い値。
/// - 2 つのポインタの一致を比べる回路（74LS688×2）と FF 2 個 [P]：書込みでポインタが一致したら
///   OVERRUN（書く側が読む側に追いついた。この先は読んでいない値を上書きする）、読出しで一致したら
///   UNDERRUN（読む側が書く側に追いついた。この先は前の周の値を読む）を立てる。
/// - HOLD（CTRL bit 3）は書込みの /WE を止める。ポインタは進む（フィールドの保持）。
///
/// 回路（docs/spec/bports.md §04、DR-169）では、スロット a のアクセスのポインタの進めは q1(a+1)、一致の判定は
/// q0(a+2) の縁。`write`・`read` はそれをアクセスのときにまとめてする。q1(a+1) の縁で起きること（ポインタの消去、
/// CPU の W・R・CTRL の書込み）がそれとぶつかるときのために、Fabric のアクセス（`write_at`・`read_at`）は判定の前の
/// 印を `last` に覚え、消去なら取り消し、W・R の書込みなら新しい値で判定をやり直し、W1C なら判定を残す。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TemporalRam {
    pub mem: Vec<u8>,
    /// 書込みのポインタ（port 6）。
    pub wptr: u16,
    /// 読出しのポインタ（port 7）。
    pub rptr: u16,
    /// 書込みの /WE を止める（CTRL bit 3）。
    #[serde(default)]
    pub hold: bool,
    /// 書込みでポインタが一致した（W1C）。
    #[serde(default)]
    pub overrun: bool,
    /// 読出しでポインタが一致した（W1C）。
    #[serde(default)]
    pub underrun: bool,
    /// 最後の Fabric のアクセスと、その判定の前の印。
    #[serde(default)]
    pub last: Option<TemporalLast>,
    /// VBlank の立上りでポインタを消すスロット（q1。立ち上がったスロットの 2 つ後。SYNC・RSYNC はそのときの値）。
    #[serde(default)]
    pub vblank_at: Option<u64>,
    /// CPU の CLEAR でポインタを消すスロット（q1。書込みが効いたスロットの次）。
    #[serde(default)]
    pub clear_at: Option<u64>,
    /// 最後に W と R を消したスロット（q1。同じ縁の CPU の W・R の書込みより消去が勝つ）。
    #[serde(default)]
    pub cleared: [u64; 2],
}

/// Fabric の最後のアクセス（`TemporalRam::last`）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TemporalLast {
    /// アクセスのスロット。
    pub slot: u64,
    /// port 6（書込み。判定は OVERRUN）か port 7（読出し。UNDERRUN）か。
    pub write: bool,
    /// 判定の前の印。
    pub before: bool,
}

/// 電源投入時の SRAM の中身の模様（16 bit の LFSR の下位 8 bit）[P]。
fn power_on_pattern() -> Vec<u8> {
    let mut x: u16 = 0x1985;
    (0..0x10000)
        .map(|_| {
            let b = x & 1;
            x >>= 1;
            if b != 0 {
                x ^= 0xB400;
            }
            x as u8
        })
        .collect()
}

impl TemporalRam {
    pub fn new() -> Self {
        Self {
            mem: power_on_pattern(),
            wptr: 0,
            rptr: 0,
            hold: false,
            overrun: false,
            underrun: false,
            last: None,
            vblank_at: None,
            clear_at: None,
            cleared: [u64::MAX; 2],
        }
    }

    /// スロット `slot` の Fabric の書込み（port 6）。
    pub fn write_at(&mut self, v: u8, slot: u64) {
        let before = self.overrun;
        self.write(v);
        self.last = Some(TemporalLast {
            slot,
            write: true,
            before,
        });
    }

    /// スロット `slot` の Fabric の読出し（port 7）。
    pub fn read_at(&mut self, slot: u64) -> u8 {
        let before = self.underrun;
        let v = self.read();
        self.last = Some(TemporalLast {
            slot,
            write: false,
            before,
        });
        v
    }

    fn set_flag(&mut self, write: bool, v: bool) {
        if write {
            self.overrun = v;
        } else {
            self.underrun = v;
        }
    }

    /// スロット `s` の q1 の縁の出来事が、アクセス s−1 の判定（q0(s+1)）にかかるなら、その記録。
    fn pending_check(&self, s: u64) -> Option<TemporalLast> {
        self.last.filter(|l| l.slot.wrapping_add(1) == s)
    }

    /// スロット `s` の q1 の縁でポインタを消す（W・R のどちらかでも、アクセス s−1 の判定を取り消す）。
    pub fn clear_pointers(&mut self, s: u64, w: bool, r: bool) {
        if w {
            self.wptr = 0;
            self.cleared[0] = s;
        }
        if r {
            self.rptr = 0;
            self.cleared[1] = s;
        }
        if (w || r)
            && let Some(l) = self.pending_check(s)
        {
            self.set_flag(l.write, l.before);
            self.last = None;
        }
    }

    /// VBlank がスロット `j` で立ち上がった（スロットの終わりのレベルで見る）。
    pub fn vblank_rose(&mut self, j: u64) {
        self.vblank_at = Some(j + 2);
    }

    /// スロット `s` の頭（q0・q1 の縁）までの、待っている消去（スロット s−1 の終わりに呼ぶ）。
    pub fn boundary(&mut self, s: u64, sync: bool, rsync: bool) {
        let (mut w, mut r) = (false, false);
        if self.clear_at.is_some_and(|c| c <= s) {
            self.clear_at = None;
            w = true;
            r = true;
        }
        if let Some(v) = self.vblank_at
            && v <= s
        {
            self.vblank_at = None;
            if v == s {
                w |= sync;
                r |= sync || rsync;
            }
        }
        self.clear_pointers(s, w, r);
    }

    /// 待っている消去があるか（スロットをまとめて進めない）。
    pub fn pending(&self) -> bool {
        self.vblank_at.is_some() || self.clear_at.is_some()
    }

    /// CPU の W（`write_ptr`）か R の書込み。スロット `m` の q1 の縁で効く。同じ縁の消去が勝ち、アクセス m−1 の
    /// 進めより勝つ。アクセス m−1 の判定は新しい値でやり直す。
    pub fn cpu_load(&mut self, m: u64, write_ptr: bool, v: u16) {
        let i = usize::from(!write_ptr);
        if self.cleared[i] == m {
            return;
        }
        if write_ptr {
            self.wptr = v;
        } else {
            self.rptr = v;
        }
        if let Some(l) = self.pending_check(m) {
            self.set_flag(l.write, l.before || self.wptr == self.rptr);
        }
    }

    /// CPU の CTRL の書込みの CLEAR・HOLD・W1C（スロット `m` の q1 の縁）。CLEAR は印を消してアクセス m−1 の判定を
    /// 取り消し、ポインタを次のスロットの q1 で消す。W1C の後もアクセス m−1 の判定（q0(m+1)）は印を立てうる。
    pub fn cpu_ctrl(&mut self, m: u64, v: u16) {
        if v & 1 != 0 {
            self.overrun = false;
            self.underrun = false;
            self.last = None;
            self.clear_at = Some(m + 1);
        }
        self.hold = v & 8 != 0;
        // W1C（DR-067）
        let hit = self.wptr == self.rptr;
        for (bit, write) in [(0x100, true), (0x200, false)] {
            if v & bit != 0 {
                self.set_flag(write, false);
                if let Some(l) = self.pending_check(m).filter(|l| l.write == write) {
                    self.last = Some(TemporalLast { before: false, ..l });
                    self.set_flag(write, hit);
                }
            }
        }
    }

    /// CPU の読出し（S0 のスロット K、68000 が取るのは q3(K+2)）が見る W・R・OVERRUN・UNDERRUN。スロット K の
    /// 終わりまで進めた後に、`s`＝K＋1 の頭で効く PORT_RESET（`reset`：W、R）を足す（回路ではアクセス K の進めと
    /// q1(K+1) の消去の後の W・R、q0(K+2) の判定の後の印）。
    pub fn view(&self, s: u64, reset: (bool, bool)) -> (u16, u16, bool, bool) {
        let w = if reset.0 { 0 } else { self.wptr };
        let r = if reset.1 { 0 } else { self.rptr };
        let (mut ovr, mut und) = (self.overrun, self.underrun);
        if (reset.0 || reset.1)
            && let Some(l) = self.pending_check(s)
        {
            if l.write {
                ovr = l.before;
            } else {
                und = l.before;
            }
        }
        (w, r, ovr, und)
    }

    pub fn write(&mut self, v: u8) {
        if !self.hold {
            self.mem[self.wptr as usize] = v;
        }
        self.wptr = self.wptr.wrapping_add(1);
        if self.wptr == self.rptr {
            self.overrun = true;
        }
    }

    pub fn read(&mut self) -> u8 {
        let v = self.mem[self.rptr as usize];
        self.rptr = self.rptr.wrapping_add(1);
        if self.rptr == self.wptr {
            self.underrun = true;
        }
        v
    }
}

impl Default for TemporalRam {
    fn default() -> Self {
        Self::new()
    }
}

/// 何もしていない DOC 子基板と、RESET の間の DSP を、スロットごとに進めず、見られる前にまとめて進める
/// （速くするための近道。DR-134）。`Console::run_frame` の間だけ使う。状態に入れず（読み込んだ後は
/// 使わない）、比べない（まとめて進めた後の状態は、スロットごとに進めたものと同じ）。
#[derive(Clone, Copy, Debug, Default)]
struct Defer {
    on: bool,
    /// DOC 子基板をまだ進めていないスロットの頭（`on` のときだけ意味がある）。
    doc_from: Time,
    /// 進めていない間に、DOC の割込みが変わりえないか（DOC を進めたら分からなくなる）。
    irq_settled: Option<bool>,
    /// DSP をまだ進めていないスロットの頭（`on` のときだけ意味がある）。
    dsp_from: Time,
}

impl PartialEq for Defer {
    fn eq(&self, _: &Self) -> bool {
        true
    }
}

impl Eq for Defer {}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FabricPorts {
    /// Staging RAM（port 0）。添字が byte 番地。
    pub staging: Vec<u8>,
    /// 文字 ROM（port 9）。
    pub char_rom: Vec<u8>,
    /// 文字 ROM のソケットの線（ベンド点。DR-063）。68000 からの読みも通る。
    #[serde(default)]
    pub char_lines: crate::bend::RomLines,
    pub temporal: TemporalRam,
    /// port 2（DOC 子基板がないとき）：本体 DAC の FIFO。上位 byte が L、下位 byte が R。
    pub dac: Fifo,
    /// port 3：DSP の入力の FIFO。
    pub dsp_in: Fifo,
    /// port 4：DSP の出力の FIFO。
    pub dsp_out: Fifo,
    /// port 5：ADPCM の入力の FIFO（8 bit）。
    pub adpcm: Fifo,
    /// port 10：音声入力の FIFO（8 bit、拡張基板）。
    pub audio_in: Fifo,
    /// port 8：映像入力基板（拡張。`modules` の bit 8 があるとき。DR-209）。
    #[serde(default)]
    pub capture: Capture,
    /// DOC 子基板があるか。
    pub doc: bool,
    /// モジュールの /PRES（bit n が port n。8、10〜15 を見る）。
    pub modules: u16,
    /// 最後に書かれた AUDIO_N。
    pub audio_n: u16,
    /// port 1：ACRTC と VRAM、ブリッジと P1A。
    pub acrtc: AcrtcBridge,
    /// 音声クロック（TRIGGER 3）。
    pub audio: AudioClock,
    /// 本体 DAC（DOC 子基板がないとき port 2 の FIFO を読む）。
    pub main_dac: MainDac,
    /// 前のスロットの σ（q1＋15 ns）より後の拍の数が奇数か（次のスロットの頭の取込みに足す。DR-170）。
    #[serde(default)]
    dac_carry: bool,
    /// ADPCM のアダプタ（port 5 の FIFO を読む）。
    pub adpcm_port: AdpcmPort,
    /// DSP のアダプタ（port 3・4 の FIFO の向こう）。
    pub dsp: DspPort,
    /// DOC 子基板（`doc` が true のとき port 2）。
    pub doc_board: DocBoard,
    /// 次のスロットの頭の時刻。
    now: Time,
    /// DOC 子基板と DSP を後でまとめて進める（DR-134）。
    #[serde(skip)]
    defer: Defer,
}

impl FabricPorts {
    pub fn new() -> Self {
        Self {
            staging: vec![0; 0x10000],
            char_rom: vec![0; 0x8000],
            char_lines: crate::bend::RomLines::default(),
            temporal: TemporalRam::new(),
            dac: Fifo::new(16),
            dsp_in: Fifo::new(16),
            dsp_out: Fifo::new(16),
            adpcm: Fifo::new(8),
            audio_in: Fifo::new(8),
            capture: Capture::new(),
            doc: false,
            modules: 0,
            audio_n: 0,
            acrtc: AcrtcBridge::new(),
            audio: AudioClock::new(),
            main_dac: MainDac::new(),
            dac_carry: false,
            adpcm_port: AdpcmPort::new(),
            dsp: DspPort::new(),
            doc_board: DocBoard::new(),
            now: 0,
            defer: Defer::default(),
        }
    }

    /// 何もしていない DOC 子基板と RESET の間の DSP を、スロットごとに進めず、見られる前にまとめて進めるか
    /// （DR-134）。やめるときは今の時刻まで進める。使う側は、DOC を見る前に `catch_up_doc` か
    /// `settle_doc_irq` を、DSP を見る前に `catch_up_dsp` を呼ぶ（Fabric の port 2〜4 の側はここで呼ぶ）。
    pub fn defer(&mut self, on: bool) {
        if on {
            if !self.defer.on {
                self.defer = Defer {
                    on: true,
                    doc_from: self.now,
                    irq_settled: None,
                    dsp_from: self.now,
                };
            }
        } else {
            self.catch_up_doc();
            self.catch_up_dsp();
            self.defer.on = false;
        }
    }

    /// `defer(true)` の間か（DR-134。DR-138 も同じ間だけ）。
    #[inline]
    pub fn deferring(&self) -> bool {
        self.defer.on
    }

    /// DOC 子基板を今の時刻（次に進めるスロットの頭）まで進める。
    #[inline]
    pub fn catch_up_doc(&mut self) {
        if self.defer.on && self.defer.doc_from < self.now {
            self.run_doc_behind();
        }
    }

    #[inline(never)]
    fn run_doc_behind(&mut self) {
        self.doc_board.run_idle(self.defer.doc_from, self.now);
        self.defer.doc_from = self.now;
        self.forget_doc_irq(false);
    }

    /// DOC を進めた後、割込みが変わりえないかの覚えを捨てる。変わりえないと分かったものは、DOC を進めても
    /// そのまま（提示は 0xE0 を読むまで続き、IE も要求もないオシレータは訪れても要求を出さず、走査が続けば
    /// 崩れない）。`all` なら、それも捨てる（68000 がレジスタに触れる、RES、ベンド）。
    #[inline]
    fn forget_doc_irq(&mut self, all: bool) {
        if all || self.defer.irq_settled == Some(false) {
            self.defer.irq_settled = None;
        }
    }

    /// DOC 子基板の外から、レジスタや設定を変える前に（68000 の RESET 命令、ベンド）：今の時刻まで進める。
    pub fn touch_doc(&mut self) {
        self.catch_up_doc();
        self.forget_doc_irq(true);
    }

    /// DOC の割込みを見る前に：進めていない間に割込みが変わりうるなら、今の時刻まで進める。
    #[inline]
    pub fn settle_doc_irq(&mut self) {
        let d = &mut self.defer;
        if d.on && d.doc_from < self.now {
            let settled = *d
                .irq_settled
                .get_or_insert_with(|| self.doc_board.doc.irq_settled());
            if !settled {
                self.run_doc_behind();
            }
        }
    }

    /// DSP を今の時刻まで進める。進めていないスロットには音声クロックの拍がなかった（拍のあったスロットは
    /// その場で進める）ので、最後の拍は今のもの。
    #[inline]
    pub fn catch_up_dsp(&mut self) {
        if self.defer.on && self.defer.dsp_from < self.now {
            self.dsp
                .run_idle(self.now, self.audio.beat_at(), &self.dsp_in, &self.dsp_out);
            self.defer.dsp_from = self.now;
        }
    }

    /// DOC の割込みの要求が、DOC を進めても変わらないか（DR-136。`settle_doc_irq` と同じ判定を使う）。
    /// 子基板がなければ変わらない。
    pub fn doc_irq_stable(&self) -> bool {
        if !self.doc {
            return true;
        }
        match self.defer.irq_settled {
            Some(s) if self.defer.on => s,
            _ => self.doc_board.doc.irq_settled(),
        }
    }

    /// Fabric がアクセスを始めない間（`Fabric::waiting`）の次のスロットを、ほかの部品だけでまとめて進められるか
    /// （DR-136）：ACRTC のつなぎのピンが変わらず（`AcrtcBridge::can_run_quiet`）、DOC 子基板を後でまとめて
    /// 進めていて（DR-134）、DSP は RESET の間か、RESET でない（`DspPort::can_run_ahead`）。68000 も Fabric も
    /// 触れなければ、この後のスロットでも成り立つ。音声クロックの拍がないこと（拍のスロットでは DSP を
    /// その場で進める）は呼ぶ側が確かめる。
    #[inline]
    pub fn can_run_idle(&self) -> bool {
        self.defer.on
            && self.dsp.can_run_ahead()
            && (!self.doc || self.doc_board.can_defer())
            && self.acrtc.can_run_quiet()
    }

    /// `can_run_idle` の間に、DSP を `end` まで先に進める。ただし入力・出力の FIFO を変えうる CLKOUT の手前で
    /// 止め、その時刻を返す（DR-139）。それより前のスロットでは、DSP の FIFO の RDY は変わらない。先に進めた
    /// CLKOUT は、その後で `run_slot` などが続きから進める（スロットの中で DSP より先に FIFO を見る部品はない）。
    pub fn run_dsp_ahead(&mut self, end: Time) -> Time {
        if self.dsp.idling() {
            return end;
        }
        if self.defer.dsp_from < self.now {
            self.dsp
                .run_idle(self.now, self.audio.beat_at(), &self.dsp_in, &self.dsp_out);
            self.defer.dsp_from = self.now;
        }
        self.dsp
            .run_until_fifo(end, &mut self.dsp_in, &mut self.dsp_out, &self.audio)
    }

    /// `can_run_idle` の間の、拍のない `n` スロットを、`run_slot(None)` を続けて呼んだのと同じに進める。DSP は
    /// FIFO に Fabric が触れないので、何スロット分でも 1 回で進める。
    pub fn run_idle_slots(&mut self, n: u64) {
        let end = self.now + n * SLOT;
        self.acrtc.run_quiet_to(end);
        self.run_idle_rest(n);
    }

    /// `run_idle_slots` の、ACRTC のつなぎを除いた残り（DR-137）。ACRTC のつなぎはほかの部品とやりとりしない
    /// ので、先にまとめて進めておける（`AcrtcBridge::run_quiet_to`）。1 スロットずつの道でも呼ぶので展開する。
    #[inline(always)]
    pub fn run_idle_rest(&mut self, n: u64) {
        let end = self.now + n * SLOT;
        let beats = self.audio.run(end);
        debug_assert_eq!(beats, 0);
        debug_assert!(!self.dac_pending());
        self.adpcm_port.run(end, &mut self.adpcm);
        if !self.dsp.idling() {
            if self.defer.dsp_from < self.now {
                self.dsp
                    .run_idle(self.now, self.audio.beat_at(), &self.dsp_in, &self.dsp_out);
            }
            self.dsp
                .run(end, &mut self.dsp_in, &mut self.dsp_out, &self.audio);
            self.defer.dsp_from = end;
        }
        if !self.doc {
            self.defer.doc_from = end;
        }
        self.now = end;
    }

    fn staging_read(&self, addr: u16, word: bool) -> u16 {
        if word {
            let i = (addr & !1) as usize;
            u16::from_be_bytes([self.staging[i], self.staging[i + 1]])
        } else {
            self.staging[addr as usize] as u16
        }
    }

    fn staging_write(&mut self, addr: u16, word: bool, v: u16) {
        if word {
            let i = (addr & !1) as usize;
            let [hi, lo] = v.to_be_bytes();
            self.staging[i] = hi;
            self.staging[i + 1] = lo;
        } else {
            self.staging[addr as usize] = v as u8;
        }
    }

    /// 次に進めるスロットの頭の時刻。
    pub fn now(&self) -> Time {
        self.now
    }

    /// 前のスロットの拍が、次のスロットの頭の本体 DAC の取込みに効くか（拍のないスロットでも `run_slot` で進める）。
    pub fn dac_pending(&self) -> bool {
        self.dac_carry && !self.doc
    }

    /// 68000 から DOC の窓（0x210000〜0x2101FF）へのバスサイクルを始める。`s0` は S0 の立上り。
    /// 子基板がないか、上位バイトレーンの 1 byte でなければ DTACK を返さない（バスの時間切れで
    /// バスエラー。DR-019、仕様書 §05）。受けたら `Wait` を返し、`doc_host_poll` で終わりを受け取る。
    pub fn doc_host_begin(
        &mut self,
        s0: Time,
        addr: u32,
        uds: bool,
        lds: bool,
        write: Option<u16>,
    ) -> HostReply {
        match doc::host_register(addr, uds, lds) {
            Some(reg) if self.doc => {
                // ブリッジが持っている間は、DOC はスロットごとに進む
                self.touch_doc();
                self.doc_board
                    .host_begin(s0, reg, write.map(|w| (w >> 8) as u8));
                HostReply::Wait
            }
            _ => HostReply::BusError,
        }
    }

    /// DTACK を返した DOC のアクセス。
    pub fn doc_host_poll(&mut self) -> Option<HostDone> {
        self.doc_board.host_poll()
    }

    fn present(&self, port: u8) -> bool {
        self.modules & (1 << port) != 0
    }
}

impl Default for FabricPorts {
    fn default() -> Self {
        Self::new()
    }
}

impl Ports for FabricPorts {
    fn run_slot(&mut self, starting: Option<&Access>) {
        let t0 = self.now;
        let end = t0 + SLOT;
        self.acrtc.run_slot(t0, starting.filter(|a| a.port == 1));
        // 映像入力基板：本体の出力を戻したケーブルなら、本体のフィールドの頭が入力の V 同期
        if self.present(8) && self.capture.source != Source::None {
            let f = self.acrtc.video.frames;
            if f != self.capture.seen_frames {
                self.capture.seen_frames = f;
                self.capture.vsync(&self.acrtc.video.frame, t0);
            }
        }
        let beat = self.audio.beat_at();
        // 本体 DAC：(σ(t0−1), σ(t0)] の拍の数が奇数なら、このスロットの頭で取り込む（DR-170）
        let (early, late) = self.audio.run_split(t0 + DAC_SIGMA + 1, end);
        let beats = early + late;
        if !self.doc {
            if self.dac_carry != (early & 1 == 1) {
                self.main_dac.act(&mut self.dac);
            }
            self.dac_carry = late & 1 == 1;
        }
        self.adpcm_port.run(end, &mut self.adpcm);
        // DSP：RESET の間は、拍の来ないスロットを後でまとめて進める（FIFO を変える側が先に進める）
        if !self.defer.on {
            self.dsp
                .run(end, &mut self.dsp_in, &mut self.dsp_out, &self.audio);
        } else if beats > 0 || !self.dsp.idling() {
            if self.defer.dsp_from < t0 {
                self.dsp.run_idle(t0, beat, &self.dsp_in, &self.dsp_out);
            }
            self.dsp
                .run(end, &mut self.dsp_in, &mut self.dsp_out, &self.audio);
            self.defer.dsp_from = end;
        }
        if self.doc {
            let starting = starting.filter(|a| a.port == 2);
            if !self.defer.on {
                self.doc_board.run_slot(t0, starting);
            } else if starting.is_some() || !self.doc_board.can_defer() {
                self.catch_up_doc();
                self.doc_board.run_slot(t0, starting);
                self.defer.doc_from = end;
                self.forget_doc_irq(false);
            }
        } else {
            self.defer.doc_from = end;
        }
        self.now = end;
    }

    fn trigger_levels(&self) -> u8 {
        let (vblank, hblank) = self.acrtc.video.blank_levels();
        (u8::from(vblank) << 1)
            | (u8::from(hblank) << 2)
            | (u8::from(self.audio.level()) << 3)
            | (u8::from(self.adpcm_port.vck()) << 5)
    }

    fn ready(&self, port: u8, dir: Dir) -> bool {
        match (port, dir) {
            (0 | 6 | 7 | 9, _) => true,
            (1, _) => self.acrtc.rdy1(),
            // DOC 子基板があれば RDY2 は常に 1 で、アクセスが DOC の窓まで延びる（fabric.md §06）。
            (2, _) if self.doc => true,
            (2, Dir::Write) => self.dac.ir(),
            (3, Dir::Write) => self.dsp_in.ir(),
            (4, Dir::Read) => self.dsp_out.or(),
            (5, Dir::Write) => self.adpcm.ir(),
            (8, _) => self.present(8),
            (10, Dir::Read) => self.present(10) && self.audio_in.or(),
            _ => false,
        }
    }

    fn ready_lines(&self) -> u32 {
        // 拡張の XRDY（bit 11）はまだない。
        let dac = if self.doc { true } else { self.dac.ir() };
        (self.acrtc.rdy1() as u32) << 1
            | (dac as u32) << 2
            | (self.dsp_in.ir() as u32) << 3
            | (self.dsp_out.or() as u32) << 4
            | (self.adpcm.ir() as u32) << 5
            | ((self.present(10) && self.audio_in.or()) as u32) << 10
    }

    fn access(&mut self, a: &Access) -> PortReply {
        let v = match (a.port, a.dir) {
            (0, Dir::Read) => self.staging_read(a.addr, a.word),
            (0, Dir::Write) => {
                self.staging_write(a.addr, a.word, a.data);
                0
            }
            // DOC の port 2 は窓まで延びる（ラッチは `run_slot` でしている）。
            (2, _) if self.doc => return self.doc_board.port_reply(),
            (2, Dir::Write) => {
                self.dac.shift_in(a.data);
                0
            }
            (3, Dir::Write) => {
                self.catch_up_dsp();
                self.dsp_in.shift_in(a.data);
                0
            }
            (4, Dir::Read) => {
                self.catch_up_dsp();
                self.dsp_out.shift_out()
            }
            (5, Dir::Write) => {
                self.adpcm.shift_in(a.data & 0xFF);
                0
            }
            // アクセスは `run_slot` の後（`now` はスロットの終わり）
            (6, Dir::Write) => {
                self.temporal.write_at(a.data as u8, self.now / SLOT - 1);
                0
            }
            (7, Dir::Read) => self.temporal.read_at(self.now / SLOT - 1) as u16,
            (8, Dir::Read) => u16::from(self.capture.read_port(a.addr)),
            (9, Dir::Read) => {
                self.char_lines
                    .read(&self.char_rom, (a.addr & 0x7FFF) as usize) as u16
            }
            (10, Dir::Read) => self.audio_in.shift_out(),
            // port 1 は ACRTC の応答まで延びる（DACK は `run_slot` で出している）。
            (1, _) => return self.acrtc.port_reply(),
            _ => 0,
        };
        PortReply::Done(v)
    }

    fn continue_access(&mut self, port: u8) -> PortReply {
        match port {
            1 => self.acrtc.port_reply(),
            2 if self.doc => self.doc_board.port_reply(),
            _ => PortReply::Wait,
        }
    }

    fn reply_edge(&self, port: u8) -> u8 {
        match port {
            1 => self.acrtc.reply_edge(),
            2 if self.doc => self.doc_board.reply_edge(),
            _ => 0,
        }
    }

    fn abort_access(&mut self, port: u8) {
        match port {
            1 => self.acrtc.abort(),
            2 if self.doc => self.doc_board.abort(),
            _ => {}
        }
    }

    fn doc_present(&self) -> bool {
        self.doc
    }

    fn module_present(&self, port: u8) -> bool {
        self.present(port)
    }

    fn port_reset(&mut self, mask: u16) {
        let on = |p: u8| mask & (1 << p) != 0;
        if on(3) || on(4) {
            self.catch_up_dsp();
        }
        if on(2) {
            self.dac.reset();
        }
        if on(3) {
            self.dsp_in.reset();
        }
        if on(4) {
            self.dsp_out.reset();
        }
        if on(5) {
            self.adpcm.reset();
            self.adpcm_port.restart_byte();
        }
        // スロットの頭（`run_slot` の前）。回路では PRST が L の間、q1 の縁ごとに消し、最後が q1(c+2)（DR-169）
        self.temporal.clear_pointers(self.now / SLOT, on(6), on(7));
        if on(10) {
            self.audio_in.reset();
        }
    }

    fn write_audio_n(&mut self, n: u16) {
        self.audio_n = n;
        self.audio.set_n(n);
    }
}
