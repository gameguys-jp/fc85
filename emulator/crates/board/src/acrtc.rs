//! ACRTC（HD63484）と Data Fabric の port 1 のつなぎ。
//!
//! 回路は、A 基板のブリッジの同期化の FF（DR-016）と、B 基板の P1A（fabric.md §07）。時刻の計算は
//! `docs/parts/host-acrtc-interface.md` §2.3・§7、DMA の手順は DR-022 と台帳 HD63484.md。
//!
//! 模型：
//! - 時刻は core 層の単位（1 スロットが 3780）。16 MHz の立上り（q0〜q3）は 945 ごと、ACRTC の 2CLK
//!   （21.47727 MHz÷4＝5.369318 MHz）の立上りは 2816 ごと。2 つの発振源の位相は `set_phase` で決める
//!   （既定は 0）。実機の水晶のずれは扱わない。
//! - 映像系のクロックのジャンパ（仕様書 §11 のベンド点「映像のクロック」、DR-035 (1)）：`set_video_period` で
//!   21.47727 MHz の周期を替えると、2CLK はその 4 倍になる。速くするときは次の立上りを新しい周期の内に
//!   寄せ、遅くするときは決まっている次の立上りの後から新しい周期で数える [P]。止めると立上りが来ず、
//!   戻すと戻した時刻から 1 周期後に来る。止めている間も ACRTC の中の状態は保つ [P][V]。
//! - VRAM の保持（`vclock`、DR-072）：追跡している（Bend モード）ときは、描画の読み書き、表示の読出し、
//!   リフレッシュが行を活性化し、リフレッシュの間が延びたセルを崩す。
//! - VRAM のアクセス時間（`access`、DR-083）：映像系のクロックを上げすぎると、読出し（描画、DMA、表示）で
//!   間に合わないチップの bit は 1（浮いた LS・ALS の入力）、書込みで間に合わないチップの bit は前の値の
//!   まま [P][V]。読みの CAS̄↓ は中央＋40 ns、書きの CAS̄↓ は中央＋90 ns、RAS̄↓ は始まり＋100 ns、RAS̄↑ は
//!   サイクルの終わり（review-digital.md §5.1 の範囲から選んだ）[P]。
//! - Fabric の出力（DACK、R/W、データ）は、アクセスを始めるスロットの頭（P1A のクロック）の 20 ns 後に
//!   変わる [P]。DACK を戻すのも、P1A のクロックの 20 ns 後。
//! - ACRTC は、立上りの 40 ns 前の DACK を見る（tDAKS）。DREQ は立上りの 50 ns 後（tDRQD2）、DTACK は
//!   70 ns 後（tDDTZL）、DONE は 50 ns 後（tDND）に変わる。どれも表の値 [D U85 p.314–315]。DTACK と
//!   DONE が DACK＝H から戻る時刻（tDDTLH、tDNLZ）は扱わず、Tn の立上りで戻す（次のアクセスまでに
//!   同期化の FF を抜けるので、結果は変わらない。host-acrtc-interface.md §7.3）。
//! - ブリッジの FF（74LS175）は 16 MHz の立上りで、10 ns 前の値を取る [P]。DREQ と DTACK は 2 段、DONE は
//!   1 段（DR-016）。判定点の個体と温度のばらつきと、判定点のすぐ近くの縁のメタステーブルは `sync`（DR-088）。
//! - P1A は 16 MHz の立上りで、2 段目の DTACK（その立上りの前の値）を見たら DACK を戻し、データバスの語と
//!   DONE の FF を取り込む。アクセスはそのスロットで終わる（Fabric は次のスロットの頭で次を決める）。
//!   P1A の判定点は PAL のもの（`sync::Family::Pal`）。P1A の中の登録どうしの食い違いは扱わない [V]。
//! - RDY1（Fabric の準備の信号）は、スロットの中ほど（q2 の立上り、MCLK↑）に RDY（PAL20R4A）が取り込む
//!   2 段目の DREQ。
//! - ベンド点「同期化の段」（`set_sync`）：2 段目を飛ばす（1 段）か、両方を飛ばす（0 段。DONE の 1 段も
//!   飛ばす）と、P1A と RDY は前の段の出力か ACRTC のピンをそのまま取る。

use crate::access::{AccessTime, Path};
use crate::dram::{Dram, DramEnv};
use crate::fabric::{Access, Dir, PortReply};
use crate::sync::{CalmHint, Family, Line, Reg, SETTLE, Span, SyncFf};
use crate::vclock::{self, TrackedVram};
use crate::video::{VIRQ_HBL_EN, VIRQ_VBL_EN, Video};
use fc85_chips::hd63484::{Hd63484, Vram};
use fc85_core::time::{Clock, PERIOD_2CLK, PERIOD_16M, PERIOD_21M, SLOT, Time};
use serde::{Deserialize, Serialize};

/// Fabric の出力の遅れ（20 ns）。
pub(crate) const T_OUT: Time = 302;
/// tDAKS（40 ns）。
const T_DAKS: Time = 605;
/// tDRQD2（50 ns）。
const T_DRQD: Time = 756;
/// tDDTZL（70 ns）。
const T_DDTZL: Time = 1058;
/// tDND（50 ns）。
const T_DND: Time = 756;
/// 同期化の FF の番号（`sync` の擬似乱数と個体のばらつきの鍵）：DREQ の 2 段、DTACK の 2 段、DONE。
const ID_DREQ: [u32; 2] = [0xAC00_0001, 0xAC00_0002];
const ID_DTACK: [u32; 2] = [0xAC00_0003, 0xAC00_0004];
const ID_DONE: u32 = 0xAC00_0005;
/// 同期化した線を取る登録：RDY（DREQ）、P1A（DTACK）、P1A（DONE）。
const ID_USERS: [u32; 3] = [0xAC00_0010, 0xAC00_0011, 0xAC00_0012];

fn dreq_sync() -> [SyncFf; 2] {
    ID_DREQ.map(|id| SyncFf::new(Family::Ls, id))
}

fn dtack_sync() -> [SyncFf; 2] {
    ID_DTACK.map(|id| SyncFf::new(Family::Ls, id))
}

fn done_sync() -> SyncFf {
    SyncFf::new(Family::Ls, ID_DONE)
}

fn bridge_span() -> Span {
    let (a, b, c, u) = (dreq_sync(), dtack_sync(), done_sync(), bridge_users());
    Span::of(a.iter().chain(&b).chain([&c]).map(|s| &s.reg).chain(&u))
}

fn busy_default() -> Time {
    Time::MAX
}

fn bridge_users() -> [Reg; 3] {
    ID_USERS.map(|id| Reg::new(Family::Pal, id))
}

fn two() -> u8 {
    2
}

/// ACRTC の VRAM：128 KiB（64K 語。HM4864A×16、仕様書 §05）。ACRTC の 20 bit の語番地のうち
/// 下位 16 bit を使い、上は折り返す [V]。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct VramMem(pub Vec<u16>);

impl VramMem {
    pub fn new() -> Self {
        Self(vec![0; 0x10000])
    }
}

impl Default for VramMem {
    fn default() -> Self {
        Self::new()
    }
}

impl Vram for VramMem {
    fn read(&mut self, addr: u32) -> u16 {
        self.0[(addr & 0xFFFF) as usize]
    }
    fn write(&mut self, addr: u32, data: u16) {
        self.0[(addr & 0xFFFF) as usize] = data;
    }
}

/// 1 本の信号線（true が L：アクティブ）。最後に変わった時刻を持つ。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
struct Pin {
    level: bool,
    prev: bool,
    at: Time,
}

impl Pin {
    fn value(&self, t: Time) -> bool {
        if t >= self.at { self.level } else { self.prev }
    }

    fn set(&mut self, level: bool, t: Time) {
        if level != self.level {
            self.prev = self.level;
            self.level = level;
            self.at = t;
        }
    }
}

/// ブリッジと P1A。ACRTC と VRAM を持つ。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AcrtcBridge {
    pub acrtc: Hd63484,
    pub vram: VramMem,
    /// 次のスロットの頭の時刻。
    now: Time,
    /// 2CLK。
    clk: Clock,
    dack: Pin,
    /// DMA の R/W（H が ACRTC への書込み）とデータバス。DACK を戻した後も保つ。
    bus_write: bool,
    bus_data: u16,
    dreq: Line,
    dtack: Line,
    done: Line,
    /// 同期化の FF（74LS175。DR-016、DR-088）。DR-088 の前の保存の形（bool の `dreq_s` など）とは
    /// 名前を変えた。
    #[serde(default = "dreq_sync")]
    dreq_ffs: [SyncFf; 2],
    #[serde(default = "dtack_sync")]
    dtack_ffs: [SyncFf; 2],
    #[serde(default = "done_sync")]
    done_ffs: SyncFf,
    /// 同期化した線を取る登録（RDY、P1A）の判定点。
    #[serde(default = "bridge_users")]
    users: [Reg; 3],
    /// 同期化の段の数（ベンド点「同期化の段」。通常は 2）。
    #[serde(default = "two")]
    stages: u8,
    /// 判定点の範囲（FF と取る側の全部）。
    #[serde(default = "bridge_span")]
    span: Span,
    /// ACRTC のピンが最後に変わってから `SETTLE` 後。これより後の縁では、どの段もピンと同じ値。
    #[serde(default = "busy_default")]
    busy_until: Time,
    /// どの段もピンと同じ値に落ち着いた後の最初の縁（`busy_until` より早いことが多い。DR-133）。
    #[serde(skip)]
    calm_from: CalmHint,
    rdy1: bool,
    /// P1A が DACK を出している。
    active: bool,
    /// このスロットで終わったアクセス（読んだ語、DONE）。
    reply: Option<(u16, bool)>,
    /// `reply` が来た 16 MHz の縁（0〜3 が q0〜q3）。q1〜q3 なら P1A が預かり、次のスロットに数える（DR-091）。
    #[serde(default)]
    reply_edge: u8,
    /// DACK を出したスロットの数（統計）。
    pub dack_slots: u64,
    /// 映像の出力段（パレット、画面、映像の割込み）。
    pub video: Video,
    /// 映像系の 21.47727 MHz の周期（ジャンパ。0 は止まっている）。2CLK はその 4 倍。
    #[serde(default = "board_21m")]
    period21: Time,
    /// VRAM の保持の模型（追跡は Bend モードのときだけ）。
    #[serde(default = "vram_dram")]
    pub dram: Dram,
    /// VRAM の読出しと書込みの間に合わない bit（2CLK の周期と、個体と温度で決める。DR-083）。
    #[serde(default)]
    vram_read: AccessTime,
    #[serde(default)]
    vram_write: AccessTime,
    /// VRAM の個体と温度（DR-072 の `dram unit`・`dram temp` と同じ値。通常モードは個体 0・25 °C）。
    #[serde(default)]
    access_env: DramEnv,
}

fn board_21m() -> Time {
    PERIOD_21M
}

fn vram_dram() -> Dram {
    Dram::new(vclock::GROUPS)
}

impl Default for AcrtcBridge {
    fn default() -> Self {
        Self::new()
    }
}

impl AcrtcBridge {
    pub fn new() -> Self {
        Self {
            acrtc: Hd63484::new(),
            vram: VramMem::new(),
            now: 0,
            clk: Clock::new(PERIOD_2CLK, 0),
            dack: Pin::default(),
            bus_write: false,
            bus_data: 0,
            dreq: Line::default(),
            dtack: Line::default(),
            done: Line::default(),
            dreq_ffs: dreq_sync(),
            dtack_ffs: dtack_sync(),
            done_ffs: done_sync(),
            users: bridge_users(),
            stages: 2,
            span: bridge_span(),
            busy_until: 0,
            calm_from: CalmHint::default(),
            rdy1: false,
            active: false,
            reply: None,
            reply_edge: 0,
            dack_slots: 0,
            video: Video::new(),
            period21: PERIOD_21M,
            dram: vram_dram(),
            vram_read: AccessTime::default(),
            vram_write: AccessTime::default(),
            access_env: DramEnv::default(),
        }
    }

    /// 次の 2CLK の立上りを、次のスロットの頭から `units` 後にする（0〜2CLK の周期−1）。止まっていれば何もしない。
    pub fn set_phase(&mut self, units: Time) {
        if let Some(p) = self.period_2clk() {
            self.clk.set_next(self.now + units % p);
        }
    }

    /// 映像系の 21.47727 MHz の周期（0 は止まっている）。
    pub fn video_period(&self) -> Time {
        self.period21
    }

    /// 2CLK の周期。止まっていれば `None`。
    pub fn period_2clk(&self) -> Option<Time> {
        (self.period21 != 0).then(|| 4 * self.period21)
    }

    /// 映像系の 21.47727 MHz の周期を替える（0 で止める）。同じ周期なら何もしない（位相を保つ）。VRAM の
    /// 読み書きの間に合わない bit も決め直す（DR-083）。
    pub fn set_video_period(&mut self, period21: Time) {
        if period21 == self.period21 {
            return;
        }
        let was_running = self.period21 != 0;
        self.period21 = period21;
        self.set_access_env(self.access_env);
        if period21 == 0 {
            self.clk.set_next(Time::MAX);
            return;
        }
        let p = 4 * period21;
        self.clk.set_period(p);
        let next = if was_running {
            self.clk.next().min(self.now + p)
        } else {
            self.now + p
        };
        self.clk.set_next(next);
    }

    /// VRAM の個体と温度（DR-083）。2CLK の周期と合わせて、読み書きの間に合わない bit を決める。
    pub fn set_access_env(&mut self, env: DramEnv) {
        self.access_env = env;
        let p = 4 * self.period21;
        self.vram_read.set(Path::VramRead, p, env);
        self.vram_write.set(Path::VramWrite, p, env);
    }

    /// VRAM の読出しと書込みの間に合わなさ（DR-083）。
    pub fn vram_time(&self) -> (&AccessTime, &AccessTime) {
        (&self.vram_read, &self.vram_write)
    }

    /// `t` 以降の最初の 2CLK の立上り。止まっていれば `None`。
    pub fn edge_at_or_after(&self, t: Time) -> Option<Time> {
        let p = self.period_2clk()?;
        let n = self.clk.next();
        Some(if t <= n {
            n
        } else {
            n + (t - n).div_ceil(p) * p
        })
    }

    /// RDY1：中ほどで取り込んだ、同期化した DREQ。
    pub fn rdy1(&self) -> bool {
        self.rdy1
    }

    /// DACK を出しているか。
    pub fn dack(&self) -> bool {
        self.dack.level
    }

    /// Fabric への応答：このスロットで終わっていれば語（DONE が出ていれば `Last`）。
    pub fn port_reply(&self) -> PortReply {
        match self.reply {
            None => PortReply::Wait,
            Some((v, false)) => PortReply::Done(v),
            Some((v, true)) => PortReply::Last(v),
        }
    }

    /// このスロットの答えが来た 16 MHz の縁（0〜3 が q0〜q3。答えがなければ 0）。
    pub fn reply_edge(&self) -> u8 {
        self.reply_edge
    }

    /// Fabric がアクセスを打ち切った（時間切れ、STOP）。次のスロットの頭で DACK を戻す。
    pub fn abort(&mut self) {
        if self.active {
            self.active = false;
            self.dack.set(false, self.now + T_OUT);
        }
    }

    /// `t0` から 1 スロット進める。`starting` は、このスロットで始まる port 1 のアクセス。
    pub fn run_slot(&mut self, t0: Time, starting: Option<&Access>) {
        let end = t0 + SLOT;
        self.reply = None;
        self.reply_edge = 0;
        if let Some(a) = starting {
            self.active = true;
            self.bus_write = a.dir == Dir::Write;
            self.bus_data = a.data;
            self.dack.set(true, t0 + T_OUT);
        }
        if self.active {
            self.dack_slots += 1;
        } else if self.quiet(t0) {
            self.run_quiet(end);
            return;
        }
        // 16 MHz の 4 つの縁と 2CLK の立上りを時刻の順に。同じ時刻なら 16 MHz の縁を先にする。止まった 2CLK の
        // 次の立上りは `Time::MAX`
        for q in 0..4 {
            let f = t0 + q * PERIOD_16M;
            while self.clk.next() < f {
                self.acrtc_edge();
            }
            if !self.active && self.calm(f) {
                // `ff_edge` の落ち着いた道で、P1A が何もしていないとき
                if q == 2 {
                    self.rdy1 = self.dreq.level;
                }
                continue;
            }
            self.ff_edge(f, q);
        }
        while self.clk.next() < end {
            self.acrtc_edge();
        }
        self.now = end;
    }

    /// 縁 `t` で、どの段もピンと同じ値に落ち着いているか：ピンが変わってから `SETTLE` が過ぎたか、段がピンに
    /// 追いついて判定点から離れた（`calm_from`、DR-133）。このとき `ff_edge` は FF ごとに見ても値を変えず、
    /// 取る側はピンの値を取る。
    #[inline]
    fn calm(&self, t: Time) -> bool {
        t >= self.busy_until || t >= self.calm_from.0
    }

    /// ピンが変わらないスロットか（DR-133）：P1A が何もしておらず、どの段も落ち着き（`calm`）、
    /// どの 2CLK でも DACK＝H に見え（tDAKS）、ACRTC は表示だけか DMA を設定しておらず（`dma_inert`）、
    /// DREQ・DTACK・DONE の線が出力と同じ。このスロットでは、16 MHz の縁は RDY1 を取るだけで、2CLK は
    /// ACRTC と出力段を進めるだけになる。
    #[inline(always)]
    fn quiet(&self, t0: Time) -> bool {
        self.calm(t0)
            && !self.dack.level
            && t0 >= self.dack.at.saturating_add(T_DAKS)
            && (self.acrtc.display_only() || self.acrtc.dma_inert())
            && !self.dtack.level
            && !self.done.level
            && self.dreq.level == self.acrtc.dreq()
    }

    /// 次のスロットが `quiet` か（P1A も何もしていない）。68000 も Fabric も触れなければ、この後のスロットも
    /// `quiet` のまま（どの条件も、時刻が進むと成り立ち続けるか、ホストか P1A でしか変わらない。DR-136）。
    #[inline]
    pub fn can_run_quiet(&self) -> bool {
        !self.active && self.quiet(self.now)
    }

    /// `can_run_quiet` の間の、`end` までのスロットを、`run_slot(t0, None)` を続けて呼んだのと同じに進める
    /// （DR-136）。どのスロットでも 2CLK の手順は同じものを選び、DACK の入力と RDY1 は同じ値を入れる。
    pub fn run_quiet_to(&mut self, end: Time) {
        debug_assert!(self.can_run_quiet());
        self.reply = None;
        self.reply_edge = 0;
        self.run_quiet(end);
    }

    /// `run_quiet_to` の、長い区間のための形（DR-137。まとめるスロットの区間の、最後の 3 スロットの前まで）。
    /// 1 スロットずつの道は `run_quiet_to` のまま（判定を足すと WebAssembly で遅くなった）。
    #[inline(never)]
    pub fn run_quiet_long(&mut self, end: Time) {
        debug_assert!(self.can_run_quiet());
        self.reply = None;
        self.reply_edge = 0;
        let p = self.clk.period();
        if p > 0
            && self.clk.next().saturating_add(32 * p) < end
            && self.acrtc.display_only()
            && !self.dram.tracking()
            && self.vram_read.bits() | self.vram_write.bits() == 0
        {
            self.acrtc.set_dack(false, self.bus_write, self.bus_data);
            self.run_display_to(end);
            self.rdy1 = self.dreq.level;
            self.now = end;
        } else {
            self.run_quiet(end);
        }
    }

    /// `run_quiet` の表示だけの道（`end` までに 2CLK が 33 以上あるとき。短いと区間を求める手間が勝つ）。
    /// 何も読まない 2CLK の区間（`Hd63484::plain_span`）は、出力段と合わせてまとめて進める（DR-137）。
    /// 読む区間は 1 つずつ進め、その間は区間を求め直さない。
    #[inline(never)]
    fn run_display_to(&mut self, end: Time) {
        let p = self.clk.period();
        while self.clk.next() < end {
            let next = self.clk.next();
            match self.acrtc.plain_span() {
                Some((m, true)) if m >= 2 && self.video.can_run_plain() => {
                    let n = m.min(((end - 1 - next) / p + 1).min(0xFFFF) as u16);
                    if n >= 2 {
                        let out = self.acrtc.run_plain(n);
                        self.video.run_plain(&self.acrtc, n, out);
                        self.clk.set_next(next + Time::from(n) * p);
                        continue;
                    }
                }
                Some((m, false)) if m >= 2 => {
                    for _ in 0..m {
                        let Some(e) = self.clk.take_before(end) else {
                            return;
                        };
                        self.acrtc.tick_display_only();
                        self.video
                            .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
                    }
                    continue;
                }
                _ => {}
            }
            let e = self.clk.take_before(end).unwrap_or(next);
            self.acrtc.tick_display_only();
            self.video
                .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
        }
    }

    /// 映像の割込みの要求（`Video::irq`）が、終わりがこの時刻以下のスロットを進めても変わらない時刻（DR-136）。
    /// 保留があれば CPU が消すまで変わらない。許可がなければ立たない。そうでなければ、次に HBlank か VBlank が
    /// 立ちうる 2CLK（`Hd63484::ticks_to_blank_edge`）の時刻。
    pub fn video_irq_stable_until(&self) -> Time {
        let v = &self.video;
        if v.pending != 0
            || v.irq_ctrl & (VIRQ_HBL_EN | VIRQ_VBL_EN) == 0
            || !self.acrtc.display_running()
        {
            return Time::MAX;
        }
        let Some(p) = self.period_2clk() else {
            return Time::MAX;
        };
        match self.acrtc.ticks_to_blank_edge() {
            Some(k) => self.clk.next().saturating_add(Time::from(k - 1) * p),
            None => self.now,
        }
    }

    /// 出力段が次に HSYNC の始まり（ラインの頭、`Video::hsync_at`）を見る 2CLK の立上り（DR-138）。表示が
    /// 止まっていれば変わらない（`Time::MAX`）。ラインの長さはホストがレジスタを書くまで変わらない。
    /// 分からなければ今の時刻。
    pub fn next_hsync_at(&self) -> Time {
        if !self.acrtc.display_running() || self.period_2clk().is_none() {
            return Time::MAX;
        }
        self.predicted_hsync_at().unwrap_or(self.now)
    }

    /// 次の HSYNC の始まり（`next_hsync_at`）。表示が止まっているか、分からなければ `None`（Main RAM の
    /// リフレッシュの要求。DR-152）。
    pub fn predicted_hsync_at(&self) -> Option<Time> {
        if !self.acrtc.display_running() {
            return None;
        }
        let p = self.period_2clk()?;
        let k = self.acrtc.ticks_to_line_start()?;
        Some(self.clk.next().saturating_add(Time::from(k - 1) * p))
    }

    /// `quiet` のスロット：`run_slot` の手順と同じ状態にする。DACK の入力は、2CLK があれば最初の立上りで
    /// 入れる値（どの立上りでも同じ）。RDY1 は q2 で取る DREQ（変わらない）。表示だけの ACRTC は、スロットの
    /// 間に描画を始めない（コマンドはホストが書く）。2CLK の手順は `acrtc_edge` と同じものを選ぶ。
    /// 呼び手は `run_slot` と `run_quiet_to` で、どちらにも展開する（外に出すと毎スロットの呼出しが重い）。
    #[inline(always)]
    fn run_quiet(&mut self, end: Time) {
        if self.clk.next() < end {
            self.acrtc.set_dack(false, self.bus_write, self.bus_data);
        }
        if self.dram.tracking() || self.vram_read.bits() | self.vram_write.bits() != 0 {
            while let Some(e) = self.clk.take_before(end) {
                self.tick_tracked(e);
                self.video
                    .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
            }
        } else if self.acrtc.display_only() {
            while let Some(e) = self.clk.take_before(end) {
                self.acrtc.tick_display_only();
                self.video
                    .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
            }
        } else {
            while let Some(e) = self.clk.take_before(end) {
                self.acrtc.tick(&mut self.vram);
                self.video
                    .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
            }
        }
        self.rdy1 = self.dreq.level;
        self.now = end;
    }

    /// 同期化の FF の個体と温度（DR-072 の `dram unit`・`dram temp`）と段の数（ベンド点「同期化の段」。
    /// 0〜2）。通常モードは個体 0・25 °C、2 段（DR-016、DR-088）。
    pub fn set_sync(&mut self, env: DramEnv, stages: u8) {
        for s in self
            .dreq_ffs
            .iter_mut()
            .chain(&mut self.dtack_ffs)
            .chain([&mut self.done_ffs])
        {
            s.reg.set_env(env);
        }
        for r in &mut self.users {
            r.set_env(env);
        }
        self.stages = stages.min(2);
        self.calm_from = CalmHint::default();
        self.span = Span::of(
            self.dreq_ffs
                .iter()
                .chain(&self.dtack_ffs)
                .chain([&self.done_ffs])
                .map(|s| &s.reg)
                .chain(&self.users),
        );
    }

    /// 同期化の FF が普通の遅れより長くかかった回数（DREQ・DTACK・DONE の全部）。
    pub fn sync_meta(&self) -> u64 {
        self.dreq_ffs
            .iter()
            .chain(&self.dtack_ffs)
            .chain([&self.done_ffs])
            .map(|s| s.meta)
            .sum()
    }

    /// 16 MHz の立上り：同期化の FF と P1A。
    fn ff_edge(&mut self, t: Time, q: Time) {
        // ピンが変わってから `SETTLE` の後は、どの段もピンと同じ値で、取る側はピンの値を取る。その前も、
        // どの線の変わり目も判定点から離れていれば、FF ごとに落ち着いた値で進める
        let (dtack2, done) = if self.calm(t) {
            if q == 2 {
                self.rdy1 = self.dreq.level;
            }
            (self.dtack.level, self.done.level)
        } else {
            self.near_edge(t, q)
        };
        if self.active && dtack2 {
            self.active = false;
            let v = if self.bus_write {
                0
            } else {
                self.acrtc.dma_data()
            };
            self.reply = Some((v, done));
            self.reply_edge = q as u8;
            self.dack.set(false, t + T_OUT);
        }
    }

    /// ピンが変わった後の縁：どの線の変わり目も判定点から離れていれば、FF ごとに落ち着いた値で進める。
    /// そうでなければ `sync_edge`。
    fn near_edge(&mut self, t: Time, q: Time) -> (bool, bool) {
        let sp = self.span;
        let c = |l: &Line| sp.clean(t, l);
        let (r, d) = (&self.dreq_ffs, &self.dtack_ffs);
        let (Some(r0), Some(r1), Some(r2)) = (c(&self.dreq), c(&r[0].q()), c(&r[1].q())) else {
            return self.sync_edge(t, q);
        };
        let (Some(d0), Some(d1), Some(d2)) = (c(&self.dtack), c(&d[0].q()), c(&d[1].q())) else {
            return self.sync_edge(t, q);
        };
        let (Some(n0), Some(n1)) = (c(&self.done), c(&self.done_ffs.q())) else {
            return self.sync_edge(t, q);
        };
        let n = usize::from(self.stages.min(2));
        if q == 2 {
            self.rdy1 = [r0, r1, r2][n];
        }
        self.dreq_ffs[1].take(t, r1);
        self.dtack_ffs[1].take(t, d1);
        self.dreq_ffs[0].take(t, r0);
        self.dtack_ffs[0].take(t, d0);
        self.done_ffs.take(t, n0);
        if self.calm_from.0 == Time::MAX {
            self.note_calm();
        }
        ([d0, d1, d2][n], if n == 0 { n0 } else { n1 })
    }

    /// どの段もピンと同じ値になったら、どの線の変わり目も判定点（遠い方）から離れる縁を `calm_from` に覚える
    /// （DR-133）。その後の縁で `Span::clean` はどれもピンの値を返し、段は同じ値を取るだけになる。
    fn note_calm(&mut self) {
        let r = [self.dreq_ffs[0].q(), self.dreq_ffs[1].q()];
        let d = [self.dtack_ffs[0].q(), self.dtack_ffs[1].q()];
        let n = self.done_ffs.q();
        let (pr, pd, pn) = (self.dreq, self.dtack, self.done);
        if r.iter().all(|l| l.level == pr.level)
            && d.iter().all(|l| l.level == pd.level)
            && n.level == pn.level
        {
            let at = [
                pr.at, r[0].at, r[1].at, pd.at, d[0].at, d[1].at, pn.at, n.at,
            ]
            .into_iter()
            .max()
            .unwrap_or(0);
            // `Span::clean` は `at + hi + 1 < t` で落ち着いた値を返す
            self.calm_from = CalmHint(at + self.span.hi + 2);
        }
    }

    /// 同期化の FF の縁：取る側（P1A）の見た DTACK と DONE を返し、RDY1 を取る（q2）。
    fn sync_edge(&mut self, t: Time, q: Time) -> (bool, bool) {
        let pick = |s: &[SyncFf; 2], pin: Line, n: u8| match n {
            0 => pin,
            1 => s[0].q(),
            _ => s[1].q(),
        };
        let dtack_in = pick(&self.dtack_ffs, self.dtack, self.stages);
        let done_in = if self.stages == 0 {
            self.done
        } else {
            self.done_ffs.q()
        };
        let dtack2 = self.users[1].sample(t, &dtack_in).0;
        let done = self.users[2].sample(t, &done_in).0;
        if q == 2 {
            let dreq_in = pick(&self.dreq_ffs, self.dreq, self.stages);
            self.rdy1 = self.users[0].sample(t, &dreq_in).0;
        }
        // 後ろの段から進める
        let (r1, d1) = (self.dreq_ffs[0].q(), self.dtack_ffs[0].q());
        let (dreq, dtack, done_pin) = (self.dreq, self.dtack, self.done);
        self.dreq_ffs[1].clock(t, &r1);
        self.dtack_ffs[1].clock(t, &d1);
        self.dreq_ffs[0].clock(t, &dreq);
        self.dtack_ffs[0].clock(t, &dtack);
        self.done_ffs.clock(t, &done_pin);
        (dtack2, done)
    }

    /// 2CLK の立上り：ACRTC を 1 周期進める。
    fn acrtc_edge(&mut self) {
        let Some(e) = self.clk.take_before(Time::MAX) else {
            return;
        };
        let dack = self.dack.value(e.saturating_sub(T_DAKS));
        self.acrtc.set_dack(dack, self.bus_write, self.bus_data);
        if self.dram.tracking() || self.vram_read.bits() | self.vram_write.bits() != 0 {
            self.tick_tracked(e);
        } else {
            self.acrtc.tick(&mut self.vram);
        }
        self.video
            .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
        let changed = self.dreq.set(self.acrtc.dreq(), e + T_DRQD)
            | self.dtack.set(self.acrtc.dma_dtack(), e + T_DDTZL)
            | self.done.set(self.acrtc.done(), e + T_DND);
        if changed {
            self.busy_until = e + T_DDTZL + SETTLE;
            self.calm_from = CalmHint::default();
        }
    }

    /// VRAM の保持を追跡しているか、アクセス時間が足りないときの 2CLK：描画の読み書き、リフレッシュ、表示の
    /// 読出しの順に行を活性化する（表示の語は出力段が読む前に）。描画の読み書きは間に合わない bit を崩す。
    #[cold]
    #[inline(never)]
    fn tick_tracked(&mut self, e: Time) {
        let mut v = TrackedVram {
            mem: &mut self.vram.0,
            dram: &mut self.dram,
            read: &mut self.vram_read,
            write: &mut self.vram_write,
            at: e,
        };
        self.acrtc.tick(&mut v);
        let o = self.acrtc.display_out();
        if let Some(r) = o.refresh {
            v.refresh(r);
        }
        if let Some(a) = o.fetch {
            v.activate_word(a);
        }
    }
}
