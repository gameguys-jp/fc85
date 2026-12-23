//! 映像の出力段：ACRTC が読んだ表示の語を画素にし、パレットで色にする（段階 3）。
//!
//! 回路は video.md §05〜§08（DR-161）。この模型との関係は video.md §10 と DR-162。DR-027（パレット）、
//! DR-053（映像の割込み）、台帳 HD63484.md §3.4・§4.5・§4.8。
//!
//! 模型（ACRTC の 2CLK ごとに `tick` を呼ぶ。`t` はその立上り）。74LS374 の 2 ドットの遅れは画面の全体で同じ
//! なので、画面の配列では省く：
//! - 表示のラッチ（74LS377×2）：ACRTC が表示の語を読んだ 2CLK の次の 2CLK から、その語を持つ。シフトレジスタ
//!   （74LS194×4）へは、読んだ 2CLK の 4−HSD 後の 2CLK に、その時のラッチの値を入れ、LSB の側から 1 画素ずつ
//!   出す（台帳 §4.5）。ACRTC は背景を DISP1 の 1 表示サイクル前から読むので（前読み）、HSD＝0 なら DISP1 の
//!   頭から語の画素 0 が出る。HSD は属性（HSYNC の最後のメモリサイクル）でラッチした下位 2 bit で、左へ 0〜3
//!   画素ずらす（横のスムーズスクロール）。ウィンドウは前読みがない（WSS＝0）ので、DISP2 より 1 表示サイクル
//!   遅れて出る（U85 p.71 から導いた結果）[V]。
//! - 横のズーム：属性の HZ＋1＝z。同じ番地の 2 つ目からの表示サイクルは AS のないダミーのサイクルとし [V]
//!   （台帳 §7 の 9）、ラッチもシフトレジスタも語を入れない。74LS169 が 1 画素を z ドットにする。
//! - 語を読まない表示サイクル（ブランクのウィンドウの穴、単一アクセスの ACP＝1 で描画が取ったサイクル）は何も
//!   しない。シフトレジスタは 4 画素の後は 0 を出す。
//! - ブランキング：DISP1 か DISP2 が出ている間だけ画素を出し、ほかは黒（0）。DSK のずれもそのまま出る。
//! - カーソル：CUD1 か CUD2 が出ている画素は、パレットの番号を反転（XOR $F）する。属性の BLINK1 が出ている間は、
//!   番号の bit 3 を 0 にする（8〜15 の色が 0〜7 になる点滅）。BLINK2・SPL・ATR は使わない。
//! - 画面は、ラインの頭（HSYNC の始まり）からの 2CLK を横、VSYNC の始まりからのラスタを縦にした
//!   `RASTER_W`×`RASTER_H` の $0RGB の配列。
//! - パレット（裏と表の 2 面。VPC は 16 MHz の縁で動く。縁 n は時刻 n×`PERIOD_16M`、4 の倍数の縁が q0）：
//!   HSYNC の始まり hs から、写しの印（ARM）を縁 A＝`hsync_request(hs)` で立て、A の後の最初の q0 の縁 s
//!   （CPU の書込みが進んでいれば、そのバスサイクルが終わった後）で写しを始める。スロット k（k＝0〜15）の縁
//!   s＋4k＋2 が表の WE で、s＋4k＋3 で表の k に裏の k が入る。s〜s＋63 は表の番地が写しの番地 k に切り替わり、
//!   WE の縁の間は表の出力が浮いて黒（Am27LS03 の書込みの間の出力と 1 kΩ の引下げ）。CPU の書込みを受ける縁 g
//!   は console 層が `palette_grant` で決める（A の後から s＋64 までは受けない）。g＋1 で裏に入る。DIRECT なら
//!   g＋1〜g＋4 は表の番地が CPU の番地に切り替わり、g＋3 が表の WE（黒）、g＋4 で表に入る（点状のノイズ）。
//!   画素は、その 2CLK の立上りの時刻の縁の後の状態で見る [P]。
//! - LINE（74LS163×2 と VIQ の L8）：ラインの 2CLK 1 から、そのラスタの番号（9 bit）。
//! - 映像の割込み（VPR）：HBlank は DISP1 が出ていないこと。その立上りで HBL の保留を立てる（EN1。EN2 なら
//!   LINE の下位 8 bit が LINE_CMP と同じときだけ）。VBlank は前のラスタに DISP1 がなかったことで、HSYNC の
//!   始まりで変わる。その立上りで VBL の保留を立てる（EN0）。レベル 6（DR-028）。
//! - STR＝0：同期も表示も止まる。DISP1 が出ないので HBlank は 1、HSYNC が来ないので VBlank と LINE は保つ [P]。
//! - Fabric のトリガ 1（VBlank）と 2（HBlank）は、同じレベルを渡す（DR-018）。

use fc85_chips::hd63484::{DisplayOut, Hd63484};
use fc85_core::time::{PERIOD_16M, Time};
use serde::{Deserialize, Serialize};

use crate::access::AccessTime;
use crate::acrtc::VramMem;
use crate::analog::TICK;
use crate::bend::{BusLines, CsyncPins, Pin};
use crate::vclock::hsync_request;

/// 映像の線のベンド（DR-223）：表示のラッチ（74LS377×2）の D 入力、エンコーダの前の RGB の 12 本の線
/// （パレットの出力から抵抗の DAC の入力まで）、ACRTC のデータのピン DB0–DB15。Bend モードで手を加えたとき
/// だけ `Video::bend` に入る（ACRTC のデータ線もここに置き、ブリッジの構造体は大きくしない）。
/// RGB の線は表示の区間の画素にだけ効く（ブランキングは DAC の後で黒に落とす [P]）。
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct VideoBend {
    pub vdata: Option<BusLines>,
    pub rgb: Option<BusLines>,
    /// ACRTC のデータのピン。68000 の読み書きと DMA の語が通り、受け手の側で数える（書込みは ACRTC、
    /// 読出しは 68000・Fabric が受け手）。
    pub db: Option<BusLines>,
    /// `rgb` に浮かせた線があるか（画素ごとに値が変わり、表は使えない）。
    rgb_float: bool,
    /// 浮かせた線のない `rgb` の表（$0RGB → $0RGB）。保存には入れず、使うときに作る。
    #[serde(skip)]
    lut: Vec<u16>,
}

impl PartialEq for VideoBend {
    fn eq(&self, o: &Self) -> bool {
        self.vdata == o.vdata && self.rgb == o.rgb && self.db == o.db
    }
}

impl Eq for VideoBend {}

impl VideoBend {
    /// どれも手を加えていなければ `None`。
    pub fn new(
        vdata: Option<BusLines>,
        rgb: Option<BusLines>,
        db: Option<BusLines>,
    ) -> Option<Box<Self>> {
        if vdata.is_none() && rgb.is_none() && db.is_none() {
            return None;
        }
        let rgb_float = rgb.as_ref().is_some_and(BusLines::has_float);
        Some(Box::new(Self {
            vdata,
            rgb,
            db,
            rgb_float,
            lut: Vec::new(),
        }))
    }

    /// ACRTC のデータのピンを通った語。
    #[cold]
    #[inline(never)]
    pub fn data(&mut self, v: u16) -> u16 {
        match &mut self.db {
            Some(l) => l.route(u32::from(v)) as u16,
            None => v,
        }
    }

    /// 表示のラッチが受ける語。ベンドの道は熱い関数（`tick`・`shift_out`・`run_plain`）に入れない。
    #[cold]
    #[inline(never)]
    pub fn word(&mut self, w: u16) -> u16 {
        match &mut self.vdata {
            Some(l) => l.route(u32::from(w)) as u16,
            None => w,
        }
    }

    /// DAC が受ける色。
    #[cold]
    #[inline(never)]
    pub fn color(&mut self, c: u16) -> u16 {
        let Some(l) = &mut self.rgb else {
            return c;
        };
        if self.rgb_float {
            return l.route(u32::from(c & 0x0FFF)) as u16;
        }
        if self.lut.is_empty() {
            self.lut = (0..4096u32).map(|v| l.route_fixed(v) as u16).collect();
        }
        self.lut[usize::from(c & 0x0FFF)]
    }
}

/// VIDEO OUT の記録の長さ（音の刻み。約 42.7 ms で、まとめて進めた映像が音より先に進む分より長い）。
const SCOPE_LEN: usize = 8192;

/// VIDEO OUT を AUDIO IN に挿したケーブル（`vmix`、DR-226）のための、VIDEO OUT の記録。2CLK ごとの値を、音の
/// 刻み（`analog::TICK`）の区間ごとに平均する。値は IRE の 10 倍：CSYNC が L なら −40 IRE、ほかは画素の
/// 輝度（RGB の各 4 bit を 0〜100 IRE とした NTSC の Y）。ブランキングは 0 IRE。バーストと色差は刻み
/// （5.2 µs）の平均で消えるので入れない [P]。CSYNC は VSY の式（video.md §06：HSYNC と VSYNC のどちらか一方
/// だけが L）で、`csync` のベンド（DR-224）を通す。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct VideoScope {
    /// VSY の HSYNC・VSYNC の入力。
    pub pins: CsyncPins,
    /// ケーブルの間の減衰（×1000。1000 で直結）。
    pub gain: u16,
    /// 今の刻みの番号と、その間の値の和と数。
    cur: u64,
    sum: i64,
    n: u32,
    /// 終わった刻みの平均を、刻みの番号と組で（番号 mod 長さに）。
    ring: Vec<(u64, i16)>,
    /// 最後に終わった刻みの値。
    held: i16,
}

impl VideoScope {
    pub fn new(pins: CsyncPins, gain: u16) -> Self {
        Self {
            pins,
            gain,
            cur: 0,
            sum: 0,
            n: 0,
            ring: vec![(u64::MAX, 0); SCOPE_LEN],
            held: 0,
        }
    }

    /// 2CLK（立上りの時刻 `t`）の VIDEO OUT。`sync` は ACRTC の HSYNC・VSYNC のピンが L か。
    #[cold]
    #[inline(never)]
    fn push(&mut self, t: Time, sync: (bool, bool), color: u16) {
        let pin = |p: Pin, low: bool| match p {
            Pin::Open => low,
            Pin::Low => true,
            Pin::High => false,
        };
        let (hs, vs) = (pin(self.pins.hsync, sync.0), pin(self.pins.vsync, sync.1));
        let level = if hs != vs {
            -400
        } else {
            let c = |s: u16| i64::from((color >> s) & 15);
            (299 * c(8) + 587 * c(4) + 114 * c(0)) / 15
        };
        let k = t.div_ceil(TICK);
        if k != self.cur {
            if self.n > 0 {
                let v = (self.sum / i64::from(self.n)) as i16;
                self.ring[(self.cur % SCOPE_LEN as u64) as usize] = (self.cur, v);
                self.held = v;
            }
            self.cur = k;
            self.sum = 0;
            self.n = 0;
        }
        self.sum += level;
        self.n += 1;
    }

    /// 音の刻み k（区間 ((k−1)×TICK, k×TICK]）の VIDEO OUT（IRE）。まだ終わっていない刻みは途中までの平均、
    /// 記録のない刻み（映像のクロックが止まった間）は最後の値。
    pub fn ire(&self, k: u64) -> f64 {
        let v = if k >= self.cur && self.n > 0 {
            (self.sum / i64::from(self.n)) as i16
        } else {
            match self.ring[(k % SCOPE_LEN as u64) as usize] {
                (key, v) if key == k => v,
                _ => self.held,
            }
        };
        f64::from(v) / 10.0
    }

    /// AUDIO IN の RCA の電圧（V）。VIDEO OUT は 75 Ω の後で、AUDIO IN（47 kΩ）では終端しないので、
    /// 140 IRE が約 2 V [P]。
    pub fn volts(&self, k: u64) -> f64 {
        self.ire(k) * (2.0 / 140.0) * f64::from(self.gain) / 1000.0
    }
}

/// 画面の横（2CLK）。案B の 1 ライン（HC 171×2＝342）を入れる。
pub const RASTER_W: usize = 342;
/// 画面の縦（ラスタ）。案B の 1 フレーム（VC 262）。
pub const RASTER_H: usize = 262;

/// VIDEO_IRQ のビット（DR-053）。
pub const VIRQ_VBL_EN: u16 = 0x0001;
pub const VIRQ_HBL_EN: u16 = 0x0002;
pub const VIRQ_LINE_CMP: u16 = 0x0004;
pub const VIRQ_VBL: u16 = 0x0100;
pub const VIRQ_HBL: u16 = 0x0200;
pub const VIRQ_HBLANK: u16 = 0x4000;
pub const VIRQ_VBLANK: u16 = 0x8000;

/// 属性の BLINK1（MA18。U85 p.55）。
const ATTR_BLINK1: u32 = 1 << 18;

/// 写しの縁の数（16 スロット×4 縁）。
const COPY_EDGES: u64 = 64;

/// `n` の後の最初の q0 の縁。
fn q0_after(n: u64) -> u64 {
    (n / 4 + 1) * 4
}

/// VPC が縁 `g` で受けた CPU のパレットの書込み。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct PalWrite {
    g: u64,
    n: u8,
    value: u16,
    direct: bool,
    /// 裏に入れたか。
    back: bool,
}

fn blank_frame() -> Vec<u16> {
    vec![0; RASTER_W * RASTER_H]
}

/// HDL の模型（tests/video_hdl）に渡す記録の 1 つ（DR-167）：2CLK ごとの ACRTC の表示のピンと、出力段の結果。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ProbeRec {
    /// 2CLK の立上りの時刻。
    pub t: Time,
    /// 表示が動いているか（OMR の STR）。
    pub running: bool,
    pub dot: u16,
    pub raster: u16,
    pub out: DisplayOut,
    /// HSYNC・VSYNC のピンが Low か（`Hd63484::sync_pins`）。
    pub hsync: bool,
    pub vsync: bool,
    /// この 2CLK で済んだ描画のメモリサイクル（語番地、書く値、書込みか）。読出しの値は持たない。
    pub mem: Option<(u32, u16, bool)>,
    /// 画面に書いた色（$0RGB。表示が止まっていれば 0）。
    pub color: u16,
    /// この 2CLK の後の VBlank、HBlank、保留（VIDEO_IRQ の bit 9–8）、LINE。
    pub vblank: bool,
    pub hblank: bool,
    pub pending: u16,
    pub line: u16,
}

/// 記録を取っている間の材料。記録を取る間は `run_plain` を使わない（2CLK を 1 つずつ進める）。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Probe {
    pub recs: Vec<ProbeRec>,
    /// 前の 2CLK の後の、描画のまだ済んでいないメモリサイクルの数と先頭（`Hd63484::mem_queue`）。
    queue: (usize, Option<(u32, u16, bool)>),
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Video {
    /// 裏のパレット（CPU が書く）と、表のパレット（表示が使う）。`$0RGB`。
    pub back: [u16; 16],
    pub front: [u16; 16],
    /// PAL_CTRL bit 0：CPU が表にも書く（Bend）。
    pub direct: bool,
    /// シフトレジスタ（LSB の側から出す）と、残りの画素の数。
    shift: u16,
    left: u8,
    /// 今の画素の残りのドット（横のズーム）。
    #[serde(default)]
    sub: u8,
    /// 表示のラッチと、次の 2CLK にラッチに入る語。
    #[serde(default)]
    latch: u16,
    #[serde(default)]
    pend: Option<u16>,
    /// ラッチの値をシフトレジスタに入れる 2CLK（`clock` の値）の列（4 つの輪）と、その頭と数。`clock` は表示が
    /// 動いている間の 2CLK の数。
    #[serde(default)]
    load_at: [u32; 4],
    #[serde(default)]
    head: u8,
    #[serde(default)]
    loads: u8,
    #[serde(default)]
    clock: u32,
    /// ラッチした ACRTC の属性（20 bit）。
    #[serde(default)]
    pub attr: u32,
    /// 進んでいる CPU のパレットの書込み。
    #[serde(default)]
    writes: Vec<PalWrite>,
    /// 最近の 2 つの書込みが写しを待たせる縁（受けた縁 g と、バスサイクルの終わりの縁 e。g＜n≦e の縁 n では
    /// 写しを始めない）。
    #[serde(default)]
    busy: [(u64, u64); 2],
    /// 進んでいる写しの始まりの縁と、写した語の数。
    #[serde(default)]
    copy: Option<u64>,
    #[serde(default)]
    copied: u8,
    /// 直前の HSYNC の写しの印の縁 A と写しの始まりの縁 s（A＜g≦s＋64 の縁 g では CPU の書込みを受けない）。
    #[serde(default)]
    last_copy: Option<(u64, u64)>,
    /// 画面（`RASTER_W`×`RASTER_H`、$0RGB）。保存には入れない。
    #[serde(skip, default = "blank_frame")]
    pub frame: Vec<u16>,
    /// 終わったフレームの数（ラスタ 0 に戻った回数）。
    pub frames: u64,
    /// VIDEO_IRQ の許可（bit 2–0）と保留（bit 9–8）。
    pub irq_ctrl: u16,
    pub pending: u16,
    /// 保留が 0 から立った 2CLK の時刻と、ACRTC の IRQ が立った 2CLK の時刻（68000 がスロットの途中で IPL を
    /// 取り込む。OI-146）。
    #[serde(default)]
    pub pending_at: Time,
    #[serde(default)]
    acrtc_irq: bool,
    #[serde(default)]
    pub acrtc_irq_at: Time,
    /// LINE_CMP（8 bit）。
    pub line_cmp: u16,
    hblank: bool,
    vblank: bool,
    /// 今のラスタに DISP1 が出たか（次のラスタの VBlank）。
    #[serde(default)]
    seen: bool,
    /// 直前の HSYNC の始まりの時刻（パレットの写し、Main RAM のリフレッシュ）。
    pub hsync_at: Time,
    /// LINE（ラインの 2CLK 1 からそのラスタの番号。VSYNC の始まりから数える）。
    pub raster: u16,
    /// HSYNC の数（Main RAM のリフレッシュ。DR-026）と、その前の HSYNC の始まりの時刻（テレビの模型）。
    #[serde(default)]
    pub lines: u64,
    #[serde(default)]
    pub hsync_prev: Time,
    /// 今のフレームと前のフレームの始まり（ラスタ 0 の HSYNC）の時刻（テレビの模型）。
    #[serde(default)]
    pub frame_at: Time,
    #[serde(default)]
    pub frame_prev: Time,
    /// HDL の模型に渡す記録（DR-167）。`Some` の間だけ取る。保存には入れない。
    #[serde(skip)]
    pub probe: Option<Box<Probe>>,
    /// 映像の線のベンド（DR-223）。手を加えていなければ `None`。
    #[serde(default)]
    pub bend: Option<Box<VideoBend>>,
    /// ラスタごとのラインの始まり（2CLK 0 の時刻）。音を映像に混ぜる（`amix`、DR-226）ときだけ持つ。
    #[serde(default)]
    pub line_t: Option<Vec<Time>>,
    /// VIDEO OUT の記録（`vmix`、DR-226）。ケーブルを挿したときだけ持つ。記録の間は `run_plain` を使わない。
    #[serde(default)]
    pub scope: Option<Box<VideoScope>>,
}

impl Default for Video {
    fn default() -> Self {
        Self::new()
    }
}

impl Video {
    pub fn new() -> Self {
        Self {
            back: [0; 16],
            front: [0; 16],
            direct: false,
            shift: 0,
            left: 0,
            sub: 0,
            latch: 0,
            pend: None,
            load_at: [0; 4],
            head: 0,
            loads: 0,
            clock: 0,
            attr: 0,
            writes: Vec::new(),
            busy: [(0, 0); 2],
            copy: None,
            copied: 0,
            last_copy: None,
            frame: blank_frame(),
            frames: 0,
            irq_ctrl: 0,
            pending: 0,
            pending_at: 0,
            acrtc_irq: false,
            acrtc_irq_at: 0,
            line_cmp: 0,
            hblank: false,
            vblank: false,
            seen: false,
            hsync_at: 0,
            raster: 0,
            lines: 0,
            hsync_prev: 0,
            frame_at: 0,
            frame_prev: 0,
            probe: None,
            bend: None,
            line_t: None,
            scope: None,
        }
    }

    /// ACRTC の 2CLK の後（`t` はその立上り）：画素を 1 つ出し、ブランキングと割込みを更新する。表示の読出しは
    /// VRAM の読出しの間に合わない bit（`read`、DR-083）を通す。
    pub fn tick(&mut self, acrtc: &Hd63484, vram: &VramMem, read: &mut AccessTime, t: Time) {
        let m = t / PERIOD_16M;
        if self.copy.is_some() || !self.writes.is_empty() {
            self.settle(m);
        }
        let a = acrtc.irq();
        if a && !self.acrtc_irq {
            self.acrtc_irq_at = t;
        }
        self.acrtc_irq = a;
        if !acrtc.display_running() {
            // STR＝0：DISP1 が出ないので HBlank は 1。HSYNC が来ないので VBlank と LINE は保つ [P]
            self.hblank_edge(true, t);
            if self.probe.is_some() | self.scope.is_some() {
                self.tap(acrtc, t, 0);
            }
            return;
        }
        let (dot, raster) = acrtc.beam();
        let o = acrtc.display_out();
        self.clock = self.clock.wrapping_add(1);
        if dot == 0 {
            self.hsync_prev = self.hsync_at;
            self.hsync_at = t;
            self.lines += 1;
            if raster == 0 {
                self.frames += 1;
                self.frame_prev = self.frame_at;
                self.frame_at = t;
            }
            // VBlank：前のラスタに DISP1 がなかった（VIQ。HSYNC の始まりで変わる）
            let vb = !self.seen;
            if vb && !self.vblank && self.irq_ctrl & VIRQ_VBL_EN != 0 {
                self.set_pending(VIRQ_VBL, t);
            }
            self.vblank = vb;
            self.seen = false;
            self.start_copy(t);
            if let Some(lt) = self.line_t.as_mut()
                && let Some(x) = lt.get_mut(usize::from(raster))
            {
                *x = t;
            }
        } else {
            self.raster = raster;
        }
        self.seen |= o.disp1;
        if let Some(a) = o.attr {
            self.attr = a;
        }
        let index = if self.left | self.loads != 0 || o.fetch.is_some() || self.pend.is_some() {
            self.shift_out(&o, vram, read)
        } else {
            0
        };
        let color = if o.disp1 || o.disp2 {
            let mut i = usize::from(index);
            if o.cud1 || o.cud2 {
                i ^= 15;
            }
            if self.attr & ATTR_BLINK1 != 0 {
                i &= 7;
            }
            let c = match self.palette_address(m) {
                Some(Some(n)) => self.front[n],
                Some(None) => 0,
                None => self.front[i],
            };
            match &mut self.bend {
                Some(b) => b.color(c),
                None => c,
            }
        } else {
            0
        };
        if usize::from(dot) < RASTER_W && usize::from(raster) < RASTER_H {
            self.frame[usize::from(raster) * RASTER_W + usize::from(dot)] = color;
        }
        self.hblank_edge(!o.disp1, t);
        if self.probe.is_some() | self.scope.is_some() {
            self.tap(acrtc, t, color);
        }
    }

    /// 割込みの保留を立てる（0 から立った時刻を覚える）。
    #[inline]
    fn set_pending(&mut self, bit: u16, t: Time) {
        if self.pending == 0 {
            self.pending_at = t;
        }
        self.pending |= bit;
    }

    /// 試験の記録（DR-167）と VIDEO OUT の記録（`vmix`、DR-226）に、この 2CLK を渡す（熱い道に入れない）。
    #[cold]
    #[inline(never)]
    fn tap(&mut self, acrtc: &Hd63484, t: Time, color: u16) {
        if self.probe.is_some() {
            self.record(acrtc, t, color);
        }
        if let Some(s) = self.scope.as_deref_mut() {
            s.push(t, acrtc.sync_pins(), color);
        }
    }

    /// 記録を 1 つ足す（DR-167）。描画のメモリサイクルは、まだ済んでいないサイクルの数が 1 つ減った 2CLK に、
    /// 前の先頭のサイクルが済んだとする（`Hd63484::tick` は、空のときだけ次の段階を作り、作った 2CLK には
    /// サイクルを済ませない）。
    #[cold]
    #[inline(never)]
    fn record(&mut self, acrtc: &Hd63484, t: Time, color: u16) {
        let (dot, raster) = acrtc.beam();
        let (hsync, vsync) = acrtc.sync_pins();
        let rec = ProbeRec {
            t,
            running: acrtc.display_running(),
            dot,
            raster,
            out: acrtc.display_out(),
            hsync,
            vsync,
            mem: None,
            color,
            vblank: self.vblank,
            hblank: self.hblank,
            pending: self.pending,
            line: self.raster,
        };
        let q = acrtc.mem_queue();
        let Some(p) = self.probe.as_mut() else {
            return;
        };
        let mem = match p.queue {
            (n, Some(op)) if n > 0 && q.0 + 1 == n => Some(op),
            _ => None,
        };
        p.queue = q;
        p.recs.push(ProbeRec { mem, ..rec });
    }

    /// 表示のラッチとシフトレジスタ（74LS377×2、74LS194×4、74LS169）を 1 ドット進め、画素の番号を返す。
    #[inline]
    fn shift_out(&mut self, o: &DisplayOut, vram: &VramMem, read: &mut AccessTime) -> u16 {
        let zoom = ((self.attr >> 12) & 15) as u8 + 1;
        if let Some(v) = self.pend.take() {
            self.latch = v;
        }
        if self.loads > 0 && self.load_at[usize::from(self.head)] == self.clock {
            self.shift = self.latch;
            self.left = 4;
            self.sub = zoom;
            self.head = (self.head + 1) & 3;
            self.loads -= 1;
        }
        let mut index = 0;
        if self.left > 0 {
            index = self.shift & 15;
            self.sub = self.sub.saturating_sub(1);
            if self.sub == 0 {
                self.shift >>= 4;
                self.left -= 1;
                self.sub = zoom;
            }
        }
        if let Some(a) = o.fetch {
            let w = read.read(vram.0[(a & 0xFFFF) as usize], || 0xFFFF);
            self.pend = Some(match &mut self.bend {
                Some(b) => b.word(w),
                None => w,
            });
            if self.loads < 4 {
                let due = 4 - ((self.attr >> 8) & 3);
                let n = usize::from((self.head + self.loads) & 3);
                self.load_at[n] = self.clock.wrapping_add(due);
                self.loads += 1;
            }
        }
        index
    }

    /// HBlank（DISP1 が出ていない）のレベルと、その立上りの割込みの保留（VPR）。
    #[inline]
    fn hblank_edge(&mut self, hb: bool, t: Time) {
        if hb && !self.hblank && self.irq_ctrl & VIRQ_HBL_EN != 0 {
            let cmp = self.irq_ctrl & VIRQ_LINE_CMP == 0 || self.raster & 0xFF == self.line_cmp;
            if cmp {
                self.set_pending(VIRQ_HBL, t);
            }
        }
        self.hblank = hb;
    }

    /// HSYNC の始まり `hs`：写しの印を立て、写しの始まりの縁を決める。前の写しが残っていれば済ませる
    /// （ラインが写しより短いとき）。
    fn start_copy(&mut self, hs: Time) {
        if let Some(s) = self.copy {
            self.settle(s + COPY_EDGES);
        }
        let a = hsync_request(hs);
        let s = self.copy_start(a);
        self.copy = Some(s);
        self.copied = 0;
        self.last_copy = Some((a, s));
    }

    /// 写しの印を縁 `a` で立てたときの、写しの始まりの縁：`a` の後の最初の q0 の縁で、CPU の書込みが進んで
    /// いれば（受けてからバスサイクルが終わる縁まで）その後の最初の q0 の縁。
    fn copy_start(&self, a: u64) -> u64 {
        let mut n = q0_after(a);
        loop {
            let mut moved = false;
            for &(g, e) in &self.busy {
                if g < n && n <= e {
                    n = q0_after(e);
                    moved = true;
                }
            }
            if !moved {
                return n;
            }
        }
    }

    /// 縁 `m` までの、パレットへの書込み（CPU の書込みと写し）を済ませる。写しの間は CPU の書込みを受けないので、
    /// 写しより前に受けた書込み、写し、写しの後に受けた書込みの順になる。
    fn settle(&mut self, m: u64) {
        if let Some(s) = self.copy {
            self.settle_writes(m, s);
            while self.copied < 16 && s + 4 * u64::from(self.copied) + 3 <= m {
                let k = usize::from(self.copied);
                self.front[k] = self.back[k];
                self.copied += 1;
            }
            if self.copied == 16 && m >= s + COPY_EDGES {
                self.copy = None;
            }
        }
        self.settle_writes(m, u64::MAX);
    }

    /// 縁 `before` より前に受けた書込みのうち、縁 `m` までの分を済ませる。
    fn settle_writes(&mut self, m: u64, before: u64) {
        let (back, front) = (&mut self.back, &mut self.front);
        for w in self.writes.iter_mut().filter(|w| w.g < before) {
            let n = usize::from(w.n);
            if !w.back && w.g < m {
                back[n] = w.value;
                w.back = true;
            }
            if w.direct && w.g + 4 <= m {
                front[n] = w.value;
            }
        }
        self.writes
            .retain(|w| !w.back || (w.direct && m <= w.g + 4));
    }

    /// 縁 `m` の後に表の番地が切り替わっていれば、その番地（`None` は WE の縁で、表の出力が浮いて黒）。
    #[inline]
    fn palette_address(&self, m: u64) -> Option<Option<usize>> {
        if let Some(s) = self.copy
            && m >= s
            && m < s + COPY_EDGES
        {
            let r = m - s;
            return Some((r % 4 != 2).then_some((r / 4) as usize));
        }
        for w in &self.writes {
            if w.direct && m > w.g && m <= w.g + 4 {
                return Some((m != w.g + 3).then_some(usize::from(w.n)));
            }
        }
        None
    }

    /// `run_plain` を呼べるか（DR-137）：シフトレジスタも読んだ語の列も空で、パレットの写しも CPU の書込みも
    /// 進んでいない。
    #[inline]
    pub fn can_run_plain(&self) -> bool {
        self.left == 0
            && self.loads == 0
            && self.pend.is_none()
            && self.copy.is_none()
            && self.writes.is_empty()
            && self.probe.is_none()
            && self.scope.is_none()
            && !self.bend.as_ref().is_some_and(|b| b.rgb_float)
    }

    /// `Hd63484::run_plain` で進めた `n` 個の 2CLK（`o` はそのピン。区間の中は同じ）を、`tick` を続けて
    /// 呼んだのと同じに進める（DR-137）。語を読まず、属性も出ないので、画素はどれも同じ色になる。DISP1 は
    /// 区間の中で変わらないので、HBlank の立上りは最初の 2CLK（時刻 `t`）だけで見ればよい。ラインの頭（2CLK 0）は
    /// 含まない。
    pub fn run_plain(&mut self, acrtc: &Hd63484, n: u16, o: DisplayOut, t: Time) {
        debug_assert!(self.can_run_plain() && acrtc.display_running());
        let (last, raster) = acrtc.beam();
        let first = last + 1 - n;
        debug_assert!(first > 0);
        self.raster = raster;
        self.clock = self.clock.wrapping_add(u32::from(n));
        let mut i = 0;
        if o.cud1 || o.cud2 {
            i ^= 15;
        }
        if self.attr & ATTR_BLINK1 != 0 {
            i &= 7;
        }
        if usize::from(raster) < RASTER_H {
            let base = usize::from(raster) * RASTER_W;
            let a = usize::from(first).min(RASTER_W);
            let b = (usize::from(last) + 1).min(RASTER_W);
            if a < b {
                let color = match (&mut self.bend, o.disp1 || o.disp2) {
                    (_, false) => 0,
                    (Some(bd), true) => bd.color(self.front[i]),
                    (None, true) => self.front[i],
                };
                self.frame[base + a..base + b].fill(color);
            }
        }
        self.seen |= o.disp1;
        self.hblank_edge(!o.disp1, t);
    }

    /// CPU のパレットの書込みを VPC が受ける縁（S0 の縁が `e0`。DR-162）：S4 の縁 e0＋4 から、写しの印が立って
    /// から写しが終わるまで（A＜g≦s＋64）を除いた最初の偶数の縁。`next_hs` は、まだ見ていない次の HSYNC の
    /// 始まり。
    pub fn palette_grant(&self, e0: u64, next_hs: Option<Time>) -> u64 {
        let mut g = e0 + 4;
        if let Some((a, s)) = self.last_copy
            && a < g
            && g <= s + COPY_EDGES
        {
            g = s + COPY_EDGES + 2;
        }
        if let Some(hs) = next_hs {
            let a = hsync_request(hs);
            if a < g {
                let s = self.copy_start(a);
                if g <= s + COPY_EDGES {
                    g = s + COPY_EDGES + 2;
                }
            }
        }
        g
    }

    /// VPC が縁 `g` で受けた書込み（語の番号 `n`）を入れる。`end` はバスサイクルの終わりの縁（AS が戻り、VPC が
    /// 次を受けられる縁）、`now` は基板の時刻（これより前の 2CLK は済んでいる）。
    pub fn palette_write(&mut self, now: Time, g: u64, end: u64, n: usize, value: u16) {
        if now > 0 {
            self.settle((now - 1) / PERIOD_16M);
        }
        self.busy = [self.busy[1], (g, end)];
        self.writes.push(PalWrite {
            g,
            n: n as u8,
            value: value & 0x0FFF,
            direct: self.direct,
            back: false,
        });
    }

    /// VBlank と HBlank のレベル（Fabric のトリガ 1・2）。
    pub fn blank_levels(&self) -> (bool, bool) {
        (self.vblank, self.hblank)
    }

    /// 映像の割込みの要求（ACRTC の IRQ を除く）。
    pub fn irq(&self) -> bool {
        self.pending != 0
    }

    /// VIDEO_IRQ の読出し。
    pub fn read_irq(&self) -> u16 {
        (self.irq_ctrl & 7)
            | self.pending
            | if self.hblank { VIRQ_HBLANK } else { 0 }
            | if self.vblank { VIRQ_VBLANK } else { 0 }
    }

    /// VIDEO_IRQ の書込み：bit 2–0 が許可、bit 9–8 は 1 を書くと保留を消す（W1C）。許可を下げると保留も消す。
    pub fn write_irq(&mut self, v: u16) {
        self.irq_ctrl = v & 7;
        self.pending &= !(v & (VIRQ_VBL | VIRQ_HBL));
        if self.irq_ctrl & VIRQ_VBL_EN == 0 {
            self.pending &= !VIRQ_VBL;
        }
        if self.irq_ctrl & VIRQ_HBL_EN == 0 {
            self.pending &= !VIRQ_HBL;
        }
    }
}

/// `$0RGB` を 8 bit の RGB にする（各 4 bit を 17 倍）。DAC とアナログの段は扱わない。
pub fn rgb888(c: u16) -> [u8; 3] {
    let n = |s: u16| ((c >> s) & 15) as u8 * 17;
    [n(8), n(4), n(0)]
}
