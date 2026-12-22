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
//! - ブリッジの調停（A 基板の ABR。video.md §04、DR-158）：P1A はアクセスを始めるスロットの頭（q0 の縁）で
//!   DACKN を出す。ABR はそれを次の縁で見て R/W・RS の切替（FS）を Fabric にし、その 2 縁後（q3）に
//!   ACRTC の DACK（FO）を出す。P1A が DACKN を戻した次の縁で DACK を戻し、切替はその 1 縁後、FSD は
//!   さらに 1 縁後に戻る。68000 のアクセスの CQ は、S4 からの偶数の縁で FS も FSD も出ていなければ立て、
//!   AS の戻り（次の S0 の縁で見える [P]）まで保つ。CQ の間は FS を出さない。同じ縁なら 68000 が先。
//!   CS は CQ の縁の半周期後（74S74）の 20 ns 後に下がり、ACRTC は 40 ns のセットアップを満たす 2CLK の
//!   立上り（T1）でレジスタを読み書きする [P]。ABR の DACK は縁の 15 ns 後（PAL16R8A の tCO の最大）に変わる。
//!   DMA の R/W とデータは、DACK の前に切り替わっているものとする。
//! - ACRTC は、立上りの 40 ns 前の DACK を見る（tDAKS）。DREQ は立上りの 50 ns 後（tDRQD2）、DTACK は
//!   70 ns 後（tDDTZL）、DONE は 50 ns 後（tDND）に変わる。どれも表の値 [D U85 p.314–315]。同期化の
//!   1 段目に入る DTACK は、ACRTC の DTACK と FO の OR（74S32。7 ns）で、FO の間に ACRTC が DTACK を
//!   出したら下がり、FO を戻すと上がる。ACRTC の DTACK と DONE が DACK＝H から戻る時刻（tDDTLH、tDNLZ）は
//!   扱わず、Tn の立上りで戻す（DTACK は FO で切れ、DONE は次のアクセスまでに同期化の FF を抜けるので、
//!   結果は変わらない。host-acrtc-interface.md §7.3）。
//! - ブリッジの FF（74LS175）は 16 MHz の立上りで、10 ns 前の値を取る [P]。DREQ と DTACK は 2 段、DONE は
//!   1 段（DR-016）。判定点の個体と温度のばらつきと、判定点のすぐ近くの縁のメタステーブルは `sync`（DR-088）。
//! - P1A は 16 MHz の立上りで、2 段目の DTACK（その立上りの前の値）を見たら DACKN を戻し、データバスの語と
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
use crate::video::{VIRQ_HBL_EN, VIRQ_VBL_EN, Video, VideoBend};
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
/// ABR（PAL16R8A）の tCO の最大（15 ns）。
const T_ABR: Time = 227;
/// 74S32 の遅れの最大（7 ns）。
const T_S32: Time = 106;
/// CQ の縁から CS↓ まで：C16N の立上り（半周期）で 74S74 に取り、74S32 で AS と OR する（20 ns）[P]。
pub(crate) const T_CS: Time = PERIOD_16M / 2 + 302;
/// tCSS（40 ns）：CS↓ から ACRTC が認識する 2CLK の立上り（T1）まで。
pub(crate) const T_CSS: Time = 605;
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

/// HDL の模型（tests/video_hdl の tb_bridge.v）に渡すブリッジの記録の 1 つ（DR-168）。時刻は core の単位。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BridgeEvent {
    /// ABR が CQ を立てた 16 MHz の縁と T1（2CLK が止まっていれば `None`）。
    Cq { t: Time, t1: Option<Time> },
    /// CQ を戻す縁（AS の戻りを見る縁）と、T1 でレジスタを読み書きするか。
    Release { end: Time, take: bool },
    /// ACRTC が 68000 のアクセスを受けた 2CLK の立上り（T1）と RS、書込みか、値（書いた語か読んだ語）。
    Take {
        e: Time,
        rs: bool,
        write: bool,
        value: u16,
    },
    /// ABR の DACK（FO）が変わった縁。
    Dack { t: Time, on: bool },
    /// P1A が DACKN を出した q0 の縁、向き（ACRTC への書込みか）、書込みの語。
    Start { t: Time, write: bool, data: u16 },
    /// P1A が同期化した DTACK を見た縁（d）、語、DONE。
    Reply { t: Time, data: u16, done: bool },
    /// Fabric の打切りで P1A が DACKN を戻した q0 の縁。
    Abort { t: Time },
    /// ACRTC の DREQ・DTACK（DMA）・DONE のピンが変わった 2CLK の立上りと、その後の値、DMA の読出しの語。
    Pins {
        e: Time,
        dreq: bool,
        dtack: bool,
        done: bool,
        data: u16,
    },
    /// RDY1 が変わった q2 の縁。
    Rdy { t: Time, on: bool },
}

/// ブリッジの記録（DR-168）。取る間は `quiet` の道（`run_quiet` と `can_run_quiet`）を使わない。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BridgeProbe {
    pub events: Vec<BridgeEvent>,
    /// 最後に書いた ACRTC のピン（DREQ、DTACK、DONE）と RDY1。
    pins: (bool, bool, bool),
    rdy1: bool,
}

/// 68000 の ACRTC のアクセス（DR-158）：CQ を待ち、T1 でレジスタを読み書きする。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct CpuAccess {
    /// S4 の縁。ここから偶数の縁ごとに CQ を立てられるかを見る。
    s4: Time,
    /// この縁より前に CQ が立たなければ、68000 はバスエラーで終わる。
    deadline: Time,
    rs: bool,
    /// 書込みの語（読出しは `None`）。
    write: Option<u16>,
    /// CQ を立てた縁と T1（2CLK が止まっていれば `None`）。
    cq: Option<Time>,
    t1: Option<Time>,
    /// T1 でレジスタを読み書きする（AS が先に戻れば ACRTC は CS を見ない）。
    take: bool,
    /// 読み書きを済ませた。読出しの値。
    done: bool,
    read: u16,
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
    /// P1A が DACKN を出している（ABR は次の縁で見る）。
    active: bool,
    /// Fabric が打ち切った。P1A は次の q0 の縁で DACKN を戻す。
    #[serde(default)]
    abort_q0: bool,
    /// ABR（DR-158）：R/W・RS の切替が Fabric（FS）、その 1 縁遅れ（FSD）、ACRTC の DACK（FO）。
    #[serde(default)]
    fs: bool,
    #[serde(default)]
    fsd: bool,
    #[serde(default)]
    fo: bool,
    /// ACRTC の DTACK のピン（最後の 2CLK の立上りの後）。同期化に入る DTACK（`dtack`）は FO と合わせる。
    #[serde(default)]
    acdt: bool,
    /// 68000 のアクセス（CQ か T1 を待つ）と、CQ の区間（立てた縁、戻す縁）。
    #[serde(default)]
    cpu: Option<CpuAccess>,
    #[serde(default)]
    cq: Option<(Time, Time)>,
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
    /// HDL の模型に渡すブリッジの記録（DR-168）。`Some` の間だけ取る。保存には入れない。
    #[serde(skip)]
    pub probe: Option<Box<BridgeProbe>>,
}

/// ACRTC のデータのピン DB0–DB15 を通った語（DR-223。設定は `Video::bend` に置く）。
#[inline(always)]
fn db_route(bend: &mut Option<Box<VideoBend>>, v: u16) -> u16 {
    match bend {
        Some(b) => b.data(v),
        None => v,
    }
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
            abort_q0: false,
            fs: false,
            fsd: false,
            fo: false,
            acdt: false,
            cpu: None,
            cq: None,
            reply: None,
            reply_edge: 0,
            dack_slots: 0,
            video: Video::new(),
            period21: PERIOD_21M,
            dram: vram_dram(),
            vram_read: AccessTime::default(),
            vram_write: AccessTime::default(),
            access_env: DramEnv::default(),
            probe: None,
        }
    }

    /// ブリッジの記録に 1 つ足す（取っていなければ何もしない。DR-168）。
    #[inline]
    fn note(&mut self, ev: BridgeEvent) {
        if let Some(p) = self.probe.as_mut() {
            p.events.push(ev);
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

    /// Fabric がアクセスを打ち切った（時間切れ、STOP）。P1A は次のスロットの頭（q0 の縁）で DACKN を戻し、
    /// ABR はその次の縁で DACK を戻す。
    pub fn abort(&mut self) {
        if self.active {
            self.abort_q0 = true;
        }
    }

    /// 68000 の ACRTC のアクセスを始める（DR-158）。`s4` は S4 の縁、`deadline` までに CQ が立たなければ
    /// 立てない。`write` は書込みの語（バイトの書込みは同じバイトを両方のレーンに並べた語）。
    pub fn cpu_begin(&mut self, s4: Time, deadline: Time, rs: bool, write: Option<u16>) {
        self.cpu = Some(CpuAccess {
            s4,
            deadline,
            rs,
            write,
            cq: None,
            t1: None,
            take: true,
            done: false,
            read: 0,
        });
    }

    /// 68000 のアクセスの CQ を立てた縁と T1（2CLK が止まっていれば `None`）。まだなら `None`。
    pub fn cpu_cq(&self) -> Option<(Time, Option<Time>)> {
        self.cpu.and_then(|c| c.cq.map(|q| (q, c.t1)))
    }

    /// CQ を戻す縁（AS の戻りを見る縁）と、T1 でレジスタを読み書きするか（AS が T1 より先に戻れば、ACRTC は
    /// CS を見ない）。
    pub fn cpu_release(&mut self, end: Time, take: bool) {
        if let Some((a, _)) = self.cq {
            self.cq = Some((a, end));
        }
        if self.probe.is_some() {
            self.note(BridgeEvent::Release { end, take });
        }
        if let Some(c) = &mut self.cpu
            && !c.done
        {
            c.take = take;
            c.done = !take;
        }
    }

    /// T1 の読み書きを済ませたら、読出しの値。
    pub fn cpu_done(&self) -> Option<u16> {
        self.cpu.filter(|c| c.done).map(|c| c.read)
    }

    /// 68000 のアクセスを終える（CQ の区間は残す）。
    pub fn cpu_end(&mut self) {
        self.cpu = None;
    }

    /// `t0` から 1 スロット進める。`starting` は、このスロットで始まる port 1 のアクセス。
    pub fn run_slot(&mut self, t0: Time, starting: Option<&Access>) {
        let end = t0 + SLOT;
        self.reply = None;
        self.reply_edge = 0;
        if let Some(a) = starting {
            self.bus_write = a.dir == Dir::Write;
            self.bus_data = a.data;
        }
        if self.active || starting.is_some() {
            self.dack_slots += 1;
        } else if self.quiet(t0) && self.probe.is_none() {
            self.run_quiet(end);
            return;
        }
        // 16 MHz の 4 つの縁と 2CLK の立上りを時刻の順に。同じ時刻なら 16 MHz の縁を先にする。止まった 2CLK の
        // 次の立上りは `Time::MAX`。縁では、ABR（P1A の前の DACKN を見る）、P1A の順に進める
        for q in 0..4 {
            let f = t0 + q * PERIOD_16M;
            while self.clk.next() < f {
                self.acrtc_edge();
            }
            if self.abr_live() {
                self.abr_edge(f, q);
            }
            // P1A：打切り（ABQ）は q0 の縁で DACKN を戻し、答えない
            if q == 0 && self.abort_q0 {
                self.abort_q0 = false;
                self.active = false;
                self.note(BridgeEvent::Abort { t: f });
            }
            if self.active || !self.calm(f) {
                self.ff_edge(f, q);
            } else if q == 2 {
                // `ff_edge` の落ち着いた道で、P1A が何もしていないとき
                self.rdy1 = self.dreq.level;
            }
            if q == 2
                && let Some(p) = self.probe.as_mut()
                && p.rdy1 != self.rdy1
            {
                p.rdy1 = self.rdy1;
                p.events.push(BridgeEvent::Rdy {
                    t: f,
                    on: self.rdy1,
                });
            }
            // port 1 のアクセスが OP に入る q0 の縁で DACKN を出す（この縁では答えない）
            if q == 0 && starting.is_some() {
                self.active = true;
                self.note(BridgeEvent::Start {
                    t: f,
                    write: self.bus_write,
                    data: self.bus_data,
                });
            }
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

    /// ピンが変わらないスロットか（DR-133）：P1A も ABR も何も出しておらず、68000 のアクセスもなく
    /// （DR-158）、どの段も落ち着き（`calm`）、どの 2CLK でも DACK＝H に見え（tDAKS）、ACRTC は表示だけか
    /// DMA を設定しておらず（`dma_inert`）、DTACK のピンも出ておらず、DREQ・DTACK・DONE の線が出力と
    /// 同じ。このスロットでは、16 MHz の縁は RDY1 を取るだけで、2CLK は ACRTC と出力段を進めるだけになる。
    #[inline(always)]
    fn quiet(&self, t0: Time) -> bool {
        self.calm(t0)
            && !(self.fs | self.fsd | self.fo)
            && self.cpu.is_none()
            && !self.dack.level
            && t0 >= self.dack.at.saturating_add(T_DAKS)
            && (self.acrtc.display_only() || self.acrtc.dma_inert())
            && !self.dtack.level
            && !self.acdt
            && !self.done.level
            && self.dreq.level == self.acrtc.dreq()
    }

    /// 次のスロットが `quiet` か（P1A も何もしていない）。68000 も Fabric も触れなければ、この後のスロットも
    /// `quiet` のまま（どの条件も、時刻が進むと成り立ち続けるか、ホストか P1A でしか変わらない。DR-136）。
    #[inline]
    pub fn can_run_quiet(&self) -> bool {
        !self.active && self.probe.is_none() && self.quiet(self.now)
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
        if p > 0 && self.clk.next().saturating_add(32 * p) < end && self.acrtc.display_only() {
            self.acrtc.set_dack(false, self.bus_write, self.bus_data);
            if self.dram.tracking() {
                self.run_display_to::<true>(end);
            } else {
                self.run_display_to::<false>(end);
            }
            self.rdy1 = self.dreq.level;
            self.now = end;
        } else {
            self.run_quiet(end);
        }
    }

    /// `run_quiet` の表示だけの道（`end` までに 2CLK が 33 以上あるとき。短いと区間を求める手間が勝つ）。
    /// 何も読まない 2CLK の区間（`Hd63484::plain_span`）は、出力段と合わせてまとめて進める（DR-137）。
    /// 読む区間は 1 つずつ進め、その間は区間を求め直さない。`TRACK` は VRAM の保持を追跡している（Bend モード）か：
    /// 読む 2CLK で行を活性化する（読まない 2CLK はどの行も活性化しない）。
    #[inline(never)]
    fn run_display_to<const TRACK: bool>(&mut self, end: Time) {
        let p = self.clk.period();
        while self.clk.next() < end {
            let next = self.clk.next();
            match self.acrtc.plain_span() {
                Some((m, true)) if m >= 2 && self.video.can_run_plain() => {
                    let n = m.min(((end - 1 - next) / p + 1).min(0xFFFF) as u16);
                    if n >= 2 {
                        let out = self.acrtc.run_plain(n);
                        self.video.run_plain(&self.acrtc, n, out, next);
                        self.clk.set_next(next + Time::from(n) * p);
                        continue;
                    }
                }
                Some((m, false)) if m >= 2 => {
                    for _ in 0..m {
                        let Some(e) = self.clk.take_before(end) else {
                            return;
                        };
                        self.display_edge::<TRACK>(e);
                    }
                    continue;
                }
                _ => {}
            }
            let e = self.clk.take_before(end).unwrap_or(next);
            self.display_edge::<TRACK>(e);
        }
    }

    /// 表示だけの 2CLK（時刻 `e`）を 1 つ進める。`TRACK` なら、出力段が読む前に行を活性化する（`tick_tracked` と
    /// 同じ順。表示だけなら描画の読み書きはない）。
    #[inline(always)]
    fn display_edge<const TRACK: bool>(&mut self, e: Time) {
        self.acrtc.tick_display_only();
        if TRACK {
            let o = self.acrtc.display_out();
            vclock::track_display(&mut self.dram, &mut self.vram.0, &o, e);
        }
        self.video
            .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
    }

    /// 映像の割込み（`Video::irq` と ACRTC の IRQ）が立った 2CLK の時刻（立っているもののうち早い方。OI-146）。
    pub fn irq_rise_at(&self) -> Time {
        let v = &self.video;
        let a = if self.acrtc.irq() {
            v.acrtc_irq_at
        } else {
            Time::MAX
        };
        if v.irq() { a.min(v.pending_at) } else { a }
    }

    /// 映像の割込みの要求（`Video::irq`）が、終わりがこの時刻以下のスロットを進めても変わらない時刻（DR-136）。
    /// 保留があれば CPU が消すまで変わらない。許可がなければ立たない。表示が止まっていれば、HBlank が 1 になった
    /// 後は立たない。そうでなければ、次に HBlank か VBlank が立ちうる 2CLK（`Hd63484::ticks_to_blank_edge`）の時刻。
    pub fn video_irq_stable_until(&self) -> Time {
        let v = &self.video;
        if v.pending != 0 || v.irq_ctrl & (VIRQ_HBL_EN | VIRQ_VBL_EN) == 0 {
            return Time::MAX;
        }
        if !self.acrtc.display_running() {
            return if v.blank_levels().1 {
                Time::MAX
            } else {
                self.now
            };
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

    /// 時刻 `cut` までに変わった LINE（74LS163。ラインの 2CLK 1 で変わる）。基板はスロットの切れ目まで
    /// 進めてあり、`cut` の後の 2CLK は多くて 1 つなので、それが 2CLK 1 なら、変わる前の値 `before` を返す。
    pub fn line_at(&self, cut: Time, before: u16) -> u16 {
        let changed_at = |p| self.clk.next().saturating_sub(p);
        match self.period_2clk() {
            Some(p)
                if self.acrtc.display_running()
                    && self.acrtc.beam().0 == 1
                    && changed_at(p) > cut =>
            {
                before
            }
            _ => self.video.raster,
        }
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
        if self.acrtc.display_only() {
            if self.dram.tracking() {
                while let Some(e) = self.clk.take_before(end) {
                    self.display_edge::<true>(e);
                }
            } else {
                while let Some(e) = self.clk.take_before(end) {
                    self.display_edge::<false>(e);
                }
            }
        } else if self.dram.tracking() || self.vram_read.bits() | self.vram_write.bits() != 0 {
            while let Some(e) = self.clk.take_before(end) {
                self.tick_tracked(e);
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

    /// ABR が縁ごとに進める状態があるか：P1A の DACKN、FS・FSD・FO、CQ を待つ 68000 のアクセス。
    #[inline]
    fn abr_live(&self) -> bool {
        self.active || self.fs || self.fsd || self.fo || self.cpu.is_some_and(|c| c.cq.is_none())
    }

    /// CQ が縁 `e` の後に出ているか。
    fn cq_on(&self, e: Time) -> bool {
        self.cq.is_some_and(|(a, b)| a <= e && e < b)
    }

    /// 16 MHz の立上り：ABR（tools/video/pal/video.pal。DR-158）。P1A の DACKN（`active`）は、この縁の前の値。
    fn abr_edge(&mut self, t: Time, q: Time) {
        let cq_old = t.checked_sub(PERIOD_16M).is_some_and(|e| self.cq_on(e));
        // CQ：偶数の縁で、68000 が要求していて（S4 から）、FS も FSD も出ていなければ立てる
        if q.is_multiple_of(2)
            && !(self.fs || self.fsd)
            && let Some(c) = self.cpu
            && c.cq.is_none()
            && c.s4 <= t
            && t < c.deadline
        {
            let t1 = self.edge_at_or_after(t + T_CS + T_CSS);
            self.cpu = Some(CpuAccess {
                cq: Some(t),
                t1,
                ..c
            });
            self.cq = Some((t, Time::MAX));
            self.note(BridgeEvent::Cq { t, t1 });
        }
        let cq_new = self.cq_on(t);
        let dkf = self.active;
        let fs = (dkf && (self.fs || !(cq_old || cq_new))) || (self.fs && self.fo);
        let fo = dkf && self.fs && self.fsd;
        if fo != self.fo {
            self.note(BridgeEvent::Dack { t, on: fo });
            self.dack.set(fo, t + T_ABR);
            if !fo && self.dtack.set(false, t + T_ABR + T_S32) {
                // 同期化に入る DTACK（74S32）は FO を戻すと上がる
                self.busy_until = self.busy_until.max(t + T_ABR + T_S32 + SETTLE);
                self.calm_from = CalmHint::default();
            }
        }
        self.fsd = self.fs;
        self.fs = fs;
        self.fo = fo;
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
                db_route(&mut self.video.bend, self.acrtc.dma_data())
            };
            self.reply = Some((v, done));
            self.reply_edge = q as u8;
            self.note(BridgeEvent::Reply { t, data: v, done });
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

    /// 2CLK の立上り：ACRTC を 1 周期進める。68000 のアクセスの T1 なら、先にレジスタを読み書きする。
    fn acrtc_edge(&mut self) {
        let Some(e) = self.clk.take_before(Time::MAX) else {
            return;
        };
        if let Some(c) = &mut self.cpu
            && c.take
            && !c.done
            && c.t1.is_some_and(|t1| t1 <= e)
        {
            match c.write {
                Some(v) => self.acrtc.write(c.rs, db_route(&mut self.video.bend, v)),
                None => c.read = db_route(&mut self.video.bend, self.acrtc.read(c.rs)),
            }
            c.done = true;
            let ev = BridgeEvent::Take {
                e,
                rs: c.rs,
                write: c.write.is_some(),
                value: c.write.unwrap_or(c.read),
            };
            self.note(ev);
        }
        let dack = self.dack.value(e.saturating_sub(T_DAKS));
        let data = if dack && self.bus_write {
            db_route(&mut self.video.bend, self.bus_data)
        } else {
            self.bus_data
        };
        self.acrtc.set_dack(dack, self.bus_write, data);
        if self.dram.tracking() || self.vram_read.bits() | self.vram_write.bits() != 0 {
            self.tick_tracked(e);
        } else {
            self.acrtc.tick(&mut self.vram);
        }
        self.video
            .tick(&self.acrtc, &self.vram, &mut self.vram_read, e);
        // 同期化に入る DTACK は、FO の間に ACRTC が DTACK を出したら下がる（前のアクセスの残りは見ない）
        let acdt = self.acrtc.dma_dtack();
        let rose = acdt && !self.acdt;
        self.acdt = acdt;
        if let Some(p) = self.probe.as_mut() {
            let pins = (self.acrtc.dreq(), acdt, self.acrtc.done());
            if pins != p.pins {
                p.pins = pins;
                p.events.push(BridgeEvent::Pins {
                    e,
                    dreq: pins.0,
                    dtack: pins.1,
                    done: pins.2,
                    data: self.acrtc.dma_data(),
                });
            }
        }
        let changed = self.dreq.set(self.acrtc.dreq(), e + T_DRQD)
            | (rose && self.fo && self.dtack.set(true, e + T_DDTZL + T_S32))
            | self.done.set(self.acrtc.done(), e + T_DND);
        if changed {
            self.busy_until = e + T_DDTZL + T_S32 + SETTLE;
            self.calm_from = CalmHint::default();
        }
    }

    /// VRAM の保持を追跡しているか、アクセス時間が足りないときの 2CLK：描画の読み書き、リフレッシュ、表示の
    /// 読出しの順に行を活性化する（表示の語は出力段が読む前に）。描画の読み書きは間に合わない bit を崩す。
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
        vclock::track_display(&mut self.dram, &mut self.vram.0, &o, e);
    }
}
