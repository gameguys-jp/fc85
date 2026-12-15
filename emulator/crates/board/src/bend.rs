//! 通常モードと Bend モード、ベンド点の設定（仕様書 §11、DR-034、DR-035、DR-063、DR-065）。
//!
//! ベンド点の設定は `Bends` にまとめて持ち、Bend モードのときだけ回路に入れる
//! （`System::apply_bends`）。通常モードは工場出荷の機械で、設定は残したまま回路から外す。
//!
//! 文字 ROM（32 KiB）のソケットとテストピンで、番地のピン A0〜A14 とデータのピン D0〜D7 を、
//! GND・+5 V への固定、ほかの線との入替え、浮かせにできる。68000 から読んでも Data Fabric の
//! port 9 から読んでも、同じソケットの線を通る。番号は ROM のピンの番号で、68000 の番地では
//! ROM の A0 が 68000 の A1 に当たる（仕様書 §08）。

use crate::analog::{FbTo, Feedback, SigWiring};
use crate::doc::DocLines;
use crate::dram::DramEnv;
use fc85_core::time::{PERIOD_8M, PERIOD_20M, PERIOD_21M, PERIOD_384K, Time, UNITS_PER_SECOND};
use serde::{Deserialize, Serialize};

/// 通常モードと Bend モード（仕様書 §11）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Mode {
    /// 工場出荷の機械。ベンド点は何もつながず、ソフトの規約違反は警告する。
    #[default]
    Normal,
    /// ベンド点の設定を回路に入れる。規約違反は警告しない（実行は両方のモードで同じ）。
    Bend,
}

/// テストピンにつなぐもの。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Pin {
    /// 何もつながない。
    #[default]
    Open,
    /// GND に固定（1 kΩ 程度を挟む）。
    Low,
    /// +5 V に固定（1 kΩ 程度を挟む）。
    High,
}

/// FIFO（67401）の EMPTY・FULL のテストピン（DR-034）。EMPTY は OR の反転、FULL は IR の反転で、
/// FIFO の外の回路（Data Fabric、アダプタ、DSP の BIO、状態のレジスタ）はみなこの線を見る。
/// FIFO の中は線によらず、満杯なら Shift In を捨て、空なら前の値を出し続ける。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FifoPins {
    pub empty: Pin,
    pub full: Pin,
}

/// テストピンのある FIFO の名前（`FabricPorts` の dac・dsp_in・dsp_out・adpcm の順）。
pub const FIFO_NAMES: [&str; 4] = ["dac", "dsp_in", "dsp_out", "adpcm"];

/// クロックのジャンパ（DR-035）。`None` は基板の発振器。値は周期。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Clocks {
    /// DOC の CLK（基板では 8 MHz）。
    pub doc: Option<Time>,
    /// TMS32010 の CLKIN（基板では 20 MHz）。
    pub dsp: Option<Time>,
    /// MSM5205 の XT（基板では 384 kHz）。
    pub adpcm: Option<Time>,
    /// 音声クロックの分周器の入力（基板では 8 MHz）。
    pub audio: Option<Time>,
    /// 映像系の 21.47727 MHz（ゲンロック基板と共通の口）。ほかと違い、値は周波数（mHz）。`Some(0)` は
    /// 外部入力に何もつながず、止まっている。範囲は `VIDEO_CLOCK_HZ`。
    #[serde(default)]
    pub video: Option<u64>,
    /// 色副搬送波の ÷6（U163、74S175）のソケットにつないだ外の発振器（mHz。`None` は映像系の ÷6、`Some(0)` は
    /// 止まっている。DR-224）。BA7230LS の SC IN だけに行き、同期と画素は変わらない。範囲は `VIDEO_CLOCK_HZ`。
    #[serde(default)]
    pub sc: Option<u64>,
}

/// `clock video` で受ける周波数の範囲（0 は止める）。下は 1 周期が 1000 秒、上は 2CLK が 25 MHz [P]。
pub const VIDEO_CLOCK_HZ: (f64, f64) = (0.001, 100e6);

/// 映像系の外部入力の周波数（mHz。`None` は基板の発振器、0 は止まっている）の周期。時刻の単位（約 66 ps）に
/// 丸める（21.47727 MHz の近くで 1 単位は約 30 kHz）。テレビの模型は丸める前の周波数で見る [P]。
pub fn video_period_of(mhz: Option<u64>) -> Time {
    match mhz {
        None => PERIOD_21M,
        Some(0) => 0,
        Some(m) => {
            let n = u128::from(UNITS_PER_SECOND) * 1000;
            ((n + u128::from(m) / 2) / u128::from(m)) as Time
        }
    }
}

impl Clocks {
    /// 映像系の 21.47727 MHz の周期（ジャンパがなければ基板の発振器）。0 は止まっている。
    pub fn video_period(&self) -> Time {
        video_period_of(self.video)
    }

    /// ジャンパの先の周期（ジャンパがなければ基板の発振器）。順は DOC、DSP の CLKIN、XT、音声。
    pub fn periods(&self) -> [Time; 4] {
        [
            self.doc.unwrap_or(PERIOD_8M),
            self.dsp.unwrap_or(PERIOD_20M),
            self.adpcm.unwrap_or(PERIOD_384K),
            self.audio.unwrap_or(PERIOD_8M),
        ]
    }
}

/// 同期化の段の数（ベンド点「同期化の段」。DR-088）。FF のソケットで D と Q をつなぐと、その段を飛ばす。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncStages {
    /// DOC の E（2：74ALS74 と P2A の登録。1：74ALS74 を飛ばし、P2A が E をそのまま取る）。
    pub doc: u8,
    /// ACRTC のブリッジの DREQ・DTACK（2。1：2 段目を飛ばす。0：両方と、DONE の 1 段を飛ばす）。
    pub acrtc: u8,
}

impl Default for SyncStages {
    fn default() -> Self {
        Self { doc: 2, acrtc: 2 }
    }
}

/// VSY（PAL16R8A）のソケットの HSYNC・VSYNC の入力のピン（`csync`、DR-224）。足を曲げてソケットから出し、
/// テストピンにする。VSY は ACRTC の HSYNC・VSYNC から CSYNC・BFP・PCP を作り、BA7230LS に渡す
/// （video.md §06）。ACRTC の HSYNC・VSYNC のほかの行き先（ラスタの番号、割込み、属性、リフレッシュ）は
/// 変わらない。`Open` はソケットに挿したまま。浮かせは TTL の入力なので H と同じ [P]。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct CsyncPins {
    pub hsync: Pin,
    pub vsync: Pin,
}

/// ベンド点の設定とモード（DR-065）。保存と復元に入る。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Bends {
    pub mode: Mode,
    /// 文字 ROM のソケットの線（DR-063）。
    pub char_lines: RomLines,
    pub clocks: Clocks,
    /// FIFO のテストピン（`FIFO_NAMES` の順）。
    pub fifos: [FifoPins; 4],
    /// DOC の SIG± の配線のジャンパ（DR-011。仕様書 §11 のベンド点「DOC 出力の片側」）。
    #[serde(default)]
    pub sig: SigWiring,
    /// DRAM の個体と温度（リフレッシュが遅れたときの崩れ方。`dram`、DR-072）。
    #[serde(default)]
    pub dram: DramEnv,
    /// DOC 子基板のバスのテストピン（仕様書 §11 のベンド点「DOC波形RAMの線」。`docbus`）。
    #[serde(default)]
    pub doc_lines: DocLines,
    /// Main RAM のリフレッシュの見張りのカウンタ（DR-081）を切り、HSYNC だけにする（`dram refresh hsync`）。
    #[serde(default)]
    pub refresh_hsync_only: bool,
    /// 同期化の段の数（`sync`、DR-088）。
    #[serde(default)]
    pub sync: SyncStages,
    /// 表示のラッチ（74LS377×2）の D 入力。VRAM から表示に読んだ語の線（`vdata`、DR-223）。
    #[serde(default)]
    pub vdata: BusLines,
    /// エンコーダの前の RGB の 12 本の線（抵抗の DAC の入力、`rgb`、DR-223）。
    #[serde(default)]
    pub rgb: BusLines,
    /// ACRTC のデータのピン DB0–DB15（68000 と DMA の読み書き、`acrtcbus`、DR-223）。
    #[serde(default)]
    pub acrtc_db: BusLines,
    /// VSY の HSYNC・VSYNC の入力（`csync`、DR-224）。
    #[serde(default)]
    pub csync: CsyncPins,
    /// 本体 DAC のラッチ（74LS298×4）と HA17408×2 の間の 16 本（`dac`、DR-225）。
    #[serde(default)]
    pub dac: BusLines,
    /// MSM5205 のソケットの D0〜D3 と RESET（`adpcm`、DR-225）。
    #[serde(default)]
    pub adpcm: BusLines,
    /// DOC のチャネルの番号のピン CA0〜CA3（S/H のマルチプレクサの番地、`docca`、DR-225）。
    #[serde(default)]
    pub doc_ca: BusLines,
    /// ミキサの出力から段の入力に戻す可変抵抗とコンデンサ（`fb`、DR-226）。
    #[serde(default)]
    pub fb: Option<Feedback>,
    /// LINE OUT の L を BA7230LS の R・G・B の入力に混ぜる可変抵抗の位置（×1000。0 はつながない。`amix`、
    /// DR-226）。
    #[serde(default)]
    pub amix: [u16; 3],
    /// VIDEO OUT を AUDIO IN に挿すケーブルの減衰（×1000。0 は挿さない。`vmix`、DR-226）。
    #[serde(default)]
    pub vmix: u16,
    /// LINE OUT の L で動かす発振器（`vco`、DR-227）。
    #[serde(default)]
    pub vco: Vco,
}

/// LINE OUT の L を、結合コンデンサと抵抗で外の発振器の制御の入力に入れる（電圧で周波数が動く発振器、VCO）。
/// 値は感度（Hz/V。0 はつながない）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Vco {
    /// 色副搬送波の ÷6（U163）のソケットにつなぐ発振器（DR-227）。中心は `clock sc`、なければ 3.579545 MHz。
    #[serde(default)]
    pub sc: u32,
    /// 映像系の 21.47727 MHz の外部入力（J17、JP1 を 2–3）につなぐ発振器（DR-228）。中心は `clock video`、
    /// なければ 21.47727 MHz。
    #[serde(default)]
    pub video: u32,
}

/// `vco` の感度の範囲（Hz/V）[P]。小さい側は水晶を引く VCXO、大きい側は 74LS624・74S124 と C。
pub const VCO_HZ_PER_V: (f64, f64) = (1.0, 1.0e6);

/// `amix`・`vmix` の利得（0〜1）を ×1000 の整数にする。
fn mix_gain(v: &str) -> Result<u16, String> {
    let g: f64 = v.parse().map_err(|_| format!("利得でない: {v}"))?;
    if (0.0..=1.0).contains(&g) {
        Ok((g * 1000.0).round() as u16)
    } else {
        Err(format!("利得は 0〜1（受け身の可変抵抗）: {v}"))
    }
}

/// `fb` の値：抵抗（Ω）と、省けば 0.1 µF のコンデンサ（F）。
fn feedback(rest: &str) -> Result<Option<Feedback>, String> {
    const USE: &str = "fb doc|dac <Ω> [<F>]、fb off";
    let mut f = rest.split_whitespace();
    let to = match f.next().map(str::to_ascii_lowercase).as_deref() {
        Some("off") => return Ok(None),
        Some("doc") => FbTo::Doc,
        Some("dac") => FbTo::Dac,
        _ => return Err(format!("{USE}: {rest}")),
    };
    let ohms: f64 = f
        .next()
        .and_then(|v| v.parse().ok())
        .ok_or_else(|| format!("{USE}: {rest}"))?;
    if !(100.0..=10.0e6).contains(&ohms) {
        return Err(format!("抵抗は 100 Ω〜10 MΩ: {rest}"));
    }
    let farads: f64 = match f.next() {
        None => 1.0e-7,
        Some(v) => v.parse().map_err(|_| format!("{USE}: {rest}"))?,
    };
    if !(1.0e-9..=1.0e-4).contains(&farads) {
        return Err(format!("コンデンサは 1 nF〜100 µF: {rest}"));
    }
    Ok(Some(Feedback {
        to,
        ohms: ohms.round() as u32,
        pf: (farads * 1.0e12).round() as u32,
    }))
}

impl Bends {
    /// 設定がどれも工場出荷のままか（モードは見ない）。
    pub fn is_factory(&self) -> bool {
        self.char_lines.is_normal()
            && self.clocks == Clocks::default()
            && self.fifos == [FifoPins::default(); 4]
            && self.sig == SigWiring::Both
            && self.dram == DramEnv::default()
            && self.doc_lines.is_normal()
            && !self.refresh_hsync_only
            && self.sync == SyncStages::default()
            && self.vdata.is_normal()
            && self.rgb.is_normal()
            && self.acrtc_db.is_normal()
            && self.csync == CsyncPins::default()
            && self.dac.is_normal()
            && self.adpcm.is_normal()
            && self.doc_ca.is_normal()
            && self.fb.is_none()
            && self.amix == [0; 3]
            && self.vmix == 0
            && self.vco == Vco::default()
    }

    /// 1 行の命令で設定を変える。形は次のとおり（大文字・小文字は区別しない）。
    ///
    /// - `mode normal`・`mode bend`・`mode toggle`
    /// - `char A1=A2,A2=A1,D6=0,D2=Z`（`char normal` で戻す。`RomLines::parse`）
    /// - `clock doc|dsp|adpcm|audio <Hz>`（`off` で基板の発振器に戻す。`6e6` の形も読む）
    /// - `clock video <Hz>`：映像系の 21.47727 MHz の外部入力（`off` で基板の発振器、`0` で止める）
    /// - `clock sc <Hz>`：色副搬送波の ÷6 のソケットにつなぐ外の発振器（`off` で ÷6 に戻す、`0` で止める。DR-224）
    /// - `csync hsync=0|1|z|normal vsync=0|1|z|normal`・`csync normal`：VSY の HSYNC・VSYNC の入力（DR-224）
    /// - `fifo dac|dsp_in|dsp_out|adpcm empty=0|1|open full=0|1|open`（`open` だけで両方を外す）
    /// - `sig both|one`：DOC の SIG± の配線（`one` は SIG+ だけの初期の片側の配線。DR-011）
    /// - `dram unit <N>`・`dram temp <°C>`：DRAM の個体と温度（リフレッシュが遅れたときの崩れ方。DR-072）
    /// - `dram refresh hsync|auto`：Main RAM のリフレッシュを HSYNC だけにする（見張りのカウンタを切る。
    ///   DR-081）か、戻す
    /// - `docbus A3=0,A4=A5,A5=A4,D7=1,A9=Z`：DOC 子基板のバスのテストピン（`normal` で戻す。`DocLines::parse`）
    /// - `sync doc 2|1`・`sync acrtc 2|1|0`・`sync normal`：同期化の段の数（DR-088。判定点の個体と温度は
    ///   `dram unit`・`dram temp`）
    /// - `vdata D3=0,D4=D5,D5=D4,D12=Z`：表示のラッチの D 入力（D0〜D15。`normal` で戻す。DR-223）
    /// - `rgb R3=B3,B3=R3,G0=1`：エンコーダの前の RGB の線（R0〜R3・G0〜G3・B0〜B3。DR-223）
    /// - `acrtcbus D0=Z,D15=0`：ACRTC のデータのピン DB0〜DB15（D0〜D15。DR-223）
    /// - `dac L7=0,R0=Z,L0=R0`：本体 DAC のラッチと HA17408 の間の線（L0〜L7・R0〜R7。`normal` で戻す。DR-225）
    /// - `adpcm D3=RESET,RESET=Z`：MSM5205 のソケットの D0〜D3 と RESET（DR-225）
    /// - `docca CA0=CA1,CA3=0`：DOC のチャネルの番号のピン CA0〜CA3（DR-225）
    /// - `fb doc|dac <Ω> [<F>]`・`fb off`：ミキサの出力から DOC の加算の入力か本体 DAC の MFB の入力に戻す
    ///   可変抵抗と、直列のコンデンサ（省けば 0.1 µF。DR-226）
    /// - `amix r=<0〜1> g=… b=…`・`amix off`：LINE OUT の L を BA7230LS の R・G・B の入力に混ぜる（DR-226）
    /// - `vmix on|<0〜1>|off`：VIDEO OUT を AUDIO IN に挿す（数は減衰。DR-226）
    /// - `vco sc <Hz/V>|off`：色副搬送波の発振器を LINE OUT の L で動かす（感度。DR-227）
    /// - `vco video <Hz/V>|off`：映像系のクロックの外部入力の発振器を LINE OUT の L で動かす（DR-228）
    /// - `factory`：設定を全部工場出荷に戻す（モードは変えない）
    pub fn command(&mut self, line: &str) -> Result<(), String> {
        let line = line.trim();
        let (head, rest) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let rest = rest.trim();
        match head.to_ascii_lowercase().as_str() {
            "mode" => {
                self.mode = match rest.to_ascii_lowercase().as_str() {
                    "normal" => Mode::Normal,
                    "bend" => Mode::Bend,
                    "toggle" => match self.mode {
                        Mode::Normal => Mode::Bend,
                        Mode::Bend => Mode::Normal,
                    },
                    _ => return Err(format!("mode は normal・bend・toggle: {line}")),
                }
            }
            "char" => self.char_lines.parse(rest)?,
            "docbus" => self.doc_lines.parse(rest)?,
            "vdata" => self.vdata.parse(rest, &D16_PINS)?,
            "rgb" => self.rgb.parse(rest, &RGB_PINS)?,
            "acrtcbus" => self.acrtc_db.parse(rest, &D16_PINS)?,
            "dac" => self.dac.parse(rest, &DAC_PINS)?,
            "adpcm" => self.adpcm.parse(rest, &ADPCM_PINS)?,
            "docca" => self.doc_ca.parse(rest, &DOCCA_PINS)?,
            "clock" => {
                let mut f = rest.split_whitespace();
                let (Some(which), Some(hz)) = (f.next(), f.next()) else {
                    return Err(format!(
                        "clock <doc|dsp|adpcm|audio|video|sc> <Hz|off>: {line}"
                    ));
                };
                if which.eq_ignore_ascii_case("video") {
                    self.clocks.video = video_clock(hz)?;
                    return Ok(());
                }
                if which.eq_ignore_ascii_case("sc") {
                    self.clocks.sc = video_clock(hz)?;
                    return Ok(());
                }
                let period = if hz.eq_ignore_ascii_case("off") {
                    None
                } else {
                    let hz: f64 = hz
                        .parse()
                        .ok()
                        .filter(|h: &f64| *h > 0.0)
                        .ok_or_else(|| format!("周波数でない: {hz}"))?;
                    Some((UNITS_PER_SECOND as f64 / hz).round().max(1.0) as Time)
                };
                let slot = match which.to_ascii_lowercase().as_str() {
                    "doc" => &mut self.clocks.doc,
                    "dsp" => &mut self.clocks.dsp,
                    "adpcm" => &mut self.clocks.adpcm,
                    "audio" => &mut self.clocks.audio,
                    _ => return Err(format!("クロックの名前でない: {which}")),
                };
                *slot = period;
            }
            "fifo" => {
                let mut f = rest.split_whitespace();
                let name = f.next().unwrap_or("").to_ascii_lowercase();
                let k = FIFO_NAMES.iter().position(|n| *n == name).ok_or_else(|| {
                    format!("FIFO の名前でない（{}）: {name}", FIFO_NAMES.join("・"))
                })?;
                for item in f {
                    let item = item.to_ascii_lowercase();
                    if item == "open" {
                        self.fifos[k] = FifoPins::default();
                        continue;
                    }
                    let (pin, v) = item
                        .split_once('=')
                        .ok_or_else(|| format!("empty=… か full=…: {item}"))?;
                    let v = match v {
                        "0" => Pin::Low,
                        "1" => Pin::High,
                        "open" => Pin::Open,
                        _ => return Err(format!("0・1・open: {item}")),
                    };
                    match pin {
                        "empty" => self.fifos[k].empty = v,
                        "full" => self.fifos[k].full = v,
                        _ => return Err(format!("empty か full: {item}")),
                    }
                }
            }
            "sig" => {
                self.sig = match rest.trim().to_ascii_lowercase().as_str() {
                    "both" => SigWiring::Both,
                    "one" => SigWiring::One,
                    _ => return Err(format!("sig は both・one: {line}")),
                }
            }
            "dram" => {
                let mut f = rest.split_whitespace();
                let what = f.next().unwrap_or("").to_ascii_lowercase();
                let v = f.next().unwrap_or("");
                match what.as_str() {
                    "unit" => {
                        self.dram.unit =
                            v.parse().map_err(|_| format!("個体の番号でない: {line}"))?;
                    }
                    "temp" => {
                        let t: i32 = v.parse().map_err(|_| format!("温度でない: {line}"))?;
                        if !(-20..=100).contains(&t) {
                            return Err(format!("温度は -20〜100 °C: {line}"));
                        }
                        self.dram.temp_c = t;
                    }
                    "refresh" => {
                        self.refresh_hsync_only = match v.to_ascii_lowercase().as_str() {
                            "hsync" => true,
                            "auto" => false,
                            _ => return Err(format!("dram refresh hsync|auto: {line}")),
                        };
                    }
                    _ => {
                        return Err(format!(
                            "dram unit <N>、dram temp <°C>、dram refresh hsync|auto: {line}"
                        ));
                    }
                }
            }
            "sync" => {
                let mut f = rest.split_whitespace();
                let which = f.next().unwrap_or("").to_ascii_lowercase();
                let n: Option<u8> = f.next().and_then(|v| v.parse().ok());
                match (which.as_str(), n) {
                    ("normal", _) => self.sync = SyncStages::default(),
                    ("doc", Some(n @ 1..=2)) => self.sync.doc = n,
                    ("acrtc", Some(n @ 0..=2)) => self.sync.acrtc = n,
                    _ => {
                        return Err(format!(
                            "sync doc 2|1、sync acrtc 2|1|0、sync normal: {line}"
                        ));
                    }
                }
            }
            "csync" => {
                if rest.is_empty() {
                    return Err(format!(
                        "csync hsync=0|1|z|normal vsync=0|1|z|normal、csync normal: {line}"
                    ));
                }
                for item in rest.split_whitespace().map(str::to_ascii_lowercase) {
                    if item == "normal" {
                        self.csync = CsyncPins::default();
                        continue;
                    }
                    let (pin, v) = item
                        .split_once('=')
                        .ok_or_else(|| format!("hsync=… か vsync=…: {item}"))?;
                    let v = match v {
                        "0" => Pin::Low,
                        "1" | "z" => Pin::High,
                        "normal" => Pin::Open,
                        _ => return Err(format!("0・1・z・normal: {item}")),
                    };
                    match pin {
                        "hsync" => self.csync.hsync = v,
                        "vsync" => self.csync.vsync = v,
                        _ => return Err(format!("hsync か vsync: {item}")),
                    }
                }
            }
            "fb" => self.fb = feedback(rest)?,
            "amix" => {
                if rest.eq_ignore_ascii_case("off") {
                    self.amix = [0; 3];
                    return Ok(());
                }
                let items: Vec<_> = rest
                    .split([',', ' ', '\t'])
                    .filter(|s| !s.is_empty())
                    .collect();
                if items.is_empty() {
                    return Err(format!("amix r=<0〜1> g=… b=…、amix off: {line}"));
                }
                let mut amix = self.amix;
                for item in items {
                    let (c, v) = item
                        .split_once('=')
                        .ok_or_else(|| format!("r=…・g=…・b=…: {item}"))?;
                    let k = match c.to_ascii_lowercase().as_str() {
                        "r" => 0,
                        "g" => 1,
                        "b" => 2,
                        _ => return Err(format!("r・g・b: {item}")),
                    };
                    amix[k] = mix_gain(v)?;
                }
                self.amix = amix;
            }
            "vmix" => {
                self.vmix = match rest.to_ascii_lowercase().as_str() {
                    "on" => 1000,
                    "off" => 0,
                    v => mix_gain(v).map_err(|e| format!("vmix on|<0〜1>|off（{e}）"))?,
                }
            }
            "vco" => {
                const USE: &str = "vco sc|video <Hz/V>|off";
                let mut f = rest.split_whitespace();
                let (Some(which), Some(v), None) = (f.next(), f.next(), f.next()) else {
                    return Err(format!("{USE}: {line}"));
                };
                let k = if v.eq_ignore_ascii_case("off") {
                    0
                } else {
                    let k: f64 = v.parse().map_err(|_| format!("感度でない: {v}"))?;
                    let (lo, hi) = VCO_HZ_PER_V;
                    if !(lo..=hi).contains(&k) {
                        return Err(format!("感度は {lo}〜{hi} Hz/V: {v}"));
                    }
                    k.round() as u32
                };
                match which.to_ascii_lowercase().as_str() {
                    "sc" => self.vco.sc = k,
                    "video" => self.vco.video = k,
                    _ => return Err(format!("{USE}: {line}")),
                }
            }
            "factory" => {
                *self = Self {
                    mode: self.mode,
                    ..Self::default()
                }
            }
            _ => {
                return Err(format!(
                    "知らない命令（mode・char・clock・fifo・sig・dram・docbus・sync・vdata・rgb・acrtcbus・csync・dac・adpcm・docca・fb・amix・vmix・vco・factory）: {line}"
                ));
            }
        }
        Ok(())
    }

    /// 今の設定を 1 行で表す（ホストの表示用）。
    pub fn summary(&self) -> String {
        let mut v = vec![match self.mode {
            Mode::Normal => "通常モード".to_string(),
            Mode::Bend => "Bend モード".to_string(),
        }];
        if !self.char_lines.is_normal() {
            v.push("文字 ROM の線".into());
        }
        if !self.doc_lines.is_normal() {
            v.push("DOC のバスの線".into());
        }
        let names = ["DOC", "DSP", "ADPCM", "音声"];
        let c = self.clocks;
        for (n, p) in names.iter().zip([c.doc, c.dsp, c.adpcm, c.audio]) {
            if let Some(p) = p {
                v.push(format!("{n} {:.0} Hz", UNITS_PER_SECOND as f64 / p as f64));
            }
        }
        match c.video {
            Some(0) => v.push("映像のクロックを止めた".into()),
            Some(m) => v.push(format!("映像 {:.3} Hz", m as f64 / 1000.0)),
            None => {}
        }
        match c.sc {
            Some(0) => v.push("色副搬送波を止めた".into()),
            Some(m) => v.push(format!("色副搬送波 {:.3} Hz", m as f64 / 1000.0)),
            None => {}
        }
        for (name, p) in [("HSYNC", self.csync.hsync), ("VSYNC", self.csync.vsync)] {
            match p {
                Pin::Open => {}
                Pin::Low => v.push(format!("VSY の {name} を GND")),
                Pin::High => v.push(format!("VSY の {name} を +5 V")),
            }
        }
        for (n, p) in FIFO_NAMES.iter().zip(self.fifos) {
            if p != FifoPins::default() {
                v.push(format!("FIFO {n}"));
            }
        }
        if self.sig == SigWiring::One {
            v.push("DOC の SIG＋だけ".into());
        }
        if self.dram != DramEnv::default() {
            v.push(format!(
                "DRAM 個体 {} {} °C",
                self.dram.unit, self.dram.temp_c
            ));
        }
        if self.refresh_hsync_only {
            v.push("Main RAM のリフレッシュは HSYNC だけ".into());
        }
        let s = SyncStages::default();
        if self.sync.doc != s.doc {
            v.push(format!("DOC の E の同期化 {} 段", self.sync.doc));
        }
        if self.sync.acrtc != s.acrtc {
            v.push(format!("ACRTC の同期化 {} 段", self.sync.acrtc));
        }
        for (lines, name) in [
            (&self.vdata, "表示のデータ線"),
            (&self.rgb, "RGB の線"),
            (&self.acrtc_db, "ACRTC のデータ線"),
            (&self.dac, "本体 DAC の線"),
            (&self.adpcm, "MSM5205 の線"),
            (&self.doc_ca, "DOC のチャネルの線"),
        ] {
            if !lines.is_normal() {
                v.push(name.into());
            }
        }
        if let Some(f) = self.fb {
            let to = match f.to {
                FbTo::Doc => "DOC の加算",
                FbTo::Dac => "本体 DAC の MFB",
            };
            v.push(format!("帰還 {to} {} Ω", f.ohms));
        }
        if self.amix != [0; 3] {
            let [r, g, b] = self.amix.map(|g| f64::from(g) / 1000.0);
            v.push(format!("音を RGB に（R {r} G {g} B {b}）"));
        }
        if self.vmix > 0 {
            v.push(format!(
                "映像を AUDIO IN に（{}）",
                f64::from(self.vmix) / 1000.0
            ));
        }
        if self.vco.sc > 0 {
            v.push(format!("色副搬送波を音で揺らす（{} Hz/V）", self.vco.sc));
        }
        if self.vco.video > 0 {
            v.push(format!(
                "映像のクロックを音で揺らす（{} Hz/V）",
                self.vco.video
            ));
        }
        v.join("、")
    }
}

/// `clock video`・`clock sc` の値：`off` は基板の回路（`None`）、`0` は止める（`Some(0)`）、ほかは周波数（mHz）。
fn video_clock(hz: &str) -> Result<Option<u64>, String> {
    if hz.eq_ignore_ascii_case("off") {
        return Ok(None);
    }
    let f: f64 = hz.parse().map_err(|_| format!("周波数でない: {hz}"))?;
    let (lo, hi) = VIDEO_CLOCK_HZ;
    if f == 0.0 {
        Ok(Some(0))
    } else if (lo..=hi).contains(&f) {
        Ok(Some((f * 1000.0).round() as u64))
    } else {
        Err(format!("外部のクロックは 0 か {lo}〜{hi} Hz: {hz}"))
    }
}

/// 1 本のピンに何をつなぐか。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Wire {
    /// 線 n。番地のピンなら基板の側の番地線 n、データの線なら ROM の出力 D n。
    /// 自分の番号ならそのまま、別の番号なら入替え。
    Line(u8),
    /// GND に固定。
    Low,
    /// +5 V に固定（1 kΩ 程度を挟む）。
    High,
    /// 浮かせる。値は不定 [V]。エミュレータは読むたびに擬似乱数で決める [P]。
    Float,
}

/// ソケットの線のつなぎ方。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RomLines {
    /// ROM の番地のピン k に来るもの。
    pub addr: Vec<Wire>,
    /// 基板のデータ線 k に来るもの。
    pub data: Vec<Wire>,
    /// 浮かせた線の値（16 bit の LFSR）。保存して戻しても同じ列が続く。
    noise: u16,
}

impl Default for RomLines {
    fn default() -> Self {
        Self::new(15)
    }
}

impl RomLines {
    /// 番地のピンが `addr_bits` 本の ROM の、手を加えていないつなぎ方。
    pub fn new(addr_bits: u8) -> Self {
        Self {
            addr: (0..addr_bits).map(Wire::Line).collect(),
            data: (0..8).map(Wire::Line).collect(),
            noise: 0xACE1,
        }
    }

    /// 手を加えていないか。
    pub fn is_normal(&self) -> bool {
        let same = |v: &[Wire]| v.iter().enumerate().all(|(k, w)| *w == Wire::Line(k as u8));
        same(&self.addr) && same(&self.data)
    }

    fn noise_bit(&mut self) -> usize {
        let b = self.noise & 1;
        self.noise >>= 1;
        if b != 0 {
            self.noise ^= 0xB400;
        }
        b as usize
    }

    fn level(&mut self, w: Wire, bits: usize) -> usize {
        match w {
            Wire::Line(n) => (bits >> n) & 1,
            Wire::Low => 0,
            Wire::High => 1,
            Wire::Float => self.noise_bit(),
        }
    }

    /// 基板の側の番地 `addr` で `rom` を読む。
    pub fn read(&mut self, rom: &[u8], addr: usize) -> u8 {
        let mask = rom.len() - 1;
        if self.is_normal() {
            return rom[addr & mask];
        }
        let mut a = 0;
        for k in 0..self.addr.len() {
            a |= self.level(self.addr[k], addr) << k;
        }
        let d = rom[a & mask] as usize;
        let mut out = 0;
        for k in 0..self.data.len() {
            out |= self.level(self.data[k], d) << k;
        }
        out as u8
    }

    /// `A3=0,A5=1,A2=A4,A4=A2,D7=Z` の形を読む。左がピン、右が `0`（GND）・`1`（+5 V）・
    /// `Z`（浮かせ）か、同じ側の線の名前。`normal` は手を加えていない形に戻す。
    pub fn parse(&mut self, spec: &str) -> Result<(), String> {
        for item in spec.split(',').map(str::trim).filter(|s| !s.is_empty()) {
            if item.eq_ignore_ascii_case("normal") {
                *self = Self {
                    noise: self.noise,
                    ..Self::new(self.addr.len() as u8)
                };
                continue;
            }
            let (pin, src) = item
                .split_once('=')
                .ok_or_else(|| format!("「ピン=つなぎ先」の形でない: {item}"))?;
            let (kind, k) = Self::pin(pin)?;
            let n = if kind == 'A' {
                self.addr.len()
            } else {
                self.data.len()
            };
            if k >= n {
                return Err(format!("ピンがない: {pin}"));
            }
            let w = match src.trim().to_ascii_uppercase().as_str() {
                "0" => Wire::Low,
                "1" => Wire::High,
                "Z" => Wire::Float,
                s => {
                    let (k2, m) = Self::pin(s)?;
                    if k2 != kind || m >= n {
                        return Err(format!("つなげない線: {item}"));
                    }
                    Wire::Line(m as u8)
                }
            };
            if kind == 'A' {
                self.addr[k] = w;
            } else {
                self.data[k] = w;
            }
        }
        Ok(())
    }

    fn pin(s: &str) -> Result<(char, usize), String> {
        let s = s.trim().to_ascii_uppercase();
        let mut c = s.chars();
        let kind = c.next().filter(|k| *k == 'A' || *k == 'D');
        let num = c.as_str().parse::<usize>().ok();
        match (kind, num) {
            (Some(k), Some(n)) => Ok((k, n)),
            _ => Err(format!("ピンの名前でない（A0〜A14・D0〜D7）: {s}")),
        }
    }
}

/// 表示のラッチの D 入力（`vdata`）と ACRTC のデータのピン（`acrtcbus`）の名前（bit の順）。
pub const D16_PINS: [&str; 16] = [
    "D0", "D1", "D2", "D3", "D4", "D5", "D6", "D7", "D8", "D9", "D10", "D11", "D12", "D13", "D14",
    "D15",
];
/// エンコーダの前の RGB の線（`rgb`）の名前（`$0RGB` の bit の順）。
pub const RGB_PINS: [&str; 12] = [
    "B0", "B1", "B2", "B3", "G0", "G1", "G2", "G3", "R0", "R1", "R2", "R3",
];
/// 本体 DAC のラッチと HA17408 の間の線（`dac`）の名前（ラッチの語の bit の順：下位 byte が R、上位が L）。
pub const DAC_PINS: [&str; 16] = [
    "R0", "R1", "R2", "R3", "R4", "R5", "R6", "R7", "L0", "L1", "L2", "L3", "L4", "L5", "L6", "L7",
];
/// MSM5205 のソケットの D0〜D3 と RESET（`adpcm`）。値は bit 0〜3 がニブル、bit 4 が RESET。
pub const ADPCM_PINS: [&str; 5] = ["D0", "D1", "D2", "D3", "RESET"];
/// DOC のチャネルの番号のピン CA0〜CA3（`docca`）。
pub const DOCCA_PINS: [&str; 4] = ["CA0", "CA1", "CA2", "CA3"];

/// 1 本のバスのソケットのピンのつなぎ方（DR-223）。受け手のピン k に `wires[k]` が来る（`DocLines`・
/// `RomLines` と同じ数え方）。`wires` が空なら手を加えていない。浮かせた線は、通るたびに 16 bit の LFSR で
/// 値を決める [P]（実機の値は不定 [V]）。ピンの名前はバスごとの表（`D16_PINS` など）で決める。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BusLines {
    pub wires: Vec<Wire>,
    #[serde(default = "noise_seed")]
    noise: u16,
}

fn noise_seed() -> u16 {
    0xACE1
}

impl BusLines {
    /// 手を加えていないか。
    pub fn is_normal(&self) -> bool {
        self.wires
            .iter()
            .enumerate()
            .all(|(k, w)| *w == Wire::Line(k as u8))
    }

    /// 浮かせた線があるか（あると、同じ値でも通るたびに変わる）。
    pub fn has_float(&self) -> bool {
        self.wires.contains(&Wire::Float)
    }

    fn noise_bit(&mut self) -> u32 {
        if self.noise == 0 {
            self.noise = noise_seed();
        }
        let b = u32::from(self.noise & 1);
        self.noise >>= 1;
        if b != 0 {
            self.noise ^= 0xB400;
        }
        b
    }

    /// 送り手の値 `v` が、受け手に届く値。バスより上の bit はそのまま通す。
    pub fn route(&mut self, v: u32) -> u32 {
        let n = self.wires.len();
        let mut out = if n >= 32 { 0 } else { v & !((1u32 << n) - 1) };
        for k in 0..n {
            let b = match self.wires[k] {
                Wire::Line(m) => (v >> m) & 1,
                Wire::Low => 0,
                Wire::High => 1,
                Wire::Float => self.noise_bit(),
            };
            out |= b << k;
        }
        out
    }

    /// `route` と同じだが、浮かせた線は 0 として、状態を変えない（表を作るとき）。
    pub fn route_fixed(&self, v: u32) -> u32 {
        let n = self.wires.len();
        let mut out = if n >= 32 { 0 } else { v & !((1u32 << n) - 1) };
        for (k, w) in self.wires.iter().enumerate() {
            let b = match *w {
                Wire::Line(m) => (v >> m) & 1,
                Wire::High => 1,
                Wire::Low | Wire::Float => 0,
            };
            out |= b << k;
        }
        out
    }

    /// `D3=0,D5=D4,D4=D5,D12=Z` の形を読む。左がピン、右が `0`（GND）・`1`（+5 V）・`Z`（浮かせ）か、
    /// 同じバスの線の名前。`normal` は手を加えていない形に戻す。`pins` はバスのピンの名前（bit の順）。
    pub fn parse(&mut self, spec: &str, pins: &[&str]) -> Result<(), String> {
        let find = |s: &str| {
            let s = s.trim().to_ascii_uppercase();
            pins.iter()
                .position(|p| *p == s)
                .ok_or_else(|| format!("ピンの名前でない（{}）: {s}", pins.join("・")))
        };
        for item in spec.split(',').map(str::trim).filter(|s| !s.is_empty()) {
            if item.eq_ignore_ascii_case("normal") {
                self.wires.clear();
                continue;
            }
            let (pin, src) = item
                .split_once('=')
                .ok_or_else(|| format!("「ピン=つなぎ先」の形でない: {item}"))?;
            let k = find(pin)?;
            let w = match src.trim().to_ascii_uppercase().as_str() {
                "0" => Wire::Low,
                "1" => Wire::High,
                "Z" => Wire::Float,
                s => Wire::Line(find(s)? as u8),
            };
            if self.wires.len() < pins.len() {
                let n = self.wires.len();
                self.wires
                    .extend((n..pins.len()).map(|m| Wire::Line(m as u8)));
            }
            self.wires[k] = w;
        }
        if self.is_normal() {
            self.wires.clear();
        }
        Ok(())
    }

    /// 回路に入れる写し（手を加えていなければ `None`）。
    pub fn active(&self) -> Option<BusLines> {
        (!self.is_normal()).then(|| self.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rom() -> Vec<u8> {
        (0..0x8000u32).map(|i| (i ^ (i >> 8)) as u8).collect()
    }

    #[test]
    fn untouched_lines_read_the_rom_as_is() {
        let r = rom();
        let mut l = RomLines::default();
        assert!(l.is_normal());
        for a in [0, 1, 0x1234, 0x7FFF] {
            assert_eq!(l.read(&r, a), r[a]);
        }
    }

    #[test]
    fn tied_and_swapped_lines_move_the_address_and_the_bits() {
        let r = rom();
        let mut l = RomLines::default();
        l.parse("A0=1, A3=0, A1=A2, A2=A1, D7=0, D0=D1, D1=D0")
            .unwrap();
        assert!(!l.is_normal());
        let a = 0b1010_1010_1010;
        // A0 を 1、A3 を 0 に、A1 と A2 を入れ替える
        let moved = (a | 1) & !0b1000;
        let moved = (moved & !0b110) | ((a >> 1) & 0b10) | ((a << 1) & 0b100);
        let d = r[moved];
        let want = (d & 0x7C) | ((d >> 1) & 1) | ((d << 1) & 2);
        assert_eq!(l.read(&r, a), want);
        l.parse("normal").unwrap();
        assert!(l.is_normal());
    }

    #[test]
    fn floating_lines_are_noise_that_resumes_after_a_snapshot() {
        let r = vec![0u8; 0x8000];
        let mut l = RomLines::default();
        l.parse("D0=Z").unwrap();
        let mut copy = l.clone();
        let a: Vec<u8> = (0..64).map(|_| l.read(&r, 0)).collect();
        let b: Vec<u8> = (0..64).map(|_| copy.read(&r, 0)).collect();
        assert_eq!(a, b);
        assert!(a.contains(&0) && a.contains(&1));
        assert!(a.iter().all(|v| *v <= 1));
    }

    #[test]
    fn commands_set_the_bends() {
        let mut b = Bends::default();
        assert_eq!(b.mode, Mode::Normal);
        assert!(b.is_factory());
        b.command("clock doc 4e6").unwrap();
        b.command("CLOCK dsp 25000000").unwrap();
        b.command("fifo adpcm empty=0 full=1").unwrap();
        b.command("mode toggle").unwrap();
        assert_eq!(b.mode, Mode::Bend);
        assert_eq!(b.clocks.doc, Some(2 * PERIOD_8M));
        // 25 MHz は時刻の単位で 604.8。四捨五入する
        assert_eq!(b.clocks.dsp, Some(605));
        assert_eq!(
            b.fifos[3],
            FifoPins {
                empty: Pin::Low,
                full: Pin::High
            }
        );
        assert!(!b.is_factory());
        b.command("clock doc off").unwrap();
        b.command("fifo adpcm open").unwrap();
        b.command("clock dsp off").unwrap();
        assert!(b.is_factory());
        b.command("SIG one").unwrap();
        assert_eq!(b.sig, SigWiring::One);
        assert!(!b.is_factory());
        assert!(b.summary().contains("SIG"));
        b.command("sig both").unwrap();
        assert!(b.is_factory());
        b.command("dram temp 70").unwrap();
        b.command("DRAM unit 3").unwrap();
        assert_eq!(
            b.dram,
            DramEnv {
                unit: 3,
                temp_c: 70
            }
        );
        assert!(!b.is_factory());
        assert!(b.summary().contains("70 °C"));
        b.command("factory").unwrap();
        assert!(b.is_factory());
        assert_eq!(b.mode, Mode::Bend);
        // 基板の発振器の周期（DR-003）
        assert_eq!(
            Clocks::default().periods(),
            [PERIOD_8M, PERIOD_20M, PERIOD_384K, PERIOD_8M]
        );
        assert_eq!(Clocks::default().video_period(), PERIOD_21M);
        // 映像のクロック（値は mHz）：半分の 10.738635 MHz の周期は 1408（15.12e9÷10738635＝1408.0002 を
        // 四捨五入）、21.4757 MHz は 704.04 で基板と同じ 704。1 Hz は 1 秒の単位の数、0 は止める、off は基板の発振器
        b.command("clock video 10.738635e6").unwrap();
        assert_eq!(b.clocks.video, Some(10_738_635_000));
        assert_eq!(b.clocks.video_period(), 2 * PERIOD_21M);
        assert!(
            b.summary().contains("映像 10738635.000 Hz"),
            "{}",
            b.summary()
        );
        assert!(!b.is_factory());
        b.command("clock video 21.4757e6").unwrap();
        assert_eq!(b.clocks.video_period(), PERIOD_21M);
        assert!(!b.is_factory());
        b.command("clock VIDEO 1").unwrap();
        assert_eq!(b.clocks.video_period(), UNITS_PER_SECOND);
        b.command("clock video 0").unwrap();
        assert_eq!(b.clocks.video_period(), 0);
        assert!(b.summary().contains("止めた"));
        b.command("clock video off").unwrap();
        assert!(b.is_factory());
        // 同期化の段（DR-088）
        b.command("sync acrtc 0").unwrap();
        b.command("SYNC doc 1").unwrap();
        assert_eq!(b.sync, SyncStages { doc: 1, acrtc: 0 });
        assert!(
            b.summary().contains("ACRTC の同期化 0 段"),
            "{}",
            b.summary()
        );
        assert!(!b.is_factory());
        b.command("sync normal").unwrap();
        assert!(b.is_factory());
        for bad in [
            "mode on",
            "clock doc",
            "clock vdp 1e6",
            "clock doc -5",
            "clock video -1",
            "clock video 1e-6",
            "clock video 2e8",
            "clock video fast",
            "fifo port9 open",
            "fifo dac empty=2",
            "sig half",
            "dram temp 200",
            "dram unit x",
            "dram hot 1",
            "sync doc 0",
            "sync acrtc 3",
            "sync dsp 1",
            "sync doc",
            "wobble",
        ] {
            assert!(b.command(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn bad_specs_are_rejected() {
        let mut l = RomLines::default();
        for s in ["A15=0", "D8=1", "A1=D1", "X1=0", "A1", "A1=Q"] {
            assert!(l.parse(s).is_err(), "{s}");
        }
    }

    #[test]
    fn bus_lines_route_tie_swap_and_float() {
        let mut l = BusLines::default();
        assert!(l.is_normal());
        assert_eq!(l.route(0x1234_5678), 0x1234_5678);
        // R と B の 4 本ずつを入れ替え、G0 を +5 V に
        l.parse(
            "R0=B0,R1=B1,R2=B2,R3=B3,B0=R0,B1=R1,B2=R2,B3=R3,g0=1",
            &RGB_PINS,
        )
        .unwrap();
        assert!(!l.is_normal() && !l.has_float());
        // R＝F・G＝2・B＝0 → R＝0・G＝3・B＝F
        assert_eq!(l.route(0x0F20), 0x003F);
        assert_eq!(l.route_fixed(0x0F20), 0x003F);
        // 上の bit はそのまま通す
        assert_eq!(l.route(0xA000), 0xA010);
        l.parse("normal", &RGB_PINS).unwrap();
        assert!(l.is_normal() && l.wires.is_empty());
        // 自分の線につなぐのは手を加えていないのと同じ
        l.parse("D3=D3", &D16_PINS).unwrap();
        assert!(l.is_normal());
        // 浮かせ：保存して戻しても同じ列が続き、0 と 1 が出る
        l.parse("D0=Z", &D16_PINS).unwrap();
        assert!(l.has_float());
        let mut copy = l.clone();
        let a: Vec<u32> = (0..64).map(|_| l.route(0)).collect();
        let b: Vec<u32> = (0..64).map(|_| copy.route(0)).collect();
        assert_eq!(a, b);
        assert!(a.contains(&0) && a.contains(&1) && a.iter().all(|v| *v <= 1));
        for s in ["D16=0", "R4=1", "D1=R1", "D1", "D1=Q", "X=0"] {
            assert!(l.parse(s, &D16_PINS).is_err(), "{s}");
        }
    }

    #[test]
    fn video_line_commands() {
        let mut b = Bends::default();
        b.command("vdata D0=0,D4=D5").unwrap();
        b.command("RGB r3=b3").unwrap();
        b.command("acrtcbus D15=Z").unwrap();
        assert!(!b.is_factory());
        let s = b.summary();
        for n in ["表示のデータ線", "RGB の線", "ACRTC のデータ線"] {
            assert!(s.contains(n), "{s}");
        }
        assert_eq!(b.vdata.wires[0], Wire::Low);
        assert_eq!(b.vdata.wires[4], Wire::Line(5));
        assert_eq!(b.rgb.wires[11], Wire::Line(3));
        assert_eq!(b.acrtc_db.wires[15], Wire::Float);
        b.command("vdata normal").unwrap();
        b.command("rgb normal").unwrap();
        b.command("acrtcbus normal").unwrap();
        assert!(b.is_factory());
        b.command("rgb B0=0").unwrap();
        b.command("factory").unwrap();
        assert!(b.is_factory());
        for bad in ["vdata D16=0", "rgb X0=1", "acrtcbus D0"] {
            assert!(b.command(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn audio_line_commands() {
        let mut b = Bends::default();
        b.command("dac L7=0,R0=Z").unwrap();
        b.command("ADPCM d3=reset,RESET=1").unwrap();
        b.command("docca CA0=CA1,CA1=CA0").unwrap();
        assert!(!b.is_factory());
        let s = b.summary();
        for n in ["本体 DAC の線", "MSM5205 の線", "DOC のチャネルの線"] {
            assert!(s.contains(n), "{s}");
        }
        assert_eq!(b.dac.wires[15], Wire::Low);
        assert_eq!(b.dac.wires[0], Wire::Float);
        assert_eq!(b.adpcm.wires[3], Wire::Line(4));
        assert_eq!(b.adpcm.wires[4], Wire::High);
        assert_eq!(b.doc_ca.wires[..2], [Wire::Line(1), Wire::Line(0)]);
        // ニブル 8（D3 が 1）、RESET 0 を入れると、D3 は RESET の線の 0 になり、RESET は +5 V の 1
        assert_eq!(b.adpcm.route_fixed(0x08), 0x10);
        b.command("dac normal").unwrap();
        b.command("adpcm normal").unwrap();
        b.command("docca normal").unwrap();
        assert!(b.is_factory());
        for bad in ["dac L8=0", "adpcm D4=1", "docca CA4=0", "adpcm RESET"] {
            assert!(b.command(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn feedback_and_mix_commands() {
        let mut b = Bends::default();
        b.command("fb doc 4700").unwrap();
        assert_eq!(
            b.fb,
            Some(Feedback {
                to: FbTo::Doc,
                ohms: 4700,
                pf: 100_000
            })
        );
        b.command("FB dac 2.2e3 1e-8").unwrap();
        assert_eq!(
            b.fb,
            Some(Feedback {
                to: FbTo::Dac,
                ohms: 2200,
                pf: 10_000
            })
        );
        b.command("amix r=0.3,b=1").unwrap();
        b.command("amix g=0.05").unwrap();
        assert_eq!(b.amix, [300, 50, 1000]);
        b.command("vmix 0.5").unwrap();
        assert_eq!(b.vmix, 500);
        b.command("vmix on").unwrap();
        assert_eq!(b.vmix, 1000);
        assert!(!b.is_factory());
        let s = b.summary();
        for n in [
            "帰還 本体 DAC の MFB 2200 Ω",
            "音を RGB に",
            "映像を AUDIO IN に",
        ] {
            assert!(s.contains(n), "{s}");
        }
        b.command("fb off").unwrap();
        b.command("amix off").unwrap();
        b.command("vmix off").unwrap();
        assert!(b.is_factory());
        b.command("fb doc 1000").unwrap();
        b.command("vmix on").unwrap();
        b.command("factory").unwrap();
        assert!(b.is_factory());
        for bad in [
            "fb",
            "fb doc",
            "fb mixer 1000",
            "fb doc 10",
            "fb doc 1000 1",
            "amix",
            "amix r=2",
            "amix y=0.5",
            "amix r",
            "vmix",
            "vmix -1",
        ] {
            assert!(b.command(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn sync_input_and_subcarrier_commands() {
        let mut b = Bends::default();
        b.command("csync vsync=1").unwrap();
        b.command("CSYNC hsync=z").unwrap();
        assert_eq!(
            b.csync,
            CsyncPins {
                hsync: Pin::High,
                vsync: Pin::High
            }
        );
        b.command("csync hsync=0 vsync=normal").unwrap();
        assert_eq!(
            b.csync,
            CsyncPins {
                hsync: Pin::Low,
                vsync: Pin::Open
            }
        );
        assert!(
            b.summary().contains("VSY の HSYNC を GND"),
            "{}",
            b.summary()
        );
        assert!(!b.is_factory());
        b.command("csync normal").unwrap();
        assert!(b.is_factory());
        // 色副搬送波は mHz で持つ。0 は止める、off は ÷6
        b.command("clock sc 3579745.4545").unwrap();
        assert_eq!(b.clocks.sc, Some(3_579_745_455));
        assert!(
            b.summary().contains("色副搬送波 3579745.455 Hz"),
            "{}",
            b.summary()
        );
        b.command("clock sc 0").unwrap();
        assert!(b.summary().contains("色副搬送波を止めた"));
        b.command("clock sc off").unwrap();
        assert!(b.is_factory());
        for bad in [
            "csync",
            "csync hsync",
            "csync hsync=2",
            "csync csync=1",
            "clock sc -1",
            "clock sc 2e8",
        ] {
            assert!(b.command(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn vco_commands() {
        let mut b = Bends::default();
        b.command("vco sc 300").unwrap();
        assert_eq!(b.vco.sc, 300);
        b.command("VCO SC 2.5e4").unwrap();
        assert_eq!(b.vco.sc, 25_000);
        assert!(!b.is_factory());
        assert!(
            b.summary().contains("色副搬送波を音で揺らす（25000 Hz/V）"),
            "{}",
            b.summary()
        );
        b.command("vco sc off").unwrap();
        assert!(b.is_factory());
        b.command("vco video 1e5").unwrap();
        assert_eq!(b.vco.video, 100_000);
        assert!(
            b.summary()
                .contains("映像のクロックを音で揺らす（100000 Hz/V）"),
            "{}",
            b.summary()
        );
        b.command("vco video off").unwrap();
        assert!(b.is_factory());
        b.command("vco sc 1000").unwrap();
        b.command("vco video 1000").unwrap();
        b.command("factory").unwrap();
        assert!(b.is_factory());
        for bad in [
            "vco",
            "vco sc",
            "vco sc 0",
            "vco sc 2e6",
            "vco sc -5",
            "vco sc 300 1",
            "vco dsp 300",
            "vco video 0",
        ] {
            assert!(b.command(bad).is_err(), "{bad}");
        }
    }
}
