//! 本体（段階 3）：68000 のバス、アドレスの解読、待ち、バスの時間切れ、割込み、本体の I/O レジスタ。
//!
//! 仕様書 §05（アドレスマップ）・§09（入力）、DR-016（ACRTC の CS）、DR-019（子基板がないとき）、
//! DR-024（Staging RAM の時分割）、DR-025（ベクタ表）、DR-026（ROM の待ち、Main RAM のリフレッシュ）、
//! DR-027（パレット）、DR-028（ACIA と割込み）、DR-029（DSP のプログラム窓）、DR-031（文字 ROM）、
//! DR-051（DOC のブリッジ）、DR-052（バスの時間切れと解読）、DR-053（I/O レジスタの番地とビット）、
//! DR-054（音声の出力）。
//!
//! 模型：
//! - 時刻は CPU クロック（8 MHz）の数で受け取り、core 層の単位（`PERIOD_8M` 倍）にする。CPU の立上りは
//!   スロットの頭と同じ格子にある [P]（DOC のブリッジと同じ）。
//! - 1 回のバスサイクルは、S0 の時刻を含むスロットまで基板を進めてから答える（`sync`）。読み書きの効果は
//!   その時刻に起きたとする。ずれは 1 スロット（250 ns）以内 [P]。ACRTC は T1 の 2CLK を含むスロット、
//!   DOC は DTACK まで、スロットの列で進める。Data Fabric は、S0 のスロットと位相から HACK・REQ の回路が
//!   決めるスロットで効かせ、読出しは DTACK のスロットまで進める（DR-098）。
//! - 待ちは仕様と DR の規則から計算する。バスの時間切れ（DR-052）：AS↓ の後の CPU クロックの立上りを
//!   64 数えて BERR を出す。BERR を S0 から 65.5 クロックの立下りで認識し、サイクルは 67 クロックで終わる。
//! - 割込み（DR-028）：要因をレベルにまとめ、74LS148 で IPL にする。応答はすべてオートベクタ（VPA）。

use std::collections::VecDeque;

use fc85_chips::hd6850::Hd6850;
use fc85_chips::hd68000::{Bus, BusReply, Hd68000, IackReply, RunState, Size};
use fc85_core::time::{PERIOD_2CLK, PERIOD_8M, PERIOD_21M, SLOT, Time};
use serde::{Deserialize, Serialize};

use crate::acrtc;
use crate::adpcm::{AdpcmCtrl, TAU3};
use crate::analog::{self, Analog, SigWiring, TICK};
use crate::bend::{Bends, FifoPins, Mode, RomLines, SyncStages};
use crate::doc;
use crate::dram::DramEnv;
use crate::dsp::{BioSel, DspCtrl};
use crate::fabric::{Fabric, HostReply, HostStart, SlotRecord};
use crate::ports::FabricPorts;
use crate::regmap;
use crate::vclock::{self, MainRamRefresh, RefreshRequests, hsync_request, main_ram_start};

/// Boot ROM（64 KiB）と Main RAM（128 KiB）の大きさ。
pub const BOOT_ROM_BYTES: usize = 0x1_0000;
pub const MAIN_RAM_BYTES: usize = 0x2_0000;

/// BERR を認識する立下り（S0 からの半クロックの数。65.5 クロック）。DR-052。
pub const BERR_HALF_CLOCKS: u64 = 131;
/// BERR で終わるサイクルの長さ（S0 からのクロック数）。DR-052。
pub const BERR_CYCLE_CLOCKS: u32 = 67;
/// 外部クロックで動くブリッジ（DOC、ACRTC）の窓の時間切れ：同じ立下りで BERR ではなく DTACK を
/// 認識させ、サイクルは 67 クロックで終わる。書込みは届かず、読出しは引上げの $FFFF。DR-079。
pub const BRIDGE_TIMEOUT_WAITS: u32 = BERR_CYCLE_CLOCKS - 4;
/// 時間切れのブリッジの読出しの値（データの線の引上げ）。DR-079。
pub const BRIDGE_TIMEOUT_DATA: u16 = 0xFFFF;

/// ACRTC の DTACK：遅れ（tDTKZL の中央 35 ns）、ADC（PAL16L8A）の遅れ（0〜25 ns の中央）、68000 の DTACK の
/// セットアップ（20 ns）。host-acrtc-interface.md §5、video.md §04。CS の遅れは `acrtc::T_CS`・`T_CSS`。
const ACRTC_DTACK: Time = 529;
const ADC_DTACK: Time = 189;
const CPU_DTACK_SETUP: Time = 302;
/// VIDEO_LINE の読出し：S0 からこの時間（354 ns）までに変わった LINE が見える。68000 が値を取る S6 の終わり
/// （437.5 ns）から、LINE のカウンタと 74LS244 の遅れ・CPU の用意の時間 83 ns を引いた（DR-260）。
const LINE_READ: Time = 5355;
/// 68000 が命令の境目の後に初めて見る割込みのレベルは、早くて、境目のこのクロック数だけ前のもの（STOP の間の
/// 問い合わせ。`Bus::ipl` に渡す時刻の 4 と、`ipl` の中の 2）。
const IPL_LOOK_BACK: u64 = 6;
/// 音声の出力の既定の標本化周波数（ホストへ渡す）。
pub const AUDIO_RATE: u32 = 48_000;

/// INPUT_IRQ_STATUS のビット（DR-053）。
pub const INPUT_PORT_A: u16 = 0x0001;
pub const INPUT_PORT_B: u16 = 0x0002;
pub const INPUT_MIDI: u16 = 0x0004;
pub const INPUT_EXTRIG: u16 = 0x0008;
/// カートリッジの端子 /CART（カートリッジの中で GND）。読出し専用で、割込みにはならない [P]（DR-095）。
pub const INPUT_CART: u16 = 0x0010;

/// 入力のレジスタ（仕様書 §09、DR-053）。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Input {
    pub port_a: u16,
    pub port_b: u16,
    pub axis: [u16; 8],
    /// INPUT_IRQ_STATUS のうち W1C のビット（bit 0、1、3）。
    pub status: u16,
    pub enable: u16,
}

/// バスの出来事の記録（エミュレータの警告と統計）。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BusLog {
    pub bus_errors: u64,
    /// 最後のバスエラーの番地と、書込みだったか。
    pub last_bus_error: Option<(u32, bool)>,
    pub iacks: u64,
    /// DOC の窓の規約（DR-030）に反した命令の数と、最後の番地。1 命令の中で同じ番地を読んで
    /// 書いた（読み書き一体）か、窓に 2 回以上触った（MOVEM、MOVEP など）ときに数える。
    /// 通常モードの警告で、動作は変えない。
    #[serde(default)]
    pub doc_rule_warnings: u64,
    #[serde(default)]
    pub last_doc_rule: Option<u32>,
    /// ブリッジ（DOC、ACRTC）の窓の時間切れ（DR-079）の数と、最後の番地と、書込みだったか。
    #[serde(default)]
    pub bridge_timeouts: u64,
    #[serde(default)]
    pub last_bridge_timeout: Option<(u32, bool)>,
}

/// 68000 の外側：基板とメモリと I/O。`Bus` を実装する。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct System {
    pub fabric: Fabric,
    pub ports: FabricPorts,
    pub boot_rom: Vec<u8>,
    pub main_ram: Vec<u8>,
    /// カートリッジの ROM（なければ窓はバスエラー。あれば INPUT_IRQ_STATUS の bit 4 が 1。DR-095）。
    pub cart: Option<Vec<u8>>,
    pub acia: Hd6850,
    /// ACIA に渡した CPU クロック（16 の倍数。ACIA は 500 kHz＝CPU の 16 クロック）。
    acia_clock: u64,
    pub input: Input,
    /// DSP bridge の CTRL の IRQ_EN（DR-053）。
    pub dsp_irq_en: bool,
    /// Temporal の CTRL の bit 1：VBlank の始まりで両方のポインタを 0 にする（DR-053）。
    pub temporal_sync: bool,
    /// Temporal の CTRL の bit 2：VBlank の始まりで読出しのポインタだけを 0 にする（繰返し。DR-067）。
    #[serde(default)]
    pub temporal_rsync: bool,
    vblank_prev: bool,
    pub log: BusLog,
    /// ベンド点の設定とモード（DR-065）。変えたら `apply_bends` で回路に入れる。
    #[serde(default)]
    pub bends: Bends,
    /// 今の命令の中の DOC の窓へのアクセス（番地、書込みか）。命令ごとに `Console` が見て消す。
    #[serde(skip)]
    doc_trace: Vec<(u32, bool)>,
    /// 音声の出力（L、R）。ホストが取り出す。保存には入れない。
    #[serde(skip)]
    pub audio_out: Vec<(i16, i16)>,
    /// 次の音声の標本の時刻と、その間隔。
    next_sample: Time,
    pub sample_period: Time,
    /// 音声のアナログの段（analog.rs）。DOC の S/H は `ports.doc_board` が持つ。
    #[serde(default)]
    pub analog: Analog,
    /// LINE OUT（アナログの段の出力、48 kHz、L・R）。`audio_out` と同じ時刻に 1 標本ずつ出す。
    /// ホストが取り出す。保存には入れない。
    #[serde(skip)]
    pub line_out: Vec<(i16, i16)>,
    /// Main RAM のリフレッシュのカウンタと保持の模型（`vclock`。追跡は Bend モードのときだけ）。
    #[serde(default)]
    pub main_dram: MainRamRefresh,
    /// ホストの MIDI IN：線に来る時刻（CPU クロック）と byte。時刻の順。その時刻に ACIA の受信の線へ
    /// 渡す（DR-126）。外の機器の側の待ちなので、保存には入れない。
    #[serde(skip)]
    midi_line: VecDeque<(u64, u8)>,
    /// MIDI OUT：ACIA が送り終えた byte と、その時刻（CPU クロック）。ホストが取り出す。`MIDI_OUT_KEEP`
    /// を超えたら古いものを捨てて数える。保存には入れない（DR-126）。
    #[serde(skip)]
    pub midi_out: VecDeque<(u64, u8)>,
    #[serde(skip)]
    pub midi_out_dropped: u64,
    /// ホストの Audio IN（48 kHz、L・R、±32768 が RCA の ±`LIN_V_FS` V）。LINE OUT の標本と同じ刻みで
    /// 1 標本ずつ取り、4 刻みの間保つ。空なら無音。`LINE_IN_KEEP` を超えたら古いものを捨てて数える。
    /// 外の機器の側の待ちなので、保存には入れない（DR-129）。
    #[serde(skip)]
    line_in: VecDeque<(i16, i16)>,
    #[serde(skip)]
    line_in_now: Option<(i16, i16)>,
    #[serde(skip)]
    pub line_in_dropped: u64,
    /// 68000 の ROM の読出しと割込みの問い合わせで、基板を追いつかせるのを後回しにした分（DR-138）。
    #[serde(skip)]
    lazy: Lazy,
    /// Fabric が port 9（文字 ROM）にアクセスしたスロット（文字 ROM の調停の模型。DR-156）：最後のものの番号
    /// （スロットの頭の時刻÷`SLOT`）と、そこから前の 64 スロットの印（bit i がスロット `rq9_last − i`）。
    #[serde(default)]
    rq9_last: u64,
    #[serde(default)]
    rq9_bits: u64,
    /// `Some` なら、アクセスのあるスロットの記録を足していく（試験用：Staging・文字 ROM の部の HDL の模型との
    /// 突き合わせ。DR-157）。状態に入れない。まとめて進めるスロット（DR-136）はアクセスがないので欠けない。
    #[serde(skip)]
    pub slot_trace: Option<Vec<SlotRecord>>,
}

/// `run_frame`・`run_until` の間（`FabricPorts::deferring`）、基板の状態に左右されない 68000 のアクセスでは
/// 基板を追いつかせない（DR-138）。基板は、次にほかのアクセスで追いつかせるときか、`run_to` の終わりに、
/// 同じ時刻まで進む（スロットをどう区切って進めても同じ状態になる）。
#[derive(Clone, Copy, Debug, Default)]
struct Lazy {
    /// 後回しにしたアクセスの、いちばん後の CPU クロック。
    behind: u64,
    /// 割込みの問い合わせに `ipl` を返してよい時刻（`System::ipl_stable_until`。0 は分からない）。
    until: Time,
    ipl: u8,
    /// Main RAM のアクセスで基板を追いつかせなくてよい時刻（次の HSYNC の始まり。この前は直前と次の HSYNC の
    /// 時刻が変わらず、待ちが同じ。0 は分からない）。
    ram_until: Time,
    /// ACIA の割込みが立った CPU クロック（DR-275。立っている間だけ意味がある）。
    acia_irq_at: u64,
}

impl PartialEq for Lazy {
    fn eq(&self, _: &Self) -> bool {
        true
    }
}

impl Eq for Lazy {}

/// まとめられないと分かった後、次に確かめるまでに 1 スロットずつ進めるスロットの数（DR-139）。
const RETRY: u32 = 8;

/// 取り出されない MIDI OUT の byte を溜める上限（31.25 kbit/s で約 1.3 秒）。
pub const MIDI_OUT_KEEP: usize = 4096;
/// まだ使っていない Audio IN の標本を溜める上限（48 kHz で 1 秒）。
pub const LINE_IN_KEEP: usize = 48_000;

impl Default for System {
    fn default() -> Self {
        Self::new()
    }
}

/// 番地とアクセスの幅から UDS・LDS。
/// 割込みの要求のレベルごとのビット（bit n がレベル n）を、74LS148 の出力（いちばん高いレベル）にする。
fn encode_ipl(l: u8) -> u8 {
    if l == 0 {
        0
    } else {
        7 - l.leading_zeros() as u8
    }
}

fn lanes(addr: u32, size: Size) -> (bool, bool) {
    match size {
        Size::Word => (true, true),
        Size::Byte => (addr & 1 == 0, addr & 1 != 0),
    }
}

/// メモリ（byte の配列、big-endian）の読出し。
fn mem_read(m: &[u8], off: usize, size: Size) -> u16 {
    match size {
        Size::Byte => u16::from(m[off]),
        Size::Word => u16::from_be_bytes([m[off & !1], m[(off & !1) + 1]]),
    }
}

fn mem_write(m: &mut [u8], off: usize, size: Size, v: u16) {
    match size {
        Size::Byte => m[off] = v as u8,
        Size::Word => {
            let [hi, lo] = v.to_be_bytes();
            m[off & !1] = hi;
            m[(off & !1) + 1] = lo;
        }
    }
}

/// 上位バイトレーンの 8 bit の装置の値を、アクセスの幅に合わせる。下位レーンはプルアップで 0xFF [P]。
fn upper_lane(v: u8, size: Size) -> u16 {
    match size {
        Size::Byte => u16::from(v),
        Size::Word => (u16::from(v) << 8) | 0xFF,
    }
}

/// DMA に待たされない ACRTC のアクセスの T1（ACRTC が CS を認識する 2CLK の立上り）と、68000 の待ち（基板の
/// 2CLK）。`edge` は 2CLK の立上りの 1 つ（位相の基準）。CQ は S4 の縁で立ち（DR-158）、T1 の次の立上りの
/// 後に DTACK が出る（host-acrtc-interface.md §5.1。遅れは中央の値）。
pub fn acrtc_timing(s0: Time, edge: Time) -> (Time, u32) {
    let (t1, dtack) = acrtc_cycle(s0, edge, PERIOD_2CLK);
    let (_, waits) = doc::host_recognize(s0, dtack);
    (t1, waits)
}

/// 2CLK の周期 `p` のときの、DMA に待たされないアクセスの T1 と、68000 が DTACK を取り込める最初の時刻
/// （セットアップの後）。
pub fn acrtc_cycle(s0: Time, edge: Time, p: Time) -> (Time, Time) {
    let at_or_after = |t: Time| {
        if t <= edge {
            edge - (edge - t) / p * p
        } else {
            edge + (t - edge).div_ceil(p) * p
        }
    };
    let t1 = at_or_after(s0 + 2 * PERIOD_8M + acrtc::T_CS + acrtc::T_CSS);
    (t1, acrtc_dtack(t1, p))
}

/// T1 から、68000 が DTACK を取り込める最初の時刻：ACRTC は T1 の次の立上りの後に DTACK を出し、ADC を
/// 通って 68000 に届く。
fn acrtc_dtack(t1: Time, p: Time) -> Time {
    t1 + p + ACRTC_DTACK + ADC_DTACK + CPU_DTACK_SETUP - 1
}

/// 1 回のアクセスの結果（値と待ち）。`None` は DTACK を返さない（バスの時間切れでバスエラー）。
type Access = Option<(u16, u32)>;

const fn ok(v: u16, waits: u32) -> Access {
    Some((v, waits))
}

impl System {
    pub fn new() -> Self {
        Self {
            fabric: Fabric::new(),
            ports: FabricPorts::new(),
            boot_rom: vec![0xFF; BOOT_ROM_BYTES],
            main_ram: vec![0; MAIN_RAM_BYTES],
            cart: None,
            acia: Hd6850::new(),
            acia_clock: 0,
            input: Input::default(),
            dsp_irq_en: false,
            temporal_sync: false,
            temporal_rsync: false,
            vblank_prev: false,
            log: BusLog::default(),
            bends: Bends::default(),
            doc_trace: Vec::new(),
            audio_out: Vec::new(),
            next_sample: 0,
            sample_period: fc85_core::time::UNITS_PER_SECOND / Time::from(AUDIO_RATE),
            analog: Analog::new(),
            line_out: Vec::new(),
            main_dram: MainRamRefresh::new(),
            midi_line: VecDeque::new(),
            midi_out: VecDeque::new(),
            midi_out_dropped: 0,
            line_in: VecDeque::new(),
            line_in_now: None,
            line_in_dropped: 0,
            lazy: Lazy::default(),
            rq9_last: 0,
            rq9_bits: 0,
            slot_trace: None,
        }
    }

    /// 次に進めるスロットの頭の時刻。
    pub fn now(&self) -> Time {
        self.ports.now()
    }

    /// 1 スロット進める。
    pub fn step_slot(&mut self) {
        self.slot();
        self.track_main_ram();
    }

    /// 1 スロット（Main RAM のリフレッシュの模型を除く）。
    #[inline(always)]
    fn slot(&mut self) {
        let head = self.ports.now();
        let rec = self.fabric.step_slot(&mut self.ports);
        if let Some(a) = rec.access {
            if a.port == 9 {
                self.mark_rq9(head / SLOT);
            }
            if let Some(t) = &mut self.slot_trace {
                t.push(SlotRecord {
                    slot: head / SLOT,
                    ..rec
                });
            }
        }
        self.temporal_edge(head / SLOT);
        if self.analog.due(self.ports.now()) {
            self.line();
        }
        while self.next_sample < self.ports.now() {
            let s = self.mix();
            self.audio_out.push(s);
            self.next_sample += self.sample_period;
        }
    }

    /// スロット `j` の終わり：Temporal RAM の VBlank の立上りを覚え、次のスロットの q1 の縁の消去をする（回路では
    /// 74S74 が SCLK で取った VBLANK の立上りを q0 の縁で見て、2 つ後のスロットの q1 で消す。bports.md §04、DR-169）。
    #[inline(always)]
    fn temporal_edge(&mut self, j: u64) {
        let (vblank, _) = self.ports.acrtc.video.blank_levels();
        if vblank && !self.vblank_prev {
            self.ports.temporal.vblank_rose(j);
        }
        self.vblank_prev = vblank;
        if self.ports.temporal.pending() {
            self.ports
                .temporal
                .boundary(j + 1, self.temporal_sync, self.temporal_rsync);
        }
    }

    /// スロットの終わりの、Main RAM の保持の追跡（Bend モード）：リフレッシュが来たスロットだけ行を活性化する。
    #[inline(always)]
    fn track_main_ram(&mut self) {
        if self.main_dram.dram.tracking()
            && self
                .main_dram
                .due(self.ports.acrtc.video.lines, self.ports.now())
        {
            self.refresh_main_ram();
        }
    }

    /// Main RAM のリフレッシュ：HSYNC ごとに 5 行（DR-026）、HSYNC が 72 µs 来なければ見張りのカウンタで
    /// 5 行（DR-081）。保持を追跡している（Bend モード）ときだけ。
    #[inline(never)]
    fn refresh_main_ram(&mut self) {
        let now = self.ports.now();
        let v = &self.ports.acrtc.video;
        self.main_dram
            .advance(&mut self.main_ram, v.lines, v.hsync_at, now);
    }

    /// 時刻 `t` を含むスロットまで進める（`now ≤ t < now＋SLOT`）。Main RAM の保持を追跡している（Bend モード）
    /// ときは、リフレッシュが来るスロットの手前までをまとめる（`tracked_span`）。
    pub fn sync_time(&mut self, t: Time) {
        let tracking = self.main_dram.dram.tracking();
        // まとめられなければ、`RETRY` スロットは 1 スロットずつ進め、判断の手間を省く（途中でまとめられる
        // ようになっても、1 スロットずつ進めたものと同じ）
        let mut skip = 0;
        while self.ports.now() + SLOT <= t {
            if skip > 0 {
                skip -= 1;
            } else {
                match self.idle_span(t) {
                    None => skip = RETRY,
                    Some(0) => {}
                    Some(n) => {
                        let n = if tracking {
                            n.min(self.tracked_span())
                        } else {
                            n
                        };
                        if n > 0 && self.idle_slots(n) {
                            continue;
                        }
                    }
                }
            }
            self.slot();
            if tracking {
                self.track_main_ram();
            }
        }
    }

    /// Main RAM の保持を追跡している（Bend モード）ときに、まとめて進めてよいスロットの数：リフレッシュ（HSYNC と
    /// 見張りのカウンタ）が来るスロットの手前まで。映像のクロックを LINE OUT で動かす（`vco video`、DR-228）なら、
    /// 周期の変わる LINE OUT の刻みのスロットまで（ACRTC のつなぎは刻みより先に進めるので、刻みで区切る）。
    fn tracked_span(&self) -> u64 {
        let now = self.ports.now();
        let hs = self.ports.acrtc.next_hsync_at().saturating_sub(now) / SLOT;
        let wd = self.main_dram.watchdog_at().saturating_sub(now + 1) / SLOT;
        let n = hs.min(wd);
        if self.bends.vco.video == 0 {
            return n;
        }
        let line = self.analog.due_after().unwrap_or(0);
        n.min(line.saturating_sub(now) / SLOT + 1)
    }

    /// 今から `t` までに、まとめて進められるスロットの数（DR-136）。Fabric がアクセスを始めず（`Fabric::waiting`）、
    /// ほかの部品もスロットごとの手順がいらない（`FabricPorts::can_run_idle`）間で、音声クロックの拍のスロットを
    /// 含まない。LINE OUT の刻みと音の標本は、途中のスロットの終わりでも `slot` と同じに処理する（DR-137）。
    /// Temporal RAM の VBlank の同期と、待っている消去は数えない。`None` はまとめられない状態、`Some(0)` は次の
    /// スロットに拍がある。
    #[inline(never)]
    fn idle_span(&self, t: Time) -> Option<u64> {
        if self.temporal_sync
            || self.temporal_rsync
            || self.ports.temporal.pending()
            || !self.ports.can_run_idle()
            || !self.fabric.waiting(&self.ports, self.ports.audio.level())
        {
            return None;
        }
        self.analog.due_after()?;
        if self.ports.dac_pending() {
            return Some(0);
        }
        let now = self.ports.now();
        let to_end = (t - now) / SLOT;
        let to_beat = self.ports.audio.next_beat().saturating_sub(now) / SLOT;
        Some(to_end.min(to_beat))
    }

    /// `idle_span` の `n` スロットを、`slot` を続けて呼んだのと同じに進める。ACRTC のつなぎは最後の 3 スロットの
    /// 前までを 1 回で進め、ほかの部品は LINE OUT の刻みか音の標本のあるスロットごとに区切る（`line` と `mix`
    /// はそれらと DOC 子基板しか読まない。DR-137）。Fabric の RDY とトリガは最後の 3 スロットだけ取り込む
    /// （`Fabric::skip_wait_slots`）。Fabric が DSP の FIFO の RDY を待つなら、先に DSP を進め、FIFO を変える
    /// CLKOUT のスロットの前までにする（DR-139）。1 スロットも進めなければ false。
    #[inline(never)]
    fn idle_slots(&mut self, n: u64) -> bool {
        let n = if self.fabric.armed_waiting() {
            let now = self.ports.now();
            let stop = self.ports.run_dsp_ahead(now + n * SLOT);
            n.min(stop.saturating_sub(now) / SLOT)
        } else {
            n
        };
        if n == 0 {
            return false;
        }
        let bulk = n.saturating_sub(3);
        if bulk > 0 {
            let end = self.ports.now() + bulk * SLOT;
            self.ports.acrtc.run_quiet_long(end);
            while self.ports.now() < end {
                let k = self.slots_to_output().min((end - self.ports.now()) / SLOT);
                self.ports.run_idle_rest(k);
                self.output();
            }
            self.fabric.skip_wait_slots(bulk);
            // まとめた間の VBlank の立上りは、SYNC・RSYNC が下りていて、CPU も CTRL を書かないので効かない
            self.vblank_prev = self.ports.acrtc.video.blank_levels().0;
        }
        // 最後のスロットより前に刻みも標本もなければ（短い区間はたいていそう）、終わりに 1 度だけ処理する
        let last = self.ports.now() + (n - bulk).saturating_sub(1) * SLOT;
        let at_end = self.analog.due_after().is_some_and(|l| l >= last) && self.next_sample >= last;
        for _ in bulk..n {
            let j = self.ports.now() / SLOT;
            self.ports.run_idle_slots(1);
            self.fabric.wait_slot(&self.ports, true);
            self.temporal_edge(j);
            if !at_end {
                self.output();
            }
        }
        if at_end {
            self.output();
        }
        true
    }

    /// 次に LINE OUT の刻みか音の標本を処理するスロットまでの数（1 以上。そのスロットを含む）。
    #[inline]
    fn slots_to_output(&self) -> u64 {
        let now = self.ports.now();
        let line = self
            .analog
            .due_after()
            .map_or(1, |l| l.saturating_sub(now) / SLOT + 1);
        let mix = self.next_sample.saturating_sub(now) / SLOT + 1;
        line.min(mix)
    }

    /// スロットの終わりの、LINE OUT の刻みと音の標本（`slot` の終わりと同じ）。
    #[inline]
    fn output(&mut self) {
        if self.analog.due(self.ports.now()) {
            self.line();
        }
        while self.next_sample < self.ports.now() {
            let s = self.mix();
            self.audio_out.push(s);
            self.next_sample += self.sample_period;
        }
    }

    /// 割込みのレベル（`ipl_level`）が、今から、終わりがこの時刻以下のスロットを進めても変わらない時刻
    /// （68000 が触れないかぎり。DR-136）。どの要求も変わりえないと分かれば、映像の割込み（次に HBlank か
    /// VBlank が立ちうる時刻）で決まる。分からなければ今の時刻。
    pub fn ipl_stable_until(&self) -> Time {
        let p = &self.ports;
        let f = &self.fabric;
        // ADPCM の半分の割込みは、再生で語数のカウンタが減るか、Fabric が足すと変わる（0 から下へ回ると 127）。
        // ACRTC のフラグは、Fabric の DMA で FIFO とコマンドが動くと変わる
        let stable = self.midi_line.is_empty()
            && self.acia.quiet()
            && f.irq_stable()
            && (!p.adpcm_port.ctrl().half_irq
                || (p.adpcm.count() <= 32
                    && !p.adpcm.count_may_wrap()
                    && f.leaves_port(regmap::PORT_ADPCM as u8)))
            && (!self.dsp_irq_en || p.dsp.idling())
            && p.acrtc
                .acrtc
                .irq_stable(!f.leaves_port(regmap::PORT_ACRTC as u8))
            && p.doc_irq_stable();
        if stable {
            p.acrtc.video_irq_stable_until()
        } else {
            p.now()
        }
    }

    /// CPU クロック `clock` まで進める。ACIA もここで進める。68000 が基板に触れるかもしれないので、
    /// 追いつかせずに済むとした時刻は捨てる（DR-138）。
    pub fn sync(&mut self, clock: u64) {
        self.lazy.until = 0;
        self.lazy.ram_until = 0;
        self.catch_up(clock);
    }

    /// `sync` と同じに進めるが、追いつかせずに済むとした時刻は残す（68000 が基板に触れないアクセス。DR-138）。
    fn catch_up(&mut self, clock: u64) {
        self.catch_up_time(clock * PERIOD_8M);
    }

    /// `catch_up` を時刻 `t` まで（ACIA はその前の CPU クロックまで）。
    fn catch_up_time(&mut self, t: Time) {
        self.sync_time(t);
        let clock = t / PERIOD_8M;
        let n = clock.saturating_sub(self.acia_clock) / 16;
        if n > 0 {
            if self.midi_line.is_empty() {
                self.clock_acia(n);
            } else {
                self.clock_acia_with_line(n);
            }
        }
    }

    /// ROM とカートリッジのアクセスの前：値も待ちも基板の状態に左右されず、書込みは捨てるので、
    /// `run_frame`・`run_until` の間は基板を追いつかせない（DR-138）。
    #[inline]
    fn sync_rom(&mut self, at: u64) {
        if self.ports.deferring() {
            self.lazy.behind = self.lazy.behind.max(at);
        } else {
            self.sync(at);
        }
    }

    /// Main RAM のアクセスの前：Main RAM は 68000 だけが使い、待ちはリフレッシュ（直前と次の HSYNC の始まりの
    /// 時刻と、見張りのカウンタ）と前のアクセスだけで決まる（DR-152）。`run_frame`・`run_until` の間は、次の HSYNC の始まりの
    /// 前なら基板を追いつかせない（DR-138）。保持を追跡する Bend モードでは、行の活性化の順を保つため、見張りの
    /// カウンタのリフレッシュの前までにし、`vco video`（DR-228）なら、HSYNC の時刻が変わる LINE OUT の刻みの前まで。
    #[inline]
    fn sync_ram(&mut self, at: u64) {
        if at * PERIOD_8M < self.lazy.ram_until {
            self.lazy.behind = self.lazy.behind.max(at);
            return;
        }
        self.catch_up(at);
        if self.ports.deferring() {
            let mut until = self.ports.acrtc.next_hsync_at();
            if self.main_dram.dram.tracking() {
                until = until.min(self.main_dram.watchdog_at());
                if self.bends.vco.video != 0 {
                    until = until.min(self.analog.due_after().unwrap_or(0));
                }
            }
            self.lazy.ram_until = until;
        }
    }

    /// 後回しにしたアクセスの時刻と `clock` の遅い方まで進める（`Console::run_to` の終わり。DR-138）。
    pub fn sync_behind(&mut self, clock: u64) {
        self.sync(clock.max(self.lazy.behind));
    }

    /// ACIA を `n` 周期（CPU の 16 クロックずつ）進め、送り終えた byte に時刻を付けて `midi_out` へ。
    /// 送信の途中なら送り終えるところで区切るので、時刻は送り終えた周期のもの。
    #[inline(always)]
    fn clock_acia(&mut self, mut n: u64) {
        loop {
            let left = u64::from(self.acia.tx_left());
            let k = if left > 0 && left < n { left } else { n };
            // 最後の 1 周期を分ける：割込みがそこで立ったなら、その時刻が正確に分かる（DR-275）
            for part in [k - 1, 1] {
                if part > 0 {
                    let was = self.acia.irq();
                    self.acia.clock(part as u32);
                    self.acia_clock += part * 16;
                    if !was && self.acia.irq() {
                        self.lazy.acia_irq_at = self.acia_clock;
                    }
                }
            }
            n -= k;
            if left > 0 && left <= k {
                self.collect_sent();
            }
            if n == 0 {
                return;
            }
        }
    }

    #[cold]
    fn collect_sent(&mut self) {
        while let Some(b) = self.acia.take_sent() {
            if self.midi_out.len() >= MIDI_OUT_KEEP {
                self.midi_out.pop_front();
                self.midi_out_dropped += 1;
            }
            self.midi_out.push_back((self.acia_clock, b));
        }
    }

    /// `clock_acia` と同じに進め、途中で時刻の来たホストの MIDI IN の byte を受信の線に渡す。
    #[cold]
    fn clock_acia_with_line(&mut self, mut n: u64) {
        while let Some(&(t, b)) = self.midi_line.front() {
            let k = t.saturating_sub(self.acia_clock).div_ceil(16);
            if k > n {
                break;
            }
            if k > 0 {
                self.clock_acia(k);
                n -= k;
            }
            self.acia.receive(b);
            self.midi_line.pop_front();
        }
        if n > 0 {
            self.clock_acia(n);
        }
    }

    /// ホストの MIDI IN：`bytes` が CPU クロック `at` に線に来たとする（DR-126）。前に置いた byte より早い
    /// 時刻は、その byte の時刻にそろえる（線の順は変えない）。ACIA は 1 byte ずつ通信の速さで受け取る。
    pub fn midi_receive(&mut self, at: u64, bytes: &[u8]) {
        let at = self
            .midi_line
            .back()
            .map_or(at, |&(t, _)| at.max(t))
            .max(self.acia_clock);
        self.midi_line.extend(bytes.iter().map(|&b| (at, b)));
    }

    /// まだ受信の線に渡していないホストの MIDI IN の byte の数。
    pub fn midi_line_pending(&self) -> usize {
        self.midi_line.len()
    }

    /// ホストの Audio IN の標本（48 kHz、L・R）を後ろに足す（DR-129）。次の LINE OUT の標本の刻みから
    /// 1 つずつ使う。溜まりすぎたら古いものを捨てる。
    pub fn audio_in(&mut self, samples: &[(i16, i16)]) {
        self.line_in.extend(samples.iter().copied());
        let over = self.line_in.len().saturating_sub(LINE_IN_KEEP);
        if over > 0 {
            self.line_in.drain(..over);
            self.line_in_dropped += over as u64;
        }
    }

    /// まだ使っていない Audio IN の標本の数。
    pub fn audio_in_pending(&self) -> usize {
        self.line_in.len()
    }

    /// まだ使っていない Audio IN の標本を捨てる（今の標本の残りの刻みは続く）。
    pub fn audio_in_clear(&mut self) {
        self.line_in.clear();
    }

    // ------------------------------------------------------------------ 割込み

    /// 割込みのレベルごとの要求（bit n がレベル n）。DR-028 (4)。
    pub fn irq_levels(&self) -> u8 {
        let p = &self.ports;
        let mut l = 0u8;
        if p.acrtc.video.irq() || p.acrtc.acrtc.irq() {
            l |= 1 << 6;
        }
        if self.acia.irq() {
            l |= 1 << 5;
        }
        if p.doc && p.doc_board.doc.irq() {
            l |= 1 << 4;
        }
        if self.fabric.irq() || p.adpcm_port.irq(&p.adpcm) {
            l |= 1 << 3;
        }
        if self.dsp_irq_en && p.dsp.irq() {
            l |= 1 << 2;
        }
        if self.input.status & self.input.enable & (INPUT_PORT_A | INPUT_PORT_B | INPUT_EXTRIG) != 0
        {
            l |= 1 << 1;
        }
        l
    }

    /// 74LS148 の出力（いちばん高いレベル）。
    pub fn ipl_level(&self) -> u8 {
        encode_ipl(self.irq_levels())
    }

    // ------------------------------------------------------------------ 待ち

    /// VPA のサイクル（6800 系の周辺とオートベクタ）の待ち。E は 10 クロックの周期で回り続け、E↑ は
    /// 10k＋5.5 クロックの立下り [P]。S0 から認識（2.5 クロック）まで、認識から E↑ まで d（3〜12）、
    /// E の High 4、S7 の半分を足して 7＋d クロック（台帳 HD68000.md §2.5）。
    pub fn vpa_waits(at: u64) -> u32 {
        let rec = 2 * at + 5;
        let k = (rec + 6).saturating_sub(11).div_ceil(20);
        let e = 20 * k + 11;
        let d = ((e - rec) / 2) as u32;
        3 + d
    }

    /// Staging RAM の待ち（DR-024）：500 ns の枠の後半（X）が CPU。S0 の枠の中の位置で、読出しは 0、0、2、1。
    /// 書込みは X の頭で AS を見たときだけ受けるので 0、3、2、1（hostbus.md §08、DR-152）。
    pub fn staging_waits(at: u64, write: bool) -> u32 {
        if write {
            [0, 3, 2, 1][(at % 4) as usize]
        } else {
            [0, 0, 2, 1][(at % 4) as usize]
        }
    }

    /// Staging RAM のアクセスが RAM に触れる X のスロット（頭の時刻÷`SLOT`。DR-157）。読出しは、68000 がデータを
    /// 取るときにラッチが出している X（毎 X の q1〜q3 に CPU の番地を読む）、書込みは X の頭で AS を見た X
    /// （staging.md §03）。S0 の CPU クロック `at` の位置で、読出しは 1、1、3、3、書込みは 1、3、3、3 スロット先の X
    /// （`at`÷4×2 から数える）。前の S のスロットの Fabric の書込みは見え、後の S の読出しは CPU の書込みを見る。
    pub fn staging_slot(at: u64, write: bool) -> u64 {
        let late = if write {
            !at.is_multiple_of(4)
        } else {
            at % 4 >= 2
        };
        at / 4 * 2 + if late { 3 } else { 1 }
    }

    /// Fabric が port 9 にアクセスしたスロットを覚える（`slot` から。スロットは増える順）。
    #[cold]
    fn mark_rq9(&mut self, slot: u64) {
        let d = slot - self.rq9_last;
        self.rq9_bits = if d >= 64 { 0 } else { self.rq9_bits << d } | 1;
        self.rq9_last = slot;
    }

    /// スロット `slot`（頭の時刻÷`SLOT`）で Fabric が port 9 にアクセスしたか（文字 ROM の調停器の RQ9。
    /// 64 スロットより前は分からず false）。
    pub fn rq9_slot(&self, slot: u64) -> bool {
        slot <= self.rq9_last
            && self.rq9_last - slot < 64
            && self.rq9_bits >> (self.rq9_last - slot) & 1 != 0
    }

    /// 文字 ROM の待ち（DR-155、DR-156）。調停器（staging.md §04 の CRA）は 16 MHz の縁ごとに動き、Fabric の
    /// port 9 の読出しが先：スロット k の q2 の縁で要求（`rq9(k)`）を見て ROM の番地を Fabric にし、2 スロット目の
    /// 後の q1 の縁で CPU に戻す（1 スロットで止まった読出しは次の q2 の縁）。CPU の要求（AS）は S0 の縁（e0＝2at）
    /// から 4 つ目の縁から見え、CPU に戻してから 4 つ目の縁でラッチを閉じ、その次の偶数の縁で DTACK を出す。
    /// 取り合いがなければ 1 ウェイト。S0 の前で要求のない最後のスロットの終わり（番地は CPU、数えは 1）から縁ごとに
    /// 回す（tools/staging/staging_logic.py の `emulator_waits` と同じ。そこで回路と突き合わせた）。
    pub fn char_rom_waits(at: u64, mut rq9: impl FnMut(u64) -> bool) -> u32 {
        let e0 = 2 * at;
        let mut j = e0 / 4;
        while j > 0 && rq9(j - 1) {
            j -= 1;
        }
        let (mut ms, mut sec, mut k) = (false, false, 1u8);
        let mut n = 4 * j;
        loop {
            let q = n % 4;
            if ms {
                if q == 2 {
                    if rq9(n / 4) {
                        sec = true;
                    } else {
                        ms = false;
                        k = 0;
                    }
                } else if q == 1 && sec {
                    ms = false;
                    k = 0;
                }
            } else if q == 2 && rq9(n / 4) {
                (ms, sec, k) = (true, false, 0);
            } else if n >= e0 + 4 {
                if k == 3 {
                    let dtack = n + n % 2;
                    return ((dtack - e0 - 4) / 2) as u32;
                }
                k += 1;
            } else {
                k = 1;
            }
            n += 1;
        }
    }

    /// Main RAM のリフレッシュとの取り合いの待ち（DR-026、DR-081、DR-152）。RAS は S4 の縁から始めたいが、
    /// リフレッシュの一続きの間とその後の休みは待つ（`vclock::main_ram_start`）。
    fn main_ram_waits(&mut self, at: u64) -> u32 {
        let a = &self.ports.acrtc;
        let v = &a.video;
        let req = RefreshRequests {
            hsync: [
                (v.lines >= 2).then(|| hsync_request(v.hsync_prev)),
                (v.lines >= 1).then(|| hsync_request(v.hsync_at)),
                a.predicted_hsync_at().map(hsync_request),
            ],
            complete: v.lines <= 2,
            watchdog: self.main_dram.watchdog,
        };
        let d = 2 * at + 4;
        let start = main_ram_start(&req, &mut self.main_dram.rasc, d);
        ((start - d) / 2) as u32
    }

    // ------------------------------------------------------------------ 解読

    fn access(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        let addr = addr & 0xFF_FFFF;
        match addr {
            0x00_0000..=0x00_FFFF => {
                self.sync_rom(at);
                // ROM への書込みは捨てる（DTACK は返す）[P]（DR-052）
                ok(mem_read(&self.boot_rom, addr as usize, size), 1)
            }
            0x01_0000..=0x01_FFFF => {
                self.sync(at);
                // 調停器が見る port 9 の要求のスロットまで基板を進める（68000 は DTACK まで待つので、次のアクセス
                // より前。DR-156）。書込みも同じ待ちで、値は捨てる
                let w = Self::char_rom_waits(at, |k| {
                    while self.ports.now() <= k * SLOT {
                        self.step_slot();
                    }
                    self.rq9_slot(k)
                });
                let i = ((addr - 0x1_0000) >> 1) as usize & 0x7FFF;
                let v = match lanes(addr, size) {
                    (true, _) => {
                        let p = &mut self.ports;
                        upper_lane(p.char_lines.read(&p.char_rom, i), size)
                    }
                    (false, _) => 0xFF,
                };
                ok(v, w)
            }
            0x10_0000..=0x11_FFFF => {
                self.sync_ram(at);
                let w = self.main_ram_waits(at);
                let off = (addr - 0x10_0000) as usize;
                if self.main_dram.dram.tracking() {
                    // RAS で語の行を活性化する（Bend モードの保持の模型）
                    self.main_dram
                        .access(&mut self.main_ram, off >> 1, at * PERIOD_8M);
                }
                match write {
                    Some(v) => {
                        mem_write(&mut self.main_ram, off, size, v);
                        ok(0, w)
                    }
                    None => ok(mem_read(&self.main_ram, off, size), w),
                }
            }
            0x12_0000..=0x12_FFFF => {
                self.sync(at);
                // 68000 が RAM に触れる X のスロットの前まで、Fabric（port 0 は S のスロット）を進める（DR-157）
                let x = Self::staging_slot(at, write.is_some());
                while self.ports.now() < x * SLOT {
                    self.step_slot();
                }
                let w = Self::staging_waits(at, write.is_some());
                let off = (addr - 0x12_0000) as usize;
                match write {
                    Some(v) => {
                        mem_write(&mut self.ports.staging, off, size, v);
                        ok(0, w)
                    }
                    None => ok(mem_read(&self.ports.staging, off, size), w),
                }
            }
            0x20_0000..=0x20_0003 => self.acrtc(at, addr, size, write),
            0x21_0000..=0x21_01FF => self.doc(at, addr, size, write),
            0x22_0000..=0x22_001F => self.dsp_bridge(at, addr, size, write),
            0x23_0000..=0x23_001F => self.adpcm_bridge(at, addr, size, write),
            0x24_0000..=0x24_003F => self.temporal(at, addr, size, write),
            0x25_0000..=0x25_0FFF => self.fabric_regs(at, addr, size, write),
            0x26_0000..=0x26_00FF => self.input_regs(at, addr, size, write),
            0x27_0000..=0x27_003F => self.video_regs(at, addr, size, write),
            0x28_0000..=0x28_1FFF => {
                // DSP 子基板の DBC・DBQ（dspboard.md §03、DR-171）：待ちは BWQ と同じ。PRGBUS は S0 のスロット K の
                // 次の終わり（2K＋4）で見る
                if size == Size::Byte {
                    self.sync(at);
                    return None;
                }
                self.sync(at / 2 * 2 + 4);
                self.ports.catch_up_dsp();
                let word = ((addr - 0x28_0000) >> 1) as u16;
                let w = Self::bports_waits(at);
                match write {
                    Some(v) => self.ports.dsp.prog_write(word, v).then_some((0, w)),
                    None => self.ports.dsp.prog_read(word).map(|v| (v, w)),
                }
            }
            0x40_0000..=0x4F_FFFF => {
                self.sync_rom(at);
                let cart = self.cart.as_ref()?;
                let off = (addr - 0x40_0000) as usize;
                let v = if off | 1 < cart.len() {
                    mem_read(cart, off, size)
                } else {
                    match size {
                        Size::Byte => 0xFF,
                        Size::Word => 0xFFFF,
                    }
                };
                // カートリッジへの書込みは捨てる [P]
                ok(v, 1)
            }
            _ => None,
        }
    }

    /// ACRTC（DR-016、DR-158）：ブリッジの調停（ABR）が S4 からの偶数の縁で CQ を立て（Fabric の DMA の語が
    /// R/W と RS を使っていれば、その切替が戻るまで待つ）、CS は CQ の縁の半周期後に出る。ACRTC は 2CLK の
    /// 立上り（T1）で認識し、次の立上りの後に DTACK を出し、ADC を通って 68000 に届く
    /// （host-acrtc-interface.md §5.1、遅れは中央の値）。CQ は、AS の戻りを見る次の S0 の縁まで保つ [P]。
    ///
    /// 映像のクロックを遅くすると待ちが延び、DTACK の認識が S0 から 65.5 クロックの立下りに間に合わなければ
    /// バスの時間切れ（DR-052）で、この窓では DTACK で終わる（DR-079。読出しは $FFFF）。T1 が AS の戻る前
    /// （S0 から 66.5 クロック [P]）なら ACRTC はそのアクセスを受ける（読出しの副作用、書込み）[P][V]。
    /// クロックが止まっていれば ACRTC は CS を見ない。バイトの読出しは選ばれず（ADC）バスエラー。バイトの
    /// 書込みは、68000 が両方のレーンに出す同じバイトを ACRTC が語として受け、DTACK も BRG も出ないので
    /// バスエラーで終わる（その 67 クロックの間、CQ が DMA を止める。video.md §04）。
    fn acrtc(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        self.sync(at);
        if size == Size::Byte && write.is_none() {
            return None;
        }
        let rs = addr & 2 != 0;
        let s0 = at * PERIOD_8M;
        let berr = s0 + BERR_HALF_CLOCKS * PERIOD_8M / 2;
        let cycle_end = s0 + u64::from(BERR_CYCLE_CLOCKS) * PERIOD_8M;
        let as_up = cycle_end - PERIOD_8M / 2;
        let w = write.map(|v| match size {
            Size::Byte => (v & 0xFF) * 0x0101,
            Size::Word => v,
        });
        // S4 の縁を含むスロットの前まではまとめて進め（CQ は S4 より前には立たない）、CQ が立つまで基板を進める
        let s4 = s0 + 2 * PERIOD_8M;
        self.sync_time(s4);
        self.ports.acrtc.cpu_begin(s4, berr, rs, w);
        let t1 = loop {
            if let Some((_, t1)) = self.ports.acrtc.cpu_cq() {
                break t1;
            }
            if self.ports.now() >= berr {
                // DMA が R/W を離さないまま：CQ も BRG も出ず、バスエラー
                self.ports.acrtc.cpu_end();
                return None;
            }
            self.step_slot();
        };
        let waits = match (t1, self.ports.acrtc.period_2clk()) {
            (Some(t1), Some(p)) if size == Size::Word && acrtc_dtack(t1, p) < berr => {
                let (recognized, waits) = doc::host_recognize(s0, acrtc_dtack(t1, p));
                (recognized < berr).then_some(waits)
            }
            _ => None,
        };
        let (end, take) = match (waits, t1) {
            (Some(w), _) => (s0 + (4 + u64::from(w)) * PERIOD_8M, true),
            (None, Some(t1)) => (cycle_end, t1 < as_up),
            (None, None) => (cycle_end, false),
        };
        self.ports.acrtc.cpu_release(end, take);
        if let Some(t1) = t1.filter(|_| take) {
            self.sync_time(t1);
            while self.ports.acrtc.cpu_done().is_none() && self.ports.now() <= t1 {
                self.step_slot();
            }
        }
        let v = self.ports.acrtc.cpu_done().unwrap_or(0);
        self.ports.acrtc.cpu_end();
        match (size, waits) {
            (Size::Byte, _) => None,
            (_, Some(w)) => Some((if write.is_some() { 0 } else { v }, w)),
            (_, None) => self.bridge_timeout(addr, write.is_some()),
        }
    }

    /// ブリッジの窓の時間切れ（DR-079）：BERR の代わりに DTACK で終わる。
    fn bridge_timeout(&mut self, addr: u32, write: bool) -> Access {
        self.log.bridge_timeouts += 1;
        self.log.last_bridge_timeout = Some((addr & 0xFF_FFFF, write));
        Some((BRIDGE_TIMEOUT_DATA, BRIDGE_TIMEOUT_WAITS))
    }

    /// DOC のブリッジ（DR-051）。DTACK まで進め、時間切れなら DTACK で終わる（DR-079）。
    fn doc(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        self.sync(at);
        if self.doc_trace.len() < 8 {
            self.doc_trace.push((addr, write.is_some()));
        }
        let s0 = at * PERIOD_8M;
        let (uds, lds) = lanes(addr, size);
        let w = write.map(|v| match size {
            Size::Byte => v << 8,
            Size::Word => v,
        });
        if self.ports.doc_host_begin(s0, addr, uds, lds, w) == HostReply::BusError {
            return None;
        }
        let berr = s0 + BERR_HALF_CLOCKS * PERIOD_8M / 2;
        loop {
            self.step_slot();
            if let Some(d) = self.ports.doc_host_poll() {
                if d.recognized >= berr {
                    return self.bridge_timeout(addr, write.is_some());
                }
                return ok(u16::from(d.read.unwrap_or(0)), d.waits);
            }
            if self.ports.now() > berr {
                self.ports.doc_board.host_abort();
                return self.bridge_timeout(addr, write.is_some());
            }
        }
    }

    /// DSP bridge（DR-029、DR-049、DR-053）。回路は DSP 子基板の DBC・DBQ・DRD（dspboard.md §03、DR-171）：待ちは
    /// BWQ と同じ（`bports_waits`）。書込みのストローブは q1(K+2) の縁で効き、読出しも DSP をスロット K+1 の
    /// 終わりまで進めた値（DSP の時計とは非同期なので、その近くの値）。
    fn dsp_bridge(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        let off = addr & 0x1F;
        if size == Size::Byte || off > 0x06 {
            self.sync(at);
            return None;
        }
        self.sync(at / 2 * 2 + 4);
        self.ports.catch_up_dsp();
        let waits = Self::bports_waits(at);
        let p = &mut self.ports;
        let r = match (off, write) {
            (0x00, Some(v)) => {
                let bio = match (v >> 1) & 3 {
                    0 => BioSel::InputReady,
                    1 => BioSel::OutputSpace,
                    2 => BioSel::Mailbox,
                    _ => BioSel::AudioTick,
                };
                p.dsp.set_ctrl(DspCtrl {
                    reset: v & 1 != 0,
                    bio,
                });
                self.dsp_irq_en = v & 8 != 0;
                ok(0, 0)
            }
            (0x00, None) => {
                let c = p.dsp.ctrl();
                let bio = match c.bio {
                    BioSel::InputReady => 0,
                    BioSel::OutputSpace => 1,
                    BioSel::Mailbox => 2,
                    BioSel::AudioTick => 3,
                };
                ok(
                    u16::from(c.reset) | (bio << 1) | (u16::from(self.dsp_irq_en) << 3),
                    0,
                )
            }
            (0x02, None) => {
                let s = p.dsp.status(&p.dsp_in, &p.dsp_out);
                let v = u16::from(s.prgbus)
                    | (u16::from(s.input_ready) << 1)
                    | (u16::from(s.output_space) << 2)
                    | (u16::from(s.command) << 3)
                    | (u16::from(s.response) << 4)
                    | (u16::from(s.underrun) << 5)
                    | (u16::from(s.overrun) << 6);
                ok(v, 0)
            }
            (0x02, Some(v)) => {
                p.dsp.clear_flags(v & 0x20 != 0, v & 0x40 != 0);
                ok(0, 0)
            }
            (0x04, Some(v)) => {
                p.dsp.write_mailbox(v);
                ok(0, 0)
            }
            (0x04, None) => ok(0, 0),
            (0x06, None) => ok(p.dsp.read_response(), 0),
            (0x06, Some(_)) => ok(0, 0),
            _ => None,
        };
        r.map(|(v, _)| (v, waits))
    }

    /// ADPCM の窓と Temporal の窓の待ち（BWQ。bports.md §03、DR-169）：DTACK は窓の正しい語のアクセスを q0 の縁で
    /// 認めて出し、68000 は次の立下り（q1）で見る。S0 が q2（`at` が奇数）なら 1、q0 なら 2。
    pub fn bports_waits(at: u64) -> u32 {
        if at % 2 == 1 { 1 } else { 2 }
    }

    /// ADPCM bridge と本体 DAC（DR-017、DR-019、DR-053）。待ちは BWQ（DR-169）。回路（bports.md §03・§05、DR-170）の
    /// 時点に合わせる：S0 のスロットを K とすると、書込みのストローブは q1(K+2) の縁で効き（スロット K+1 の終わり
    /// まで進めてから）、68000 が q3(K+2) で取る読出し（74LS253・RMX・74LS244 を通る）は、スロット K+1 の終わりの
    /// 値。STATUS の V̄C̄K̄ は 74S175 の VS2 で、τ3(K+1)（q3(K+1)＋15 ns）のレベル。
    fn adpcm_bridge(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        let off = addr & 0x1F;
        let dac = matches!(off, 0x10 | 0x12 | 0x14);
        if size == Size::Byte || !(matches!(off, 0x00 | 0x02) || dac) || (dac && self.ports.doc) {
            self.sync(at);
            return None;
        }
        let k = at / 2;
        self.sync(2 * k + 4);
        let p = &mut self.ports;
        let waits = Self::bports_waits(at);
        let r = match (off, write) {
            (0x00, Some(v)) => {
                p.adpcm_port.set_ctrl(AdpcmCtrl {
                    reset: v & 1 != 0,
                    s1: v & 2 != 0,
                    s2: v & 4 != 0,
                    low_first: v & 8 != 0,
                    no_replace: v & 0x10 != 0,
                    half_irq: v & 0x20 != 0,
                });
                ok(0, 0)
            }
            (0x00, None) => {
                let c = p.adpcm_port.ctrl();
                let v = u16::from(c.reset)
                    | (u16::from(c.s1) << 1)
                    | (u16::from(c.s2) << 2)
                    | (u16::from(c.low_first) << 3)
                    | (u16::from(c.no_replace) << 4)
                    | (u16::from(c.half_irq) << 5);
                ok(v, 0)
            }
            (0x02, None) => {
                // bit 6–0 は語数のカウンタ、bit 10 は V̄C̄K̄ を同期化した VS2（DR-096、OI-064、DR-170）
                let n = u16::from(p.adpcm.count());
                let vck = p.adpcm_port.vck_at_time((k + 1) * SLOT + TAU3);
                let v = n
                    | (u16::from(p.adpcm_port.underrun) << 8)
                    | (u16::from(n <= 32) << 9)
                    | (u16::from(vck) << 10);
                ok(v, 0)
            }
            (0x02, Some(v)) => {
                if v & 0x100 != 0 {
                    p.adpcm_port.underrun = false;
                }
                ok(0, 0)
            }
            (0x10, Some(v)) => {
                p.main_dac.direct = v & 1 != 0;
                ok(0, 0)
            }
            (0x10, None) => ok(u16::from(p.main_dac.direct), 0),
            (0x12, None) => {
                let v = u16::from(p.dac.count()) | (u16::from(p.main_dac.underrun) << 8);
                ok(v, 0)
            }
            (0x12, Some(v)) => {
                if v & 0x100 != 0 {
                    p.main_dac.underrun = false;
                }
                ok(0, 0)
            }
            (0x14, Some(v)) => {
                if p.main_dac.direct {
                    p.main_dac.latch = v;
                }
                ok(0, 0)
            }
            (0x14, None) => ok(p.main_dac.latch, 0),
            _ => None,
        };
        r.map(|(v, _)| (v, waits))
    }

    /// Temporal RAM のポインタ（DR-053）。0x240020〜 は映像入力基板のレジスタ（基板があるときだけ。`capture_reg`）。
    /// 回路（bports.md §03・§04、
    /// DR-169）の時点に合わせる：S0 のスロットを K とすると、書込みのストローブは q1(K+2) の縁で効き（スロット K+1 の
    /// 終わりまで進めてから）、68000 が q3(K+2) で取る読出しは、アクセス K までと q1(K+1) の消去の後の値（スロット K
    /// の終わりまで進め、K+1 の頭の PORT_RESET を足す）。
    fn temporal(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        let off = addr & 0x3F;
        if off >= 0x20 && size != Size::Byte && self.ports.modules & 1 << 8 != 0 {
            return self.capture_reg(at, off, write);
        }
        if size == Size::Byte || off > 0x06 {
            self.sync(at);
            return None;
        }
        let k = at / 2;
        let waits = Self::bports_waits(at);
        if let Some(v) = write {
            self.sync(2 * k + 4);
            let m = k + 2;
            let t = &mut self.ports.temporal;
            match off {
                0x00 => t.cpu_load(m, true, v),
                0x02 => t.cpu_load(m, false, v),
                0x04 => {
                    t.cpu_ctrl(m, v);
                    self.temporal_sync = v & 2 != 0;
                    self.temporal_rsync = v & 4 != 0;
                }
                // 0x06（DIST）は DTACK を返すだけ
                _ => {}
            }
            return ok(0, waits);
        }
        self.sync(2 * k + 2);
        let reset = self.fabric.port_reset_due(k + 1);
        let t = &self.ports.temporal;
        let (w, r, ovr, und) = t.view(k + 1, (reset & 0x40 != 0, reset & 0x80 != 0));
        let v = match off {
            0x00 => w,
            0x02 => r,
            0x04 => {
                u16::from(self.temporal_sync) << 1
                    | u16::from(self.temporal_rsync) << 2
                    | u16::from(t.hold) << 3
                    | u16::from(w == r) << 4
                    | u16::from(ovr) << 8
                    | u16::from(und) << 9
            }
            _ => w.wrapping_sub(r),
        };
        ok(v, waits)
    }

    /// 映像入力基板のレジスタ（0x240020〜0x240028、語。DR-209）。基板はホストバスを拡張の端子から受け、
    /// 答えの時点は Temporal の窓と同じにする [P][V]（OI-124）。表にない番地はバスエラー。
    fn capture_reg(&mut self, at: u64, off: u32, write: Option<u16>) -> Access {
        if off > 0x28 {
            self.sync(at);
            return None;
        }
        let k = at / 2;
        let waits = Self::bports_waits(at);
        if let Some(v) = write {
            self.sync(2 * k + 4);
            self.ports.capture.write_reg(off, v);
            return ok(0, waits);
        }
        self.sync(2 * k + 2);
        let now = self.now();
        self.ports.capture.read_reg(off, now).map(|v| (v, waits))
    }

    /// Data Fabric のレジスタ（DR-046 (10)、fabric.md §07）。HACK・REQ の規則（DR-098）：効くスロットと待ちは
    /// S0 のスロットと位相で決まる。書込みは答えのために基板を進めず、読出しと A ファイルは DTACK のスロットまで
    /// 進める。
    fn fabric_regs(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        self.sync(at);
        if size == Size::Byte {
            return None;
        }
        let off = (addr - 0x25_0000) as u16;
        // S0 を含むスロット（基板が先に進んでいれば、そのぶん前）
        let (s0, now, slot) = (at * PERIOD_8M, self.ports.now(), self.fabric.slot());
        let n = if s0 >= now {
            slot + (s0 - now) / SLOT
        } else {
            slot.saturating_sub((now - s0).div_ceil(SLOT))
        };
        let r = match self
            .fabric
            .host_begin(n, at & 1 != 0, off, write, &self.ports)
        {
            HostStart::BusError => return None,
            HostStart::Done(r, waits) => (r, waits),
            HostStart::Pending => loop {
                self.step_slot();
                if let Some(r) = self.fabric.host_finish() {
                    break r;
                }
            },
        };
        match r {
            (HostReply::Data(v), waits) => ok(v, waits),
            (_, waits) => ok(0, waits),
        }
    }

    /// 入力と ACIA（仕様書 §09、DR-028、DR-053。回路は input.md §04・§05、DR-164）。語の書込みは、DEC の WSN を
    /// IRQ が CPU の立上りで取った WQ で DTACK を返すので 1 待ち。
    fn input_regs(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        self.sync(at);
        let off = addr & 0xFF;
        if off & 0xFE == 0x14 || off & 0xFE == 0x16 {
            // ACIA は VPA のサイクルで、D15–D8 につながる。読出しは上位バイトレーン（UDS）だけ。書込みは DEC が
            // 幅を見ずに VPA を返し、68000 は奇数番地のバイトも両方のレーンに出すので、0x15・0x17 も受ける
            if write.is_none() && !lanes(addr, size).0 {
                return None;
            }
            let rs = off & 0xFE == 0x16;
            let waits = Self::vpa_waits(at);
            return match write {
                Some(v) => {
                    let b = match size {
                        Size::Byte => v as u8,
                        Size::Word => (v >> 8) as u8,
                    };
                    self.acia.write(rs, b);
                    ok(0, waits)
                }
                None => ok(upper_lane(self.acia.read(rs), size), waits),
            };
        }
        if size == Size::Byte {
            return None;
        }
        let i = &mut self.input;
        match (off, write) {
            (0x00, None) => ok(i.port_a, 0),
            (0x02, None) => ok(i.port_b, 0),
            (0x04..=0x12, None) => ok(i.axis[((off - 4) / 2) as usize], 0),
            (0x00..=0x12, Some(_)) => ok(0, 1),
            (0x18, None) => {
                let midi = if self.acia.irq() { INPUT_MIDI } else { 0 };
                let cart = if self.cart.is_some() { INPUT_CART } else { 0 };
                ok(i.status | midi | cart, 0)
            }
            (0x18, Some(v)) => {
                i.status &= !(v & (INPUT_PORT_A | INPUT_PORT_B | INPUT_EXTRIG));
                ok(0, 1)
            }
            (0x1A, None) => ok(i.enable, 0),
            (0x1A, Some(v)) => {
                i.enable = v & (INPUT_PORT_A | INPUT_PORT_B | INPUT_EXTRIG);
                ok(0, 1)
            }
            _ => None,
        }
    }

    /// パレットと映像の割込み（DR-027、DR-053、回路は video.md §07・§08、DR-161・DR-162）。VDC は語のアクセスに
    /// だけ DTACK を出す。書込み専用のレジスタ（パレット、PAL_CTRL、LINE_CMP）の読出しにも DTACK を出さない。
    fn video_regs(&mut self, at: u64, addr: u32, size: Size, write: Option<u16>) -> Access {
        self.sync(at);
        let off = addr & 0x3F;
        if off < 0x20 {
            // パレット：VPC は AS・番地・R/W だけで書込みを受ける（`Video::palette_grant`）。DTACK は、ふつうは
            // 受けた縁 g の 3 縁後、DIRECT なら 7 縁後の奇数の縁で認める
            let x = write?;
            let e0 = 2 * at;
            let next_hs = self.ports.acrtc.predicted_hsync_at();
            let now = self.ports.now();
            let v = &mut self.ports.acrtc.video;
            let g = v.palette_grant(e0, next_hs);
            let n = (off >> 1) as usize;
            if size == Size::Byte {
                // 68000 は同じバイトを両方のレーンに出し、VPC は語として受ける。VDC は DTACK を出さず、
                // バスエラーで終わる（AS が戻るまで次を受けない）
                let end = e0 + 2 * u64::from(BERR_CYCLE_CLOCKS);
                v.palette_write(now, g, end, n, (x & 0xFF) * 0x0101);
                return None;
            }
            let waits = if v.direct {
                (g - e0) / 2 + 1
            } else {
                (g - e0) / 2 - 1
            };
            v.palette_write(now, g, e0 + 2 * (4 + waits), n, x);
            return ok(0, waits as u32);
        }
        if size == Size::Byte {
            return None;
        }
        if off == 0x24 && write.is_none() {
            // LINE は 74LS244 で素通しなので、68000 が S6 の終わり（S0 から 3.5 クロック）に取る値になる。カウンタ
            // から CPU までの遅れを引いた時刻（`LINE_READ`）までに変わった値を返す（DR-260）
            let before = self.ports.acrtc.video.raster;
            self.sync((at + 4) & !1);
            let cut = at * PERIOD_8M + LINE_READ;
            return ok(self.ports.acrtc.line_at(cut, before), 0);
        }
        // 書込みの DTACK は入力の部の WQ（DEC の WSN を CPU の立上りで取る）なので 1 待ち（input.md §05）
        let v = &mut self.ports.acrtc.video;
        match (off, write) {
            (0x20, Some(x)) => {
                v.direct = x & 1 != 0;
                ok(0, 1)
            }
            (0x22, Some(x)) => {
                v.write_irq(x);
                ok(0, 1)
            }
            (0x22, None) => ok(v.read_irq(), 0),
            // LINE への書込みは DTACK だけ
            (0x24, Some(_)) => ok(0, 1),
            (0x26, Some(x)) => {
                v.line_cmp = x & 0xFF;
                ok(0, 1)
            }
            _ => None,
        }
    }

    fn reply(&mut self, addr: u32, write: bool, a: Access) -> BusReply {
        match a {
            Some((data, waits)) => BusReply::Ok { data, waits },
            None => {
                self.log.bus_errors += 1;
                self.log.last_bus_error = Some((addr & 0xFF_FFFF, write));
                BusReply::BusError {
                    clocks: BERR_CYCLE_CLOCKS,
                }
            }
        }
    }

    // ------------------------------------------------------------------ 音声

    /// 音声の 1 標本（DR-054）。DOC はチャネルの平均を偶数＝L、奇数＝R に足す。子基板がないときは本体 DAC。
    /// ADPCM は両方に半分ずつ。
    fn mix(&mut self) -> (i16, i16) {
        let p = &mut self.ports;
        let (mut l, mut r) = (0i32, 0i32);
        if p.doc {
            p.catch_up_doc();
            let ch = p.doc_board.take_channel_average();
            for (c, v) in ch.iter().enumerate() {
                if c % 2 == 0 {
                    l += v;
                } else {
                    r += v;
                }
            }
            l /= 4;
            r /= 4;
        } else {
            let o = p.main_dac.out();
            l += (i32::from((o >> 8) as u8) - 128) << 7;
            r += (i32::from(o as u8) - 128) << 7;
        }
        let a = i32::from(p.adpcm_port.msm.dac_code()) << 3;
        l += a / 2;
        r += a / 2;
        let c = |x: i32| x.clamp(i16::MIN.into(), i16::MAX.into()) as i16;
        (c(l), c(r))
    }

    /// LINE OUT（analog.rs）：192 kHz の刻みを `now` の前まで進め、48 kHz の標本を `line_out` に出す。
    /// 標本の時刻の条件は `mix` と同じ（`next_sample` から始める）。入力は刻みの間の平均：DOC の S/H の和は
    /// 子基板が積分したもの、本体 DAC のラッチは最後の拍の時刻に変わったとし（拍がなければ刻みの時刻。
    /// DIRECT の書込み）、DA OUT は変わった時刻をアダプタが記録する。
    #[inline(never)]
    fn line(&mut self) {
        let now = self.ports.now();
        self.ports.catch_up_doc();
        // 映像系のクロックを LINE OUT で動かす（`vco video`、DR-228）。設定はこの間に変わらない
        let vco = self.video_vco();
        loop {
            let t = self.analog.next_tick(self.next_sample);
            if t >= now {
                break;
            }
            let p = &mut self.ports;
            let a = &mut self.analog;
            let o = p.main_dac.out();
            for (h, u) in a.dac.iter_mut().zip([(o >> 8) as u8, o as u8]) {
                let v = i64::from(u) - 128;
                if v != h.value() {
                    let at = p.audio.beat_at().filter(|&b| b + TICK > t).unwrap_or(t);
                    h.set(at, v);
                }
            }
            let da = i64::from(p.adpcm_port.da_out);
            if da != a.da.value() {
                a.da.set(p.adpcm_port.da_at, da);
            }
            let doc = p.doc_board.take_line(t);
            let dac = [a.dac[0].take(t), a.dac[1].take(t)];
            let da = a.da.take(t);
            let span = TICK as f64;
            // Audio IN：48 kHz の標本の頭の刻みで次を取る（DR-129）
            if a.starts_sample() {
                self.line_in_now = self.line_in.pop_front();
            }
            let line = match p.acrtc.video.scope.as_deref() {
                // VIDEO OUT を AUDIO IN に挿したケーブル（`vmix`、DR-226）：L と R の両方に（ホストの音は
                // 取って捨てる。プラグを抜いたのと同じ）
                Some(s) => {
                    let v = s.volts(t / TICK);
                    Some([v, v])
                }
                None => self.line_in_now.map(|(l, r)| {
                    let k = analog::parts::LIN_V_FS / 32768.0;
                    [f64::from(l) * k, f64::from(r) * k]
                }),
            };
            let inp = analog::Inputs {
                doc: if p.doc {
                    [doc[0] as f64 / span, doc[1] as f64 / span]
                } else {
                    [0.0; 2]
                },
                dac: [dac[0] as f64 / span, dac[1] as f64 / span],
                dac_on: !p.doc,
                da: da as f64 / span,
                line,
            };
            if let Some(s) = a.tick(&inp) {
                self.line_out.push(s);
            }
            // DOC 子基板の A/D の段の出力を、A/D の入力の線に（変換の終わりに DOC が取る）
            if a.line.used {
                p.doc_board.doc.set_ad_input(a.line.code);
            }
            if let Some(v) = vco {
                vclock::steer_video_clock(a, &mut p.acrtc, v);
            }
        }
    }

    // ------------------------------------------------------------------ ホストから

    /// ベンド点の設定を回路に入れる（Bend モード）か、工場出荷に戻す（通常モード）。DR-065。
    /// 時刻と IC の状態はそのまま続く（クロックは次の周期から変わる）。
    pub fn apply_bends(&mut self) {
        let on = self.bends.mode == Mode::Bend;
        let p = &mut self.ports;
        p.touch_doc();
        p.catch_up_dsp();
        p.char_lines = if on {
            self.bends.char_lines.clone()
        } else {
            RomLines::default()
        };
        let [doc, dsp, adpcm, audio] = if on {
            self.bends.clocks
        } else {
            Default::default()
        }
        .periods();
        p.doc_board.set_clock_period(doc);
        p.doc_board.sig_wiring = if on { self.bends.sig } else { SigWiring::Both };
        let now = p.now();
        p.doc_board
            .set_bends(on.then_some((&self.bends.doc_lines, self.bends.dram)), now);
        // 同期化の FF の判定点の個体と温度と、段の数（DR-088）：通常モードは個体 0・25 °C、2 段
        let (env, st) = if on {
            (self.bends.dram, self.bends.sync)
        } else {
            (DramEnv::default(), SyncStages::default())
        };
        p.doc_board.set_sync(env, st.doc < 2);
        p.acrtc.set_sync(env, st.acrtc);
        p.dsp.set_input_period(4 * dsp);
        // プログラム RAM のアクセス時間の個体と温度（DR-083）：通常モードは個体 0・25 °C
        p.dsp.set_access_env(if on {
            self.bends.dram
        } else {
            DramEnv::default()
        });
        p.adpcm_port.set_input_period(adpcm);
        p.audio.set_input_period(audio);
        // 音の線（DR-225）：通常モードは何もつながない
        let b = &self.bends;
        p.main_dac.lines = if on {
            b.dac.active().map(Box::new)
        } else {
            None
        };
        p.adpcm_port
            .set_lines(if on { b.adpcm.active() } else { None });
        p.doc_board
            .set_ca_lines(if on { b.doc_ca.active() } else { None });
        // ミキサの出力からの帰還（DR-226）
        self.analog.set_feedback(if on { b.fb } else { None });
        let pins = if on {
            self.bends.fifos
        } else {
            [FifoPins::default(); 4]
        };
        for (f, pin) in [&mut p.dac, &mut p.dsp_in, &mut p.dsp_out, &mut p.adpcm]
            .into_iter()
            .zip(pins)
        {
            f.pins = pin;
        }
        self.apply_video_bends(on);
    }

    /// ベンド点の命令（`Bends::command`）を 1 行実行し、回路に入れる。
    pub fn bend(&mut self, line: &str) -> Result<(), String> {
        self.bends.command(line)?;
        self.apply_bends();
        Ok(())
    }

    /// ホストの入力：PORT_A・PORT_B が変わったら INPUT_IRQ_STATUS の bit を立てる。
    pub fn set_ports(&mut self, a: u16, b: u16) {
        if a != self.input.port_a {
            self.input.status |= INPUT_PORT_A;
        }
        if b != self.input.port_b {
            self.input.status |= INPUT_PORT_B;
        }
        self.input.port_a = a;
        self.input.port_b = b;
    }

    /// RESET 命令：周辺をリセットする [P]（DR-052）。ACRTC、DSP と ADPCM の CTRL、本体 DAC、映像と
    /// 入力の割込みの許可、入力の保留（IRQ の PAL は RSTN で全部を 0 にする。input.md §05）、DOC（子基板の
    /// RESET）。ACIA には RESET の端子がない。Fabric は扱わない [V]。
    pub fn peripheral_reset(&mut self) {
        let p = &mut self.ports;
        p.touch_doc();
        p.catch_up_dsp();
        p.acrtc.acrtc.reset();
        p.dsp.set_ctrl(DspCtrl::default());
        p.adpcm_port.set_ctrl(AdpcmCtrl::default());
        p.main_dac.direct = false;
        p.acrtc.video.write_irq(0);
        p.acrtc.video.direct = false;
        if p.doc {
            p.doc_board.doc.set_reset(true);
            p.doc_board.doc.set_reset(false);
        }
        self.dsp_irq_en = false;
        self.input.enable = 0;
        self.input.status = 0;
        self.temporal_sync = false;
        self.temporal_rsync = false;
        self.ports.temporal.hold = false;
    }
}

impl Bus for System {
    fn read(&mut self, at: u64, addr: u32, _fc: u8, size: Size) -> BusReply {
        let a = self.access(at, addr, size, None);
        self.reply(addr, false, a)
    }

    fn write(&mut self, at: u64, addr: u32, _fc: u8, size: Size, value: u16) -> BusReply {
        let a = self.access(at, addr, size, Some(value));
        self.reply(addr, true, a)
    }

    fn iack(&mut self, at: u64, _level: u8) -> IackReply {
        self.sync(at);
        self.log.iacks += 1;
        IackReply::Autovector {
            waits: Self::vpa_waits(at),
        }
    }

    /// `run_frame`・`run_until` の間は、レベルが変わりえない時刻（`ipl_stable_until`）までの問い合わせに、
    /// 基板を追いつかせずに前のレベルを返す（DR-138）。
    fn ipl(&mut self, at: u64) -> u8 {
        // 68000 は、割込みを決めるバスサイクルの S0 の 1.5 クロック前の立下りで取り込む（OI-146）。映像の割込みの
        // 保留は VPR が C16 の縁で取るので（video.md §07）、その立下りで見えるのは、C16 の 1 周期前（S0 の 2 クロック
        // 前）より前に立った要求（DR-235）。スロットの単位で変わる要求は、どちらで切っても同じスロットまでになる
        let t = at.saturating_sub(2) * PERIOD_8M;
        if t <= self.lazy.until {
            self.lazy.behind = self.lazy.behind.max(at);
            return self.lazy.ipl;
        }
        self.catch_up_time(t);
        self.ports.settle_doc_irq();
        let mut l = self.irq_levels();
        let mut last = l;
        // 68000 が DOC に触れた直後は、基板が t より先まで進んでいることがある。DOC の割込みは、変わった E の立下りの
        // あるスロットの終わりに変わるとするので、その前ならまだ見えない（DR-265）
        let doc_later = self.ports.doc && self.ports.doc_board.irq_later_than(t);
        if doc_later {
            l ^= 1 << 4;
        }
        // 映像の割込みと ACIA の割込みも同じ（DR-275）。t 以後に立った映像の割込みと、t より後の周期で立った ACIA の
        // 割込みは、まだ見えない
        let video_later = l & (1 << 6) != 0 && self.ports.acrtc.irq_rise_at() >= t;
        if video_later {
            l ^= 1 << 6;
        }
        let acia_later = l & (1 << 5) != 0 && self.lazy.acia_irq_at * PERIOD_8M > t;
        if acia_later {
            l ^= 1 << 5;
        }
        // 基板はスロットの単位で進む。t がスロットの途中なら、そのスロットも進め（終わりは次のバスサイクルの S0
        // を越えない）、映像の割込み（ACRTC の IRQ を含む）は立った 2CLK が t より前かを見る。ほかの要求は、
        // スロットの終わりで変わるとする
        let now = self.ports.now();
        if now < t && l & (1 << 6) == 0 {
            self.sync_time(now + SLOT);
            self.ports.settle_doc_irq();
            last = self.irq_levels();
            if last & (1 << 6) != 0 && self.ports.acrtc.irq_rise_at() < t {
                l |= 1 << 6;
            }
        }
        if self.ports.deferring() && !doc_later && !video_later && !acia_later {
            self.lazy.until = self.ipl_stable_until();
            self.lazy.ipl = encode_ipl(last);
        }
        encode_ipl(l)
    }

    fn reset_out(&mut self, at: u64) {
        self.sync(at);
        self.peripheral_reset();
    }
}

/// 本体：68000 と、その外側。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Console {
    pub cpu: Hd68000,
    pub sys: System,
}

impl Default for Console {
    fn default() -> Self {
        Self::new()
    }
}

impl Console {
    pub fn new() -> Self {
        Self {
            cpu: Hd68000::new(),
            sys: System::new(),
        }
    }

    /// 電源投入：68000 のリセットの例外処理（SSP と PC を読む）。
    pub fn power_on(&mut self) {
        self.cpu.reset(&mut self.sys);
    }

    /// 1 命令（または例外処理）を実行する。かかった CPU クロックを返す。基板は最後のバスサイクル
    /// までしか進まないので、続けて `run_until` か `sys.sync` で追いつかせる。
    pub fn step(&mut self) -> u32 {
        let n = self.cpu.step(&mut self.sys);
        if !self.sys.doc_trace.is_empty() {
            self.check_doc_rule();
        }
        n
    }

    /// CPU クロック `clock` まで命令を実行し、基板もそこまで（68000 が次に割込みを見る時点まで。`settle`）進める。
    pub fn run_until(&mut self, clock: u64) {
        self.sys.ports.defer(true);
        self.run_to(clock);
        self.sys.ports.defer(false);
    }

    /// `run_until` の中身。何もしていない DOC 子基板と RESET の間の DSP は、スロットごとに進めず、見られる前に
    /// まとめて進める（DR-134。`FabricPorts::defer`）。使う側は、返る前に `defer(false)` で追いつかせる。
    fn run_to(&mut self, clock: u64) {
        while self.cpu.clock < clock {
            self.step();
            if self.cpu.state == RunState::Stopped {
                self.skip_polls(clock);
            }
        }
        self.settle(clock);
    }

    /// 命令の境目で、基板を CPU クロック `clock` まで進める。ただし 68000 が次に割込みを見る時点は越えない：
    /// STOP の間は今の 6 クロック前、命令の実行中は 2 クロック前のレベルを見るので（`Bus::ipl`）、先へ進めると、
    /// その後に立った要求が 1 回早く見え、区切り方で結果が変わる（DR-260）。残りは次のアクセスで進む。
    pub fn settle(&mut self, clock: u64) {
        let look = self.cpu.clock.saturating_sub(IPL_LOOK_BACK);
        self.sys.sync_behind(clock.min(look));
    }
    /// STOP で割込みを待つ間、割込みのレベルが変わりえない問い合わせを飛ばす（DR-136）。68000 は 4 クロック
    /// ごとに基板をその時刻まで進めてレベルを見るが、`System::ipl_stable_until` までのスロットしか進めない
    /// 問い合わせは、今のレベルを見る。それを見ても何もしない（受け付けず、NMI の縁を見る `ipl_seen` と同じ
    /// 値。`Hd68000::ignores`）なら飛ばす。STOP でマスクを下げた直後に、出ていた要求を受け付けるときは
    /// 飛ばさない。基板は次の問い合わせでまとめて進む。`clock` 以降の問い合わせは飛ばさない。
    fn skip_polls(&mut self, clock: u64) {
        if !self.cpu.ignores(self.sys.ipl_level()) {
            return;
        }
        let c = self.cpu.clock;
        let last = (self.sys.ipl_stable_until() / PERIOD_8M).min(clock.saturating_sub(1));
        if last >= c {
            self.cpu.clock = c + 4 * ((last - c) / 4 + 1);
        }
    }

    /// DR-030 の規約を 1 命令ごとに確かめる。TST・BTST・CMP で 0xE0・0xE2 を読む違反は、
    /// 1 回の読みなので見分けない [V]。
    fn check_doc_rule(&mut self) {
        let t = std::mem::take(&mut self.sys.doc_trace);
        let rmw = t
            .iter()
            .any(|&(a, w)| !w && t.iter().any(|&(b, w2)| w2 && a == b));
        if rmw || t.len() > 1 {
            self.sys.log.doc_rule_warnings += 1;
            self.sys.log.last_doc_rule = Some(t[0].0);
        }
    }

    /// 次のフレーム（ACRTC のラスタが 0 に戻る）まで進める。上限は 2 フレーム分。
    /// 表示が止まっているか、映像のクロックを基板の半分より遅くした（止めた）ときは約 1/60 秒
    /// （ホストが仮想機の時刻で進め、フレームを待って固まらない）。
    pub fn run_frame(&mut self) {
        let start = self.cpu.clock;
        self.run_frame_part(start, u64::MAX);
    }

    /// `run_frame` を途中の CPU クロック `until` で切れるようにしたもの。`start` はそのフレームを始めた
    /// クロック（上限の 2 フレーム分・約 1/60 秒はそこから数える）。フレームが終わった（か上限に来た）
    /// ら true、`until` で切ったら false を返し、続きは同じ `start` でまた呼ぶ。ホストがフレームを細かく
    /// 分けて MIDI を受け、音を早く渡すため（DR-196）。分けても仮想機の結果は同じ（試験
    /// `running_a_frame_in_parts_matches_run_frame`）。
    pub fn run_frame_part(&mut self, start: u64, until: u64) -> bool {
        const FRAME: u64 = 8_000_000 / 60;
        let f = self.sys.ports.acrtc.video.frames;
        let p21 = self.sys.ports.acrtc.video_period();
        let slow = p21 == 0 || p21 > 2 * PERIOD_21M;
        let mut done = false;
        self.sys.ports.defer(true);
        while self.sys.ports.acrtc.video.frames == f {
            let limit = if self.sys.ports.acrtc.acrtc.display_running() && !slow {
                start + 2 * FRAME
            } else {
                start + FRAME
            };
            if self.cpu.clock >= limit {
                done = true;
                break;
            }
            if self.cpu.clock >= until {
                break;
            }
            self.run_to((self.cpu.clock + 64).min(limit).min(until));
        }
        self.sys.ports.defer(false);
        done || self.sys.ports.acrtc.video.frames != f
    }
}
