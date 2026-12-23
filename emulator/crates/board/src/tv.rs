//! 機械の外のテレビの模型（仕様書 §11 のベンド点「映像のクロック」の「同期と色が崩れる。テレビが追従
//! できないことがある」）。
//!
//! 機械はコンポジット（NTSC 互換、240p。仕様書 §07・§10、DR-002）を出す。映像系の 21.47727 MHz を替えると、
//! HSYNC（2CLK×342）、VSYNC（262 ライン）、色副搬送波（÷6）が一緒に動く。テレビは、水平の AFC、垂直の
//! 同期、色の発振（3.579545 MHz の水晶）の 3 つでこれに合わせ、それぞれの引込みの範囲を外れると絵が崩れる。
//! テレビは機械の一部ではないので、模型の値はすべて [P][V]（`Tv` の既定値）。状態を持たず、機械の状態
//! （ACRTC のレジスタ、クロックの周期、画面の配列、時刻）から毎回絵を作る。
//!
//! - 水平：ラインの周波数が中心（この機械の工場出荷の 15.6998 kHz に H-HOLD を合わせた [P]）から ±500 Hz の
//!   内なら引き込む。差に比例して絵が横にずれ、端で 4 µs [P][V]。入力が速いと、テレビの発振は遅れて追うので
//!   絵は左にずれる（DR-228 で向きを直した）。外れると水平の発振は自走し、テレビの
//!   1 ラインに機械の信号の別の時刻が入る：絵は斜めの帯に裂け、帯は流れる。
//! - 垂直：フィールドの周波数が 55〜66 Hz の内なら引き込む（垂直の発振は 55 Hz で自走し、同期はそれより速い
//!   信号だけを引き込む [P][V]）。外れると絵が縦に流れる（帰線の黒い帯が動く）。
//! - 色：色副搬送波と水晶の差が ±500 Hz の内なら引き込み、差に応じて色相がずれる（1 次の PLL の定常の位相差
//!   asin(差/範囲)。端で 90°）[P][V]。外れると位相が唸りの周波数 √(差²−範囲²) で回り、色相が縦に回る縞に
//!   なる。唸りが 300 Hz を超えるとカラーキラーが色を消す [P][V]。水平が外れているときもバーストを取れず
//!   色を消す。
//! - 同期がない（クロックが止まった、STR＝0 で HSYNC が L のまま、ラインがテレビの自走の 10 倍より長い）：
//!   両方の発振が自走し、入力の今の値（出力段が保っている画素。帰線なら黒）の輝度が一様に出る。色は消す [P][V]。
//!
//! Bend モードでは、同期と色を別々に崩せる（DR-224）。色副搬送波の ÷6 のソケットに外の発振器をつなぐと
//! （`clock sc`）、色の引込みはその周波数で決まり、同期は映像系のクロックのまま。VSY の VSYNC の入力を H に
//! 固定すると（`csync vsync=1`）、水平と色は同期したまま垂直だけが自走して縦に流れる。HSYNC の入力を H に
//! 固定すると水平が自走し、バーストも出ないので色を消す。どちらかを L に固定すると同期がない。
//!
//! Bend モードで LINE OUT を BA7230LS の RGB の入力に混ぜると（`amix`、DR-226）、画素にその時刻の電圧が足される。
//! エンコーダがラインごとにクランプするので、残るのはクランプの時刻からの変化で、低い音はほとんど映らない。
//!
//! Bend モードで色副搬送波の発振器を LINE OUT の L で動かすと（`vco sc`、DR-227）、色の引込みをラインごとに
//! 解く（`ScVco`）。引込みの範囲の内では音の電圧に合わせて色相がずれ、外では虹の帯が回り、大きく揺らすと
//! カラーキラーが色を消す。
//!
//! Bend モードで映像系のクロックを LINE OUT の L で動かすと（`vco video`、DR-228）、機械のラインの長さが
//! ラインごとに変わるので、水平の引込みもラインごとに解く（`HVco`）。範囲の内では絵が音に合わせて横に
//! 揺れ、外では裂ける。色副搬送波も ÷6 で動くので、色は `ScVco` で解く。
//!
//! 引込みと外れの間の履歴（ヒステリシス）、PLL の過渡、偏向の振幅の変化は作らない。工場出荷のクロックで
//! 案B（HC 171、VC 262）なら、絵は画面の配列（`Video::frame`）をそのまま `rgb888` にしたものと同じ。

use fc85_core::time::{PERIOD_2CLK, PERIOD_21M, Time, UNITS_PER_SECOND};

use crate::analog::OutLog;
use crate::bend::{CsyncPins, Pin};
use crate::console::System;
use crate::video::{RASTER_H, RASTER_W, rgb888};

const UPS: f64 = UNITS_PER_SECOND as f64;

/// テレビの設定（すべて [P][V]）。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tv {
    /// 水平の発振の中心（Hz）。
    pub h_center: f64,
    /// 水平の AFC の引込みの範囲（±Hz）。
    pub h_range: f64,
    /// 引込みの端での絵の横のずれ（秒）。
    pub h_shift: f64,
    /// これより長いライン（自走の周期の倍数）は、同期として分けられない。
    pub h_sync_max: f64,
    /// 垂直の発振の自走の周波数と、引き込める上限（Hz）。
    pub v_free: f64,
    pub v_max: f64,
    /// 色の発振の中心（Hz）、引込みの範囲（±Hz）、色を消す唸り（Hz）。
    pub sc_center: f64,
    pub sc_range: f64,
    pub sc_kill: f64,
}

impl Default for Tv {
    fn default() -> Self {
        Self {
            h_center: UPS / (342 * PERIOD_2CLK) as f64,
            h_range: 500.0,
            h_shift: 4e-6,
            h_sync_max: 10.0,
            v_free: 55.0,
            v_max: 66.0,
            sc_center: UPS / (6 * PERIOD_21M) as f64,
            sc_range: 500.0,
            sc_kill: 300.0,
        }
    }
}

/// テレビに入る信号：機械の出す画素と、その周波数。機械の全体（`System`）がなくても絵を作れるように分ける
/// （FPGA の板から来た絵に同じ模型を掛ける `crates/panel`。DR-272）。
pub struct Signal<'a> {
    /// 画素（`$0RGB`。`RASTER_W`×`RASTER_H`、並びは `Video::frame`）。
    pub frame: &'a [u16],
    /// 映像の側が動いているか（ACRTC の STR）と、今のドットとラスタ。
    pub running: bool,
    pub beam: (u16, u16),
    /// 1 ラインのドット、1 フレームのラスタ、HSYNC の幅（ドット）。
    pub dots: u16,
    pub rasters: u16,
    pub hsync: u16,
    /// 映像系の 21.47727 MHz の周期と、丸める前の周波数（Hz。0 は止まっている）。
    pub p21: Time,
    pub f21: f64,
    /// 色副搬送波（Hz）。
    pub sc_hz: f64,
    pub pins: CsyncPins,
    /// 今と、今のフレームの始まり。
    pub now: Time,
    pub frame_at: Time,
    /// RGB の入力に混ぜる音（`amix`）。
    pub mix: Option<RgbMix<'a>>,
}

impl<'a> Signal<'a> {
    /// 機械の今の信号。
    pub fn new(sys: &'a System) -> Self {
        let a = &sys.ports.acrtc;
        let fr = a.acrtc.frame();
        Self {
            frame: &a.video.frame,
            running: a.acrtc.display_running(),
            beam: a.acrtc.beam(),
            dots: fr.line,
            rasters: fr.rasters,
            hsync: fr.hsync,
            p21: a.video_period(),
            f21: sys.video_clock_hz(),
            sc_hz: sys.subcarrier_hz(),
            pins: sys.csync_pins(),
            now: sys.now(),
            frame_at: a.video.frame_at,
            mix: RgbMix::new(sys),
        }
    }
}

/// 水平の同期の状態。
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Hsync {
    /// 同期がない。
    None,
    /// 外れて自走している。
    Free,
    /// 引き込んだ。絵の横のずれ（ドット、右が正）。
    Locked { shift: i32 },
}

/// 色の状態。
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Chroma {
    /// 引き込んだ。色相のずれ（ラジアン）。
    Locked { hue: f64 },
    /// 外れて、色相が唸りの周波数（Hz、符号つき）で回る。
    Beat { hz: f64 },
    /// カラーキラーで色を消した。
    Killed,
}

/// テレビが見た信号と、引込みの状態。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Status {
    pub h: Hsync,
    pub v_locked: bool,
    pub chroma: Chroma,
    /// 機械のラインとフィールドの周波数、色副搬送波（Hz。止まっていれば 0）。
    pub line_hz: f64,
    pub field_hz: f64,
    pub sc_hz: f64,
}

impl Status {
    /// 1 行で（ホストの表示）。
    pub fn summary(&self) -> String {
        let h = match self.h {
            Hsync::None if self.line_hz == 0.0 => {
                return "テレビ：同期なし（信号が止まった）".into();
            }
            Hsync::None => {
                return format!(
                    "テレビ：同期なし（ライン {:.1} Hz は同期として分けられない）",
                    self.line_hz
                );
            }
            Hsync::Free => "水平が外れた".to_string(),
            Hsync::Locked { shift: 0 } => "水平は同期".to_string(),
            Hsync::Locked { shift } => format!("水平は同期（{shift:+} ドット）"),
        };
        let v = if self.v_locked {
            "垂直は同期"
        } else {
            "垂直が流れる"
        };
        let c = match self.chroma {
            Chroma::Locked { hue: 0.0 } => "色は同期".to_string(),
            Chroma::Locked { hue } => format!("色相 {:+.1}°", hue.to_degrees()),
            Chroma::Beat { hz } => format!("色相が {hz:+.0} Hz で回る"),
            Chroma::Killed => "色が消えた".to_string(),
        };
        format!(
            "テレビ：{h}、{v}、{c}（ライン {:.1} Hz、フィールド {:.2} Hz）",
            self.line_hz, self.field_hz
        )
    }

    /// 工場出荷のクロックと同じに映っているか。
    pub fn normal(&self) -> bool {
        self.h == Hsync::Locked { shift: 0 }
            && self.v_locked
            && self.chroma == Chroma::Locked { hue: 0.0 }
    }
}

/// `$0RGB` を、色相を回し（`cos`、`sin`）色の強さを `gain` 倍して 0RGB の u32 にする（YIQ）。
fn tint(c: u16, cos: f64, sin: f64, gain: f64) -> u32 {
    tint01(rgb01(c), cos, sin, gain)
}

fn plain(c: u16) -> u32 {
    let [r, g, b] = rgb888(c);
    (u32::from(r) << 16) | (u32::from(g) << 8) | u32::from(b)
}

/// RGB の入力の全振幅（BA7230LS の AR・AG・AB。0〜0.7 V。台帳 BA7230LS.md §2.3）。
const RGB_FULL_V: f64 = 0.7;
/// クランプのパルス（PCP）の中ほど：HSYNC の終わりから 10 ドット（VSY は 6〜14。video.md §06）。
const PCP_DOTS: Time = 10;

/// 音を RGB の入力に混ぜる（`amix`、DR-226）ときの、画素ごとの足し分。LINE OUT の L を、抵抗とコンデンサで
/// BA7230LS の AR・AG・AB に足す。BA7230LS は Y・R−Y・B−Y をラインごとに PCP でクランプするので（行列は
/// 線形なので RGB で数えても同じ）、残るのはクランプの時刻からの変化だけになる：画素の時刻の電圧から、その
/// ラインのクランプの時刻の電圧を引く [P]。
pub struct RgbMix<'a> {
    /// R・G・B の利得を全振幅で割ったもの（1 V あたりの 0〜1 の単位）。
    gains: [f64; 3],
    line_t: &'a [Time],
    log: &'a OutLog,
    dot: Time,
    clamp: Time,
}

impl<'a> RgbMix<'a> {
    fn new(sys: &'a System) -> Option<Self> {
        let gains = sys.rgb_mix()?;
        let a = &sys.ports.acrtc;
        let line_t = a.video.line_t.as_deref()?;
        let log = sys.analog.out_log.as_deref()?;
        let hsync = a.acrtc.frame().hsync;
        Some(Self::from_log(gains, line_t, log, a.video_period(), hsync))
    }

    /// 利得（V/V）、ラスタごとのラインの始まりの時刻、LINE OUT の L の記録、映像系の周期、HSYNC の幅（ドット）から。
    pub fn from_log(
        gains: [f64; 3],
        line_t: &'a [Time],
        log: &'a OutLog,
        p21: Time,
        hsync: u16,
    ) -> Self {
        let dot = 4 * p21;
        Self {
            gains: gains.map(|g| g / RGB_FULL_V),
            line_t,
            log,
            dot,
            clamp: (Time::from(hsync) + PCP_DOTS) * dot,
        }
    }

    /// ラスタ r のラインの始まりの時刻と、クランプの時刻の電圧。まだ始まっていないラインは `None`。
    fn line(&self, r: usize) -> Option<(Time, f64)> {
        let lt = *self.line_t.get(r)?;
        (lt > 0).then(|| (lt, self.log.at_time(lt + self.clamp)))
    }

    /// ライン（`line`）のドット d の画素の R・G・B の足し分（0〜1 の単位）。
    fn at(&self, (lt, clamp): (Time, f64), d: usize) -> [f64; 3] {
        let v = self.log.at_time(lt + d as Time * self.dot) - clamp;
        self.gains.map(|g| g * v)
    }
}

/// `$0RGB` の色ごとの答えの表：色相の回しが同じ間は、色が同じなら同じ答えになる（4096 通り）。
struct TintLut {
    /// 今の回しの番号（0 は表の空の印）と、その（cos、sin、色の強さ）。
    turn: u32,
    tint: Option<(f64, f64, f64)>,
    /// 色ごとの、答えを出した回しの番号と、答え。
    memo: Vec<(u32, u32)>,
}

impl TintLut {
    fn new() -> Self {
        Self {
            turn: 1,
            tint: None,
            memo: vec![(0, 0); 0x1000],
        }
    }

    /// 回しを決める（`None` は回さない）。前と同じなら表を使い続ける。
    fn set(&mut self, tint: Option<(f64, f64, f64)>) {
        if tint != self.tint {
            self.tint = tint;
            self.turn += 1;
        }
    }

    #[inline]
    fn get(&mut self, c: u16) -> u32 {
        let i = usize::from(c & 0x0FFF);
        let (turn, v) = self.memo[i];
        if turn == self.turn {
            return v;
        }
        let v = match self.tint {
            None => plain(c),
            Some((cos, sin, gain)) => tint(c, cos, sin, gain),
        };
        self.memo[i] = (self.turn, v);
        v
    }
}

/// バーストの中ほど：HSYNC の終わりから 8 ドット（VSY の BFP は 2〜14。video.md §06）。
const BURST_DOTS: Time = 8;
/// カラーキラーの検出の時定数（秒）[P][V]。
const KILL_TAU: f64 = 0.01;
/// 引込みを、記録の最初のラインのこの本数前から解き始める（位相差が落ち着くのは 5 ラインほど）。
const SC_WARMUP: Time = 64;
/// 1 ラインを分けて解く数。
const SC_STEPS: Time = 4;
/// バーストの間がこのライン数より空いたら、その時刻の定常の値から解き直す（表示を止めていたなど）。
const SC_GAP: Time = 8;

/// 絵のラインの色の引込み（`vco sc`、DR-227）。
#[derive(Clone, Copy, Debug, PartialEq)]
struct Hue {
    /// バーストの時刻の位相差（ラジアン）。
    phase: f64,
    /// ラインの中で位相差が進む速さ（ラジアン／ドット）。
    drift: f64,
    /// カラーキラーが色を消した。
    killed: bool,
}

/// 色副搬送波の発振器を音で動かす（`vco sc`、DR-227）ときの、テレビの色の引込み。テレビの色の発振（水晶）は
/// バーストごとに位相差 φ の正弦で直され、その間は直した周波数のまま走る：1 次の PLL（Adler の式）
/// dφ/dt＝2π（Δf − 範囲×sin φ）。Δf は機械の色副搬送波と水晶の差で、発振器の中心と、LINE OUT の L の電圧×感度
/// で動く。Δf が一定なら `Tv::status` の定常の値（範囲の内で sin φ＝Δf/範囲、外で唸り √(Δf²−範囲²)）になる。
/// ラインの中の画素は、バーストからの時間だけ位相差が進む。カラーキラーは定常の唸りを `KILL_TAU` でならして
/// 決める（Δf が一定なら `Tv::status` と同じ）[P][V]。テレビの模型は状態を持たないので、記録の最初のラインより
/// `SC_WARMUP` 本前から、その時刻の Δf の定常の値で解き始める。
struct ScVco<'a> {
    /// 発振器の中心と水晶の差（Hz）と、感度（Hz/V）。
    offset: f64,
    k: f64,
    range: f64,
    kill: f64,
    log: &'a OutLog,
    line_t: &'a [Time],
    /// ドットとラインの周期、ラインの始まりからバーストまで（時刻の単位）。
    dot: Time,
    line: Time,
    burst: Time,
}

impl<'a> ScVco<'a> {
    fn new(sys: &'a System, tv: &Tv) -> Option<Self> {
        let (center, k) = sys.sc_vco()?;
        let a = &sys.ports.acrtc;
        let line_t = a.video.line_t.as_deref()?;
        let log = sys.analog.out_log.as_deref()?;
        let dot = 4 * a.video_period();
        let fr = a.acrtc.frame();
        // 1 mHz より小さい差（浮動小数の誤差。`Tv::status` と同じ）は 0
        let offset = center - tv.sc_center;
        Some(Self {
            offset: if offset.abs() < 1e-3 { 0.0 } else { offset },
            k,
            range: tv.sc_range,
            kill: tv.sc_kill,
            log,
            line_t,
            dot,
            line: Time::from(fr.line).max(1) * dot,
            burst: (Time::from(fr.hsync) + BURST_DOTS) * dot,
        })
    }

    /// 時刻 `t` の Δf（Hz）。
    fn df(&self, t: Time) -> f64 {
        self.offset + self.k * self.log.at_time(t)
    }

    /// Δf の定常の唸り（Hz。範囲の内は 0）。
    fn beat(&self, df: f64) -> f64 {
        (df * df - self.range * self.range).max(0.0).sqrt()
    }

    /// 時刻 `t` の Δf の定常の位相差（唸りなら、時刻で回した位相）。
    fn steady(&self, df: f64, t: Time) -> f64 {
        if df.abs() <= self.range {
            (df / self.range).asin()
        } else {
            (self.beat(df) * t as f64 / UPS).fract() * std::f64::consts::TAU * df.signum()
        }
    }

    /// 位相差 `phi` とならした唸り `lp` を、時刻 `from` から `to` まで進める（1 ラインを `SC_STEPS` に分ける）。
    fn step(&self, phi: &mut f64, lp: &mut f64, from: Time, to: Time) {
        use std::f64::consts::{PI, TAU};
        let n = (to - from).div_ceil((self.line / SC_STEPS).max(1)).max(1);
        let h = (to - from) as f64 / n as f64;
        let dt = h / UPS;
        let a = 1.0 - (-dt / KILL_TAU).exp();
        for i in 0..n {
            let df = self.df(from + ((i as f64 + 0.5) * h) as Time);
            *phi += dt * TAU * (df - self.range * phi.sin());
            *lp += (self.beat(df) - *lp) * a;
        }
        *phi = (*phi + PI).rem_euclid(TAU) - PI;
    }

    /// ラスタごとの引込み（`RASTER_H` 本）。まだ始まっていないラスタは、音のないときの定常の値。
    fn hues(&self) -> Vec<Hue> {
        let still = Hue {
            phase: self.steady(self.offset, 0),
            drift: 0.0,
            killed: self.beat(self.offset) > self.kill,
        };
        let mut out = vec![still; RASTER_H];
        let mut order: Vec<usize> = (0..self.line_t.len().min(RASTER_H))
            .filter(|&r| self.line_t[r] > 0)
            .collect();
        order.sort_by_key(|&r| self.line_t[r]);
        let Some(&first) = order.first() else {
            return out;
        };
        let start = (self.line_t[first] + self.burst).saturating_sub(SC_WARMUP * self.line);
        let mut t = start;
        let mut phi = self.steady(self.df(t), t);
        let mut lp = self.beat(self.df(t));
        let ws = std::f64::consts::TAU * self.dot as f64 / UPS;
        for r in order {
            let tb = self.line_t[r] + self.burst;
            if tb > t + SC_GAP * self.line {
                phi = self.steady(self.df(tb), tb);
                lp = self.beat(self.df(tb));
            } else if tb > t {
                self.step(&mut phi, &mut lp, t, tb);
            }
            t = tb.max(t);
            out[r] = Hue {
                phase: phi,
                drift: ws * (self.df(tb + self.line / 2) - self.range * phi.sin()),
                killed: lp > self.kill,
            };
        }
        out
    }
}

/// 一定の色の引込み（`Tv::status`）の、テレビのラインの時刻 `t`（秒）の色相の回し（cos、sin、色の強さ）。
/// 回さないなら `None`。
fn static_tint(chroma: Chroma, t: f64) -> Option<(f64, f64, f64)> {
    match chroma {
        Chroma::Locked { hue: 0.0 } => None,
        Chroma::Locked { hue } => Some((hue.cos(), hue.sin(), 1.0)),
        Chroma::Beat { hz } => {
            let ph = (hz * t).fract() * std::f64::consts::TAU;
            Some((ph.cos(), ph.sin(), 1.0))
        }
        Chroma::Killed => Some((1.0, 0.0, 0.0)),
    }
}

/// 続く画素の、色相の回し（`Hue`）の cos と sin。隣のドットへは角の和の式で進め、ラスタが替わったときとドットが
/// 飛んだときは計算し直す（1 ラインで積もる誤差は 1e-13 ほどで、8 bit に丸めた色には出ない）。
struct Spin {
    burst_dot: f64,
    r: usize,
    d: usize,
    /// 今の回しと、1 ドットの分の回し（cos、sin）。
    turn: (f64, f64),
    step: (f64, f64),
}

impl Spin {
    fn new(burst_dot: f64) -> Self {
        Self {
            burst_dot,
            r: usize::MAX,
            d: 0,
            turn: (1.0, 0.0),
            step: (1.0, 0.0),
        }
    }

    /// ラスタ `r`（引込み `h`）のドット `d` の回し。
    #[inline]
    fn at(&mut self, h: &Hue, r: usize, d: usize) -> (f64, f64) {
        if r == self.r && d == self.d.wrapping_add(1) {
            let ((c, s), (cd, sd)) = (self.turn, self.step);
            self.turn = (c * cd - s * sd, s * cd + c * sd);
        } else if r != self.r || d != self.d {
            if r != self.r {
                self.step = (h.drift.cos(), h.drift.sin());
            }
            let ph = h.phase + h.drift * (d as f64 - self.burst_dot);
            self.turn = (ph.cos(), ph.sin());
        }
        (self.r, self.d) = (r, d);
        self.turn
    }

    /// ラスタ `r` の引込み `h`（DR-227）で、ドット `d` の画素 `c` の色相を回す。黒は回しても黒。
    #[inline]
    fn shade(&mut self, c: [f64; 3], h: &Hue, r: usize, d: usize) -> u32 {
        if c == [0.0; 3] {
            0
        } else if h.killed {
            tint01(c, 1.0, 0.0, 0.0)
        } else if h.phase == 0.0 && h.drift == 0.0 {
            pack01(c)
        } else {
            let (cos, sin) = self.at(h, r, d);
            tint01(c, cos, sin, 1.0)
        }
    }
}

/// 映像系のクロックを音で動かす（`vco video`、DR-228）ときの、テレビの水平の引込み。機械のラインの長さが
/// ラインごとに変わるので、テレビの水平の発振をラインごとに進める。テレビのラインの頭 τ と、いちばん近い
/// 機械の HSYNC の始まり s の差 e＝τ−s を比べ（のこぎり波の比較で、±`h_shift` で頭打ち）、次の周期を
/// 自走の周期より e÷`h_shift`×（引込みの端の周期の差）だけ縮める。機械のラインが一定なら、e は
/// `Tv::status` の定常の横のずれになる（入力が速いとテレビは遅れて追い、絵は左にずれる）。範囲を外れると
/// e が 1 ラインを回り、絵が裂ける。テレビの横の走査は自走のラインを `RASTER_W` に分けた速さで、機械の
/// ドットの長さとは違う（機械のクロックが上がると絵は横に縮む）。縦は、フィールドの頭（垂直が同期していれば
/// VSYNC、流れていれば自走の格子）からの時間でテレビの行を決める（`rows`）。|e|≦`h_shift` のラインだけ
/// バーストを取って色を出す。時刻はどれも時刻の単位 [P][V]。
struct HVco {
    /// 機械のラインの始まりの時刻とラスタ（時刻の順。記録の 1 フレーム分）。
    syncs: Vec<(f64, usize)>,
    /// 機械の 1 ラインのドットの数、1 フレームのラスタの数と長さ。
    dots: f64,
    rasters: f64,
    frame: f64,
    /// テレビの自走のラインの周期、引込みの端の周期の差、比較の頭打ち。
    th0: f64,
    dtmax: f64,
    hs: f64,
    now: f64,
    /// 今と前のフレームの始まり（VSYNC）。垂直の自走の周期。
    tf: f64,
    tf_prev: f64,
    tv0: f64,
    v_locked: bool,
}

impl HVco {
    fn new(sys: &System, tv: &Tv, v_locked: bool) -> Option<Self> {
        sys.video_vco()?;
        // HSYNC の入力を H にした（DR-224）ら、テレビの水平は自走のまま（一定の模型で描く）
        if sys.csync_pins().hsync == Pin::High {
            return None;
        }
        let a = &sys.ports.acrtc;
        let mut syncs: Vec<(f64, usize)> = a
            .video
            .line_t
            .as_deref()?
            .iter()
            .enumerate()
            .filter(|&(_, &t)| t > 0)
            .map(|(r, &t)| (t as f64, r))
            .collect();
        if syncs.len() < 2 {
            return None;
        }
        syncs.sort_by(|x, y| x.0.total_cmp(&y.0));
        let fr = a.acrtc.frame();
        let (tf, tf_prev) = (a.video.frame_at as f64, a.video.frame_prev as f64);
        let n = syncs.len();
        let frame = if tf_prev > 0.0 && tf > tf_prev {
            tf - tf_prev
        } else {
            (syncs[n - 1].0 - syncs[0].0) / (n - 1) as f64 * f64::from(fr.rasters.max(1))
        };
        let th0 = UPS / tv.h_center;
        Some(Self {
            syncs,
            dots: f64::from(fr.line.max(1)),
            rasters: f64::from(fr.rasters.max(1)),
            frame,
            th0,
            dtmax: th0 - UPS / (tv.h_center + tv.h_range),
            hs: tv.h_shift * UPS,
            now: sys.now() as f64,
            tf,
            tf_prev,
            tv0: UPS / tv.v_free,
            v_locked,
        })
    }

    /// 時刻 `t` の機械の信号のラスタとドット（記録の 1 フレームに折り返す）。`near` は前に見たラインの番号（続けて
    /// 引くとき、たいてい同じラインか次のライン。答えには効かない）。
    fn at(&self, t: f64, near: &mut usize) -> (usize, usize) {
        let s0 = self.syncs[0].0;
        let t = s0 + (t - s0).rem_euclid(self.frame);
        let after = |i: usize| self.syncs.get(i).is_none_or(|s| t < s.0);
        let mut i = *near;
        if !(self.syncs[i].0 <= t && after(i + 1)) {
            i += 1;
            if !(i < self.syncs.len() && self.syncs[i].0 <= t && after(i + 1)) {
                i = self.syncs.partition_point(|s| s.0 <= t).max(1) - 1;
            }
            *near = i;
        }
        let (s, r) = self.syncs[i];
        let next = self.syncs.get(i + 1).map_or(s0 + self.frame, |n| n.0);
        // 浮動小数の誤差（工場出荷の周期でドットの境に来る）で 1 つ前のドットにならないよう、ごく少し足す
        let d = ((t - s) / ((next - s) / self.dots) + 1e-6).floor();
        (r, if d >= 0.0 { d as usize } else { usize::MAX })
    }

    /// 時刻 `tau` にいちばん近い機械の HSYNC の始まり（記録の後は最後のラインの長さで延ばす）。
    fn nearest(&self, tau: f64) -> f64 {
        let n = self.syncs.len();
        let t = |i: usize| self.syncs[i].0;
        let i = self.syncs.partition_point(|s| s.0 <= tau);
        let (before, after) = if i == 0 {
            (t(0) - (t(1) - t(0)), t(0))
        } else if i == n {
            let tl = t(n - 1) - t(n - 2);
            let k = ((tau - t(n - 1)) / tl).floor();
            (t(n - 1) + k * tl, t(n - 1) + (k + 1.0) * tl)
        } else {
            (t(i - 1), t(i))
        };
        if tau - before <= after - tau {
            before
        } else {
            after
        }
    }

    /// テレビのラインの頭 `tau` が入るフィールドの頭。
    fn field_start(&self, tau: f64) -> f64 {
        if !self.v_locked {
            return (tau / self.tv0).floor() * self.tv0;
        }
        let h = self.th0 / 2.0;
        if tau >= self.tf - h {
            self.tf
        } else if tau >= self.tf_prev - h {
            self.tf_prev
        } else {
            self.tf_prev - self.frame
        }
    }

    /// テレビの行ごとの、ラインの頭の時刻と、水平が引き込んでいるか。記録の最初のラインから今まで、テレビの
    /// 水平の発振を進める（最初は、そのラインの長さの定常の差から）。行は、フィールドの頭からの時間を機械の
    /// このフレームの平均のラインの長さで割って決める（一定の模型と同じく、平均の長さが変わっても縦には
    /// 伸び縮みしない。フレームの中でラインの長さが揺れると、その分だけ行が詰まり、間が空く）。空なら描けない。
    fn rows(&self) -> Vec<(f64, bool)> {
        let t0 = self.syncs[0].0;
        let d0 = self.th0 - (self.syncs[1].0 - t0);
        let mut e = if d0.abs() <= self.dtmax {
            d0 / self.dtmax * self.hs
        } else {
            0.0
        };
        let mut tau = t0 + e;
        let mut rows: Vec<Option<(f64, bool)>> = vec![None; RASTER_H];
        let mean = self.frame / self.rasters;
        while tau <= self.now {
            e = tau - self.nearest(tau);
            let y = ((tau - self.field_start(tau)) / mean + 0.5).floor();
            if (0.0..RASTER_H as f64).contains(&y) {
                rows[y as usize] = Some((tau, e.abs() <= self.hs));
            }
            tau += self.th0 - (e / self.hs).clamp(-1.0, 1.0) * self.dtmax;
        }
        // 埋まらなかった行（テレビのラインが長くて飛んだ行と、記録より前の行）は、隣の行から 1 ラインずつ
        let Some(k) = rows.iter().position(Option::is_some) else {
            return Vec::new();
        };
        let (mut last, mut last_y) = (rows[k].unwrap_or_default(), k);
        let mut out = Vec::with_capacity(RASTER_H);
        for (y, row) in rows.iter().enumerate() {
            match *row {
                Some(x) => {
                    (last, last_y) = (x, y);
                    out.push(x);
                }
                None => out.push((last.0 + (y as f64 - last_y as f64) * mean, last.1)),
            }
        }
        out
    }
}

/// `$0RGB` を 0〜1 の RGB にする。
fn rgb01(c: u16) -> [f64; 3] {
    rgb888(c).map(|v| f64::from(v) / 255.0)
}

fn add3(a: [f64; 3], b: [f64; 3]) -> [f64; 3] {
    [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
}

/// 0〜1 の RGB を 0RGB の u32 に（範囲の外は端に）。
#[inline]
fn pack01([r, g, b]: [f64; 3]) -> u32 {
    // 0 以上の数の `round`：0.5 のすぐ下の数を足して切り捨てるのと同じ（関数の呼出しにならない）
    let px = |v: f64| (v.clamp(0.0, 1.0) * 255.0 + 0.499_999_999_999_999_94) as u32;
    (px(r) << 16) | (px(g) << 8) | px(b)
}

/// `tint` の 0〜1 の RGB の形。
fn tint01([r, g, b]: [f64; 3], cos: f64, sin: f64, gain: f64) -> u32 {
    let y = 0.299 * r + 0.587 * g + 0.114 * b;
    let i = 0.596 * r - 0.274 * g - 0.322 * b;
    let q = 0.211 * r - 0.523 * g + 0.312 * b;
    let (i, q) = (gain * (i * cos - q * sin), gain * (i * sin + q * cos));
    pack01([
        y + 0.956 * i + 0.621 * q,
        y - 0.272 * i - 0.647 * q,
        y - 1.106 * i + 1.703 * q,
    ])
}

impl Tv {
    /// 機械の今の信号から、引込みの状態を求める。
    pub fn status(&self, sys: &System) -> Status {
        self.status_of(&Signal::new(sys))
    }

    /// 信号から、引込みの状態を求める。
    pub fn status_of(&self, sig: &Signal) -> Status {
        let f21 = sig.f21;
        let dots = u64::from(sig.dots).max(1);
        let rasters = u64::from(sig.rasters).max(1);
        let none = Status {
            h: Hsync::None,
            v_locked: false,
            chroma: Chroma::Killed,
            line_hz: 0.0,
            field_hz: 0.0,
            sc_hz: 0.0,
        };
        if f21 == 0.0 || !sig.running {
            return none;
        }
        let line = (dots * 4) as f64 / f21;
        let line_hz = 1.0 / line;
        let field_hz = line_hz / rasters as f64;
        let sc_hz = sig.sc_hz;
        // VSY の入力（DR-224）：GND に固定すると CSYNC はもう一方の反転か L のままで、同期として分けられない
        // [P][V]。HSYNC を H に固定すると CSYNC は VSYNC だけになり、K が数え終わったまま BFP も出ない
        // （水平は自走し、色を消す）。VSYNC を H に固定すると CSYNC は HSYNC だけで、BFP は毎ライン（垂直だけが自走）
        let pins = sig.pins;
        if line > self.h_sync_max / self.h_center
            || pins.hsync == Pin::Low
            || pins.vsync == Pin::Low
        {
            return Status {
                line_hz,
                field_hz,
                sc_hz,
                ..none
            };
        }
        let dh = line_hz - self.h_center;
        let h = if pins.hsync == Pin::High {
            Hsync::Free
        } else if dh.abs() <= self.h_range {
            let dot = 4.0 / f21;
            Hsync::Locked {
                shift: (-dh / self.h_range * self.h_shift / dot).round() as i32,
            }
        } else {
            Hsync::Free
        };
        let v_locked = pins.vsync != Pin::High && (self.v_free..=self.v_max).contains(&field_hz);
        // 1 mHz より小さい差（浮動小数の誤差）は 0
        let ds = sc_hz - self.sc_center;
        let ds = if ds.abs() < 1e-3 { 0.0 } else { ds };
        let chroma = if !matches!(h, Hsync::Locked { .. }) {
            Chroma::Killed
        } else if ds.abs() <= self.sc_range {
            Chroma::Locked {
                hue: (ds / self.sc_range).asin(),
            }
        } else {
            let beat = (ds * ds - self.sc_range * self.sc_range).sqrt();
            if beat <= self.sc_kill {
                Chroma::Beat {
                    hz: beat.copysign(ds),
                }
            } else {
                Chroma::Killed
            }
        };
        Status {
            h,
            v_locked,
            chroma,
            line_hz,
            field_hz,
            sc_hz,
        }
    }

    /// テレビに映る絵（`RASTER_W`×`RASTER_H`、0RGB の u32）を `out` に書く。並びは `Video::frame` と同じ
    /// （ラインの頭からのドット、VSYNC の始まりからのライン）。
    pub fn picture(&self, sys: &System, out: &mut Vec<u32>) {
        self.draw(&Signal::new(sys), Some(sys), out);
    }

    /// 信号だけから、テレビに映る絵を書く（音で動かす発振器、`vco` はない）。
    pub fn picture_of(&self, sig: &Signal, out: &mut Vec<u32>) {
        self.draw(sig, None, out);
    }

    /// `sys` があれば、音で動かす発振器（`vco`）も入れる。
    fn draw(&self, sig: &Signal, sys: Option<&System>, out: &mut Vec<u32>) {
        let st = self.status_of(sig);
        out.clear();
        out.resize(RASTER_W * RASTER_H, 0);
        let f = sig.frame;
        let mix = &sig.mix;
        let vco = sys.and_then(|s| ScVco::new(s, self));
        if st.normal()
            && mix.is_none()
            && vco.is_none()
            && sys.is_none_or(|s| s.video_vco().is_none())
        {
            for (o, &c) in out.iter_mut().zip(f.iter()) {
                *o = plain(c);
            }
            return;
        }
        let pixel = |r: usize, d: usize| -> u16 {
            if r < RASTER_H && d < RASTER_W {
                f[r * RASTER_W + d]
            } else {
                0
            }
        };
        let gray = |c: u16| tint(c, 1.0, 0.0, 0.0);
        // 画素の色（0〜1 の RGB）。音を混ぜていれば、その画素の時刻の足し分を足す（クランプの電圧はラスタごと）
        let clamps: Vec<Option<(Time, f64)>> = mix
            .as_ref()
            .map(|m| (0..RASTER_H).map(|r| m.line(r)).collect())
            .unwrap_or_default();
        let color = |r: usize, d: usize| -> [f64; 3] {
            let c = rgb01(pixel(r, d));
            match mix {
                Some(m) if r < RASTER_H && d < RASTER_W => match clamps[r] {
                    Some(l) => add3(c, m.at(l, d)),
                    None => c,
                },
                _ => c,
            }
        };
        // 音を混ぜず、色相の回しがラインの中で変わらなければ、色ごとの表で引く
        let mut lut = TintLut::new();
        let mut spin = Spin::new((Time::from(sig.hsync) + BURST_DOTS) as f64);
        let p21 = sig.p21;
        let dots = usize::from(sig.dots).max(1);
        let rasters = usize::from(sig.rasters).max(1);
        let now = sig.now as f64 / UPS;
        let tf = sig.frame_at as f64 / UPS;
        // 映像のクロックを音で動かす（DR-228）：テレビの水平の引込みをラインごとに解く
        if st.h != Hsync::None
            && let Some(h) = sys.and_then(|s| HVco::new(s, self, st.v_locked))
        {
            let rows = h.rows();
            if !rows.is_empty() {
                let hues = vco.as_ref().map(ScVco::hues);
                let dot_tv = h.th0 / RASTER_W as f64;
                for (y, &(tau, locked)) in rows.iter().enumerate() {
                    let fixed = static_tint(st.chroma, tau / UPS);
                    let mut near = 0;
                    if mix.is_none() && !locked {
                        lut.set(Some((1.0, 0.0, 0.0)));
                        for x in 0..RASTER_W {
                            let (r, d) = h.at(tau + x as f64 * dot_tv, &mut near);
                            out[y * RASTER_W + x] = lut.get(pixel(r, d));
                        }
                        continue;
                    }
                    for x in 0..RASTER_W {
                        let (r, d) = h.at(tau + x as f64 * dot_tv, &mut near);
                        let c = color(r, d);
                        out[y * RASTER_W + x] = if !locked {
                            tint01(c, 1.0, 0.0, 0.0)
                        } else {
                            match hues.as_ref().and_then(|v| v.get(r)) {
                                Some(hue) => spin.shade(c, hue, r, d),
                                None => {
                                    fixed.map_or(pack01(c), |(cos, sin, g)| tint01(c, cos, sin, g))
                                }
                            }
                        };
                    }
                }
                return;
            }
        }
        match st.h {
            Hsync::None => {
                // 入力の今の値（出力段が保つ画素）の輝度
                let held = if sig.running {
                    let (d, r) = sig.beam;
                    pixel(usize::from(r), usize::from(d))
                } else {
                    0
                };
                out.fill(gray(held));
            }
            Hsync::Locked { shift } => {
                let line = (dots as u64 * 4 * p21) as f64 / UPS;
                // テレビの 1 行目の時刻：垂直が同期していればフレームの頭、流れていれば自走の最後のフィールドの頭
                let t0 = if st.v_locked {
                    tf
                } else {
                    let tv0 = 1.0 / self.v_free;
                    ((now / tv0).floor() - 1.0) * tv0
                };
                let vs = ((t0 - tf) / line).floor() as i64;
                // 音で動かす色副搬送波（DR-227）：ラスタごとの引込み。画素の色相はバーストからのドットで進む
                let hues = vco.as_ref().map(ScVco::hues);
                for y in 0..RASTER_H {
                    let r = (y as i64 + vs).rem_euclid(rasters as i64) as usize;
                    let hue = hues.as_ref().and_then(|h| h.get(r));
                    let fixed = static_tint(st.chroma, t0 + y as f64 * line);
                    if mix.is_none() && hue.is_none() {
                        lut.set(fixed);
                        for (x, o) in out[y * RASTER_W..][..RASTER_W].iter_mut().enumerate() {
                            let d = x as i64 - i64::from(shift);
                            *o = lut.get(if d >= 0 { pixel(r, d as usize) } else { 0 });
                        }
                        continue;
                    }
                    for x in 0..RASTER_W {
                        let d = x as i64 - i64::from(shift);
                        let c = if d >= 0 {
                            color(r, d as usize)
                        } else {
                            [0.0; 3]
                        };
                        out[y * RASTER_W + x] = match (hue, fixed) {
                            // 絵が右にずれて信号のない画素（d＜0）は黒
                            (Some(h), _) => spin.shade(c, h, r, d.max(0) as usize),
                            (None, None) => pack01(c),
                            (None, Some((cos, sin, gain))) => tint01(c, cos, sin, gain),
                        };
                    }
                }
            }
            Hsync::Free => {
                // 水平の発振は自走：テレビのライン y、横 x の時刻の信号を映す。ラインの頭は自走の周期の格子
                let dot = 4.0 * p21 as f64 / UPS;
                let line = dots as f64 * dot;
                let frame = rasters as f64 * line;
                let th0 = 1.0 / self.h_center;
                let t0 = if st.v_locked {
                    tf
                } else {
                    let tv0 = 1.0 / self.v_free;
                    ((now / tv0).floor() - 1.0) * tv0
                };
                let first = (t0 / th0).floor();
                lut.set(Some((1.0, 0.0, 0.0)));
                for y in 0..RASTER_H {
                    let row = (first + y as f64) * th0;
                    for x in 0..RASTER_W {
                        let t = row + x as f64 * th0 / RASTER_W as f64;
                        let u = (t - tf).rem_euclid(frame);
                        let r = (u / line) as usize;
                        let d = ((u - r as f64 * line) / dot) as usize;
                        out[y * RASTER_W + x] = if mix.is_none() {
                            lut.get(pixel(r, d))
                        } else {
                            tint01(color(r, d), 1.0, 0.0, 0.0)
                        };
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::analog::TICK;

    const LINE: Time = 342 * PERIOD_2CLK;
    /// 記録の最初のラスタの始まり（その前に 100 ライン分の記録がある）。
    const T0: Time = 100 * LINE;

    /// ラスタ r は T0＋r ラインに始まり、LINE OUT の L は、ラスタ `from` の始まりまで 0 V、その後 `v` V。
    fn setup(v: f64, from: usize) -> (OutLog, Vec<Time>) {
        let line_t: Vec<Time> = (0..RASTER_H as Time).map(|r| T0 + r * LINE).collect();
        let mut log = OutLog::new();
        let step = line_t[from];
        for k in 0..(T0 + (RASTER_H as Time + 2) * LINE) / TICK {
            log.put(k, if k * TICK < step { 0.0 } else { v });
        }
        (log, line_t)
    }

    fn vco<'a>(log: &'a OutLog, line_t: &'a [Time], k: f64) -> ScVco<'a> {
        let tv = Tv::default();
        ScVco {
            offset: 0.0,
            k,
            range: tv.sc_range,
            kill: tv.sc_kill,
            log,
            line_t,
            dot: PERIOD_2CLK,
            line: LINE,
            burst: (26 + BURST_DOTS) * PERIOD_2CLK,
        }
    }

    /// 1 フレームのラインの始まりを並べた水平の引込み（垂直は同期）。ライン r の長さは `tm(r)`（時刻の単位）。
    /// 今は最後のラインの中ほど。
    fn hvco(tm: impl Fn(usize) -> f64) -> HVco {
        let tv = Tv::default();
        let th0 = UPS / tv.h_center;
        let t0 = 1000.0 * th0;
        let mut syncs = Vec::new();
        let mut t = t0;
        for r in 0..RASTER_H {
            syncs.push((t, r));
            t += tm(r);
        }
        let frame = t - t0;
        HVco {
            syncs,
            dots: 342.0,
            rasters: RASTER_H as f64,
            frame,
            th0,
            dtmax: th0 - UPS / (tv.h_center + tv.h_range),
            hs: tv.h_shift * UPS,
            now: t - tm(RASTER_H - 1) / 2.0,
            tf: t0,
            tf_prev: t0 - frame,
            tv0: UPS / tv.v_free,
            v_locked: true,
        }
    }

    #[test]
    fn stepping_the_hue_gives_the_same_colours() {
        // 隣のドットへ角の和の式で進めた色相の回しは、ドットごとに cos と sin を計算したものと同じ色になる
        let h = Hue {
            phase: 0.7,
            drift: 0.013,
            killed: false,
        };
        let mut spin = Spin::new(36.0);
        for r in 0..8 {
            for d in 0..RASTER_W {
                let c = ((r * RASTER_W + d) * 2741) as u16 & 0x0FFF;
                let ph = h.phase + h.drift * (d as f64 - 36.0);
                assert_eq!(
                    spin.shade(rgb01(c), &h, r, d),
                    tint01(rgb01(c), ph.cos(), ph.sin(), 1.0)
                );
            }
        }
        // 色ごとの表も、計算したものと同じ
        let mut lut = TintLut::new();
        for t in [None, Some((0.6, 0.8, 1.0)), Some((1.0, 0.0, 0.0)), None] {
            lut.set(t);
            for c in 0..0x1000 {
                let want = t.map_or(plain(c), |(cos, sin, g)| tint(c, cos, sin, g));
                assert_eq!((lut.get(c), lut.get(c)), (want, want));
            }
        }
    }

    #[test]
    fn packing_rounds_as_round_does() {
        // 0〜1 の数を 0〜255 に丸める式は `f64::round` と同じ（.5 の上と、そのすぐ下も）
        let px = |v: f64| (v.clamp(0.0, 1.0) * 255.0).round() as u32;
        for i in 0..=2 * 255 {
            let v = f64::from(i) / 2.0 / 255.0;
            for v in [v.next_down(), v, v.next_up(), v + 0.001] {
                assert_eq!(pack01([v; 3]), px(v) * 0x01_0101, "{v}");
            }
        }
    }

    #[test]
    fn a_steady_line_rate_settles_to_the_static_shift() {
        // ライン 0.6% 短い（約 +95 Hz）：どの行も引き込み、ずれは `Tv::status` の定常（左に約 4 ドット）と 0.5 ドット
        // の内で同じ。行 y はラスタ y を映す
        let tv = Tv::default();
        let th0 = UPS / tv.h_center;
        let tm = th0 * 0.994;
        let h = hvco(|_| tm);
        let rows = h.rows();
        assert_eq!(rows.len(), RASTER_H);
        let dh = UPS / tm - tv.h_center;
        let dot = tm / 342.0;
        let shift = -dh / tv.h_range * tv.h_shift * UPS / dot;
        for (y, &(tau, locked)) in rows.iter().enumerate() {
            assert!(locked, "{y}");
            let e = tau - h.nearest(tau);
            assert!((e / dot + shift).abs() < 0.5, "{y} {} {shift}", e / dot);
            assert_eq!(h.at(tau, &mut 0).0, y);
        }
        assert!(shift < -3.5, "{shift}");
    }

    #[test]
    fn the_tv_follows_a_change_of_the_line_rate_within_a_few_lines() {
        // 50 ラインごとに ±0.6% を入れ替える：入れ替えの 10 ライン後には、新しい定常のずれに 1% まで寄る
        let tv = Tv::default();
        let th0 = UPS / tv.h_center;
        let tm = |r: usize| {
            th0 * if (r / 50).is_multiple_of(2) {
                0.994
            } else {
                1.006
            }
        };
        let h = hvco(tm);
        let rows = h.rows();
        for y in [60, 99, 110, 149, 160, 199] {
            let tau = rows[y].0;
            let e = tau - h.nearest(tau);
            let want = (th0 - tm(y - 1)) / h.dtmax * h.hs;
            assert!((e / want - 1.0).abs() < 0.01, "{y} {e} {want}");
            assert!(rows[y].1);
        }
    }

    #[test]
    fn out_of_range_the_lines_tear() {
        // ライン 5% 短い（約 +826 Hz。範囲は ±500 Hz）：テレビは追い切れず、行の頭のラスタが飛ぶ（裂ける）
        let tv = Tv::default();
        let th0 = UPS / tv.h_center;
        let h = hvco(|_| th0 * 0.95);
        let rows = h.rows();
        let unlocked = rows.iter().filter(|r| !r.1).count();
        assert!(unlocked > 10 && unlocked < RASTER_H - 10, "{unlocked}");
        let first: Vec<usize> = rows.iter().map(|&(tau, _)| h.at(tau, &mut 0).0).collect();
        let tears = first.windows(2).filter(|w| w[1] != w[0] + 1).count();
        assert!(tears >= 2, "{tears}");
    }

    #[test]
    fn a_step_inside_the_range_settles_to_the_static_hue() {
        // 0.5 V×600 Hz/V＝300 Hz：範囲（±500 Hz）の内。定常は asin(0.6)。ラスタ 50 で入れる
        let (log, lt) = setup(0.5, 50);
        let h = vco(&log, &lt, 600.0).hues();
        assert!(h[..50].iter().all(|h| h.phase == 0.0 && h.drift == 0.0));
        // 時定数は 1/(2π×500 Hz×cos φ)≒0.4 ms（6 ライン）。60 ライン後には落ち着き、ラインの中で進まない
        let want = 0.6f64.asin();
        for (r, x) in h.iter().enumerate().skip(110) {
            assert!((x.phase - want).abs() < 1e-3, "{r} {x:?}");
            assert!(x.drift.abs() < 1e-6, "{r} {x:?}");
            assert!(!x.killed);
        }
        // 入れた直後は、まだ向かっている途中
        assert!(h[51].phase > 0.0 && h[51].phase < want * 0.9, "{:?}", h[51]);
    }

    #[test]
    fn outside_the_range_the_hue_rolls_at_the_beat() {
        // 520 Hz：唸りは √(520²−500²)＝143 Hz で、キラーの 300 Hz より下
        use std::f64::consts::{PI, TAU};
        let (log, lt) = setup(1.0, 0);
        let h = vco(&log, &lt, 520.0).hues();
        // 回りは一様でない（φ≒90° の近くで遅い）ので、1 周ごとの時刻で測る
        let mut turn = 0.0;
        let mut laps = Vec::new();
        for (r, w) in h.windows(2).enumerate() {
            turn += (w[1].phase - w[0].phase + PI).rem_euclid(TAU) - PI;
            if turn >= TAU * (laps.len() + 1) as f64 {
                laps.push(r + 1);
            }
        }
        assert!(laps.len() >= 2, "{laps:?}");
        let hz = UPS / ((laps[1] - laps[0]) as f64 * LINE as f64);
        let beat = (520.0f64 * 520.0 - 500.0 * 500.0).sqrt();
        assert!((hz / beat - 1.0).abs() < 0.03, "{hz} {beat} {laps:?}");
        assert!(h.iter().all(|x| !x.killed));
    }

    #[test]
    fn a_wide_swing_kills_the_colour_after_the_killer_time() {
        // 5 kHz：唸り 4975 Hz。ならした唸りが 300 Hz を超えるのは −τ ln(1−300/4975)≒0.62 ms（約 10 ライン）後
        let (log, lt) = setup(1.0, 50);
        let h = vco(&log, &lt, 5000.0).hues();
        assert!(h[..50].iter().all(|x| !x.killed));
        assert!(h[50..56].iter().all(|x| !x.killed));
        assert!(h[64..].iter().all(|x| x.killed));
        // 消える前のラインでは、ラインの中で色相が回る（256 ドットで約 2π×4.5 kHz×186 ns×256≒1.3 rad）
        assert!(h[52].drift.abs() * 256.0 > 1.0, "{:?}", h[52]);
    }
}
