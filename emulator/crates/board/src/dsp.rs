//! DSP のアダプタ：TMS32010 と、port 3・4 の FIFO、外部プログラム RAM、DSP bridge のつなぎ。
//!
//! DR-017、DR-029、DR-035、台帳 TMS32010.md §2.1・§2.2、仕様書 §05・§07。
//!
//! 模型：
//! - DSP は命令サイクル（CLKOUT、200 ns。core 層の `PERIOD_DSP`）で進める。ベンド点のジャンパで外部
//!   クロックに替えられる（DR-035。`set_input_period`）。
//! - CTRL.RESET は CLKOUT ごとに 1 段の FF（DRS の RS1）に取り、RS と PRGBUS はその前の CLKOUT で取った値で
//!   進める（DR-171。dspboard.md §04 の DRS と同じ）。RS1＝1 で RS を Low にし、それを 1 つ目と数えて 8 つ目の
//!   CLKOUT で PRGBUS を 1 にする。RS1＝0 になると、PRGBUS を下げてから次の CLKOUT で RS を解く。RS の Low は
//!   5 サイクル以上（tw(R)）にする（DR-029 (1)）。電源投入時は RESET＝1、RS1＝1 [P]。
//! - 68000 からプログラム RAM（0x280000〜）を読み書きできるのは PRGBUS＝1 の間だけ。ほかはバスエラー
//!   （`prog_read`・`prog_write` が `None`・`false` を返す）。
//! - I/O（台帳 §2.2）：IN 0 は入力 FIFO（port 3）から 1 語取り出す。空なら前の値を返して UNDERRUN。
//!   OUT 1 は出力 FIFO（port 4）へ 1 語入れる。満杯なら捨てて OVERRUN（DR-017 (2)）。IN 2 は状態、
//!   IN 3 はメールボックス（読むとコマンド到着を下げる）、OUT 2 は応答（68000 への要求を上げる）。
//!   ほかのポートの IN は何も駆動しないので、データバスに残っている前の値を読む [P][V]（DR-171）。OUT は捨てる。
//! - プログラム RAM の /WE は 8〜4095 番地だけ（DR-029 (2)）。TBLW で 0〜7 番地に書くと OUT と同じに
//!   なる。回数を `io.port_tblw` に数える（エミュレータの警告）。
//! - BIO は CTRL.BIOSEL で選んだ条件を、CLKOUT で 1 段の FF に取ってから入れる [P]（DR-029 (3)）。
//! - 音声クロックの拍はラッチに取る（DR-049）。拍の立上りで 1 にし、DSP が IN 2 を読むと 0 にする。
//!   読んだ値の `STATUS_TICK` に、消す前の値が出る。RS が Low の間は 0。回路（DSY）は TRIGGER 3 を CLKOUT の
//!   立上り（命令サイクルの中ほど）で 2 段に取るので、時刻 t の CLKOUT の頭で取り込むのは t − tc/2 までの拍
//!   （DR-171）。TRIGGER 3 の High が CLKOUT の周期より短いと、回路は拍を落とすことがある [V]。
//! - INT はコマンド到着の間 Low [P]。IN 3 の次のサイクルから上がる（回路の DSY が IN 3 の間は出さない）。
//! - 状態ポートのビットと、CPU から見た bridge のレジスタの番地とビットは仕様にない。ここでは
//!   `STATUS_*` の配置を仮に置く [P]（OI-053）。
//! - スロットの中の DSP のサイクルは、そのスロットの Fabric のアクセスより前に済ませる（`audio` と
//!   同じ）[P]。
//! - プログラム RAM の読出しの間に合わなさ（仕様書 §11 のベンド点「DSPの速さ」、DR-066、DR-083）：番地
//!   からデータまでに使える時間は tc − td1 − tsu − 切替＝tc − 120 ns（台帳 §3.2。20 MHz で 80 ns）。
//!   HM6168H-55 の tAA は最大 55 ns で、チップ（4 bit ずつ）ごとの速さは `access` の倍率（個体と温度）。
//!   CLKIN を上げて間に合わなくなったチップの bit は、データバスに前に乗っていた値（前に読んだ語、TBLR の
//!   語、IN・OUT・TBLW のデータ）のまま取り込まれる [P][V]。命令のフェッチと TBLR の両方に効く。
//!   基板の発振器（20 MHz）では起きない。
//! - 試験の記録（`trace`。DR-176）：`Some` の間は、CLKOUT ごとにサイクルの種類、バスの動き、ピンを残す（RESET の
//!   間もまとめずに 1 つずつ進める）。状態ではないので保存しない。

use crate::access::{AccessTime, Path};
use crate::audio::AudioClock;
use crate::dram::DramEnv;
use crate::fifo::Fifo;
use fc85_chips::tms32010::{self, Cycle, Tms32010};
use fc85_core::time::{Clock, PERIOD_DSP, Time};
use serde::{Deserialize, Serialize};

/// プログラム RAM の語数（4K×16）。
pub const PROG_WORDS: usize = 4096;
/// RS を Low にした CLKOUT を 1 つ目と数えて、PRGBUS を出す CLKOUT（台帳 §2.1 の 2.）。
pub const PRGBUS_DELAY: u8 = 8;
/// RS を解いてよい数（RS の Low を 5 サイクル以上にする。tw(R)、DR-171）。
const RS_MIN: u8 = 4;

fn yes() -> bool {
    true
}

/// IN 2 の状態のビット [P]（OI-053）。
pub const STATUS_INPUT_READY: u16 = 0x0001;
pub const STATUS_OUTPUT_SPACE: u16 = 0x0002;
pub const STATUS_COMMAND: u16 = 0x0004;
pub const STATUS_RESPONSE: u16 = 0x0008;
pub const STATUS_UNDERRUN: u16 = 0x0010;
pub const STATUS_OVERRUN: u16 = 0x0020;
/// 拍のラッチ（DR-049）。IN 2 を読むと 0 になる。bit 15〜7 は 0（DR-171。語数は DSP の時計で正しく読めないので
/// 置かない）。
pub const STATUS_TICK: u16 = 0x0040;

/// BIO の発生源（CTRL.BIOSEL[1:0]。DR-029 (3)）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum BioSel {
    /// 入力 FIFO が空でない（既定）。
    #[default]
    InputReady,
    /// 出力 FIFO に空きがある。
    OutputSpace,
    /// メールボックスに着信。
    Mailbox,
    /// 音声クロックの拍のラッチ（DR-049）。
    AudioTick,
}

/// DSP bridge の CTRL。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct DspCtrl {
    pub reset: bool,
    pub bio: BioSel,
}

impl Default for DspCtrl {
    fn default() -> Self {
        Self {
            reset: true,
            bio: BioSel::InputReady,
        }
    }
}

/// アダプタのラッチと記録。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DspIo {
    /// 68000 → DSP のメールボックス（IN 3）。
    pub mailbox: u16,
    /// コマンド到着（INT）。
    pub command: bool,
    /// DSP → 68000 の応答（OUT 2）。
    pub response: u16,
    /// 応答あり（68000 への要求）。
    pub responded: bool,
    /// UNDERRUN・OVERRUN（STATUS、W1C）。
    pub underrun: bool,
    pub overrun: bool,
    pub underruns: u64,
    pub overruns: u64,
    /// TBLW で 0〜7 番地に書いた回数（OUT と同じになる。DR-029 (2)）。
    pub port_tblw: u64,
    /// 拍のラッチ（DR-049）。
    pub tick: bool,
}

/// 試験の記録の、1 つのバスの動き（DR-176）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BusOp {
    /// プログラム RAM の読出し（命令のフェッチ、分岐の 2 語目、TBLR）。値は取り込んだ語。
    Read { addr: u16, data: u16 },
    /// TBLW（0〜7 番地はポートの書込みになる）。
    Write { addr: u16, data: u16 },
    /// IN。値は読んだ語。
    In { port: u8, data: u16 },
    /// OUT。
    Out { port: u8, data: u16 },
}

/// 試験の記録の、CLKOUT 1 つ（DR-176）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DspCycle {
    /// CLKOUT の頭（命令サイクルの始め）の時刻。
    pub t: Time,
    pub cycle: Cycle,
    /// このサイクルのバスの動き（順に。多くて 2 つ）。
    pub ops: [Option<BusOp>; 2],
    /// このサイクルの RS（Low）、PRGBUS、INT（Low）、BIO（Low）。
    pub rs_low: bool,
    pub prgbus: bool,
    pub int_low: bool,
    pub bio_low: bool,
    /// BIO の FF に取った条件（CTRL.BIOSEL）。
    pub bio_sel: BioSel,
    /// サイクルの頭の IN 2 の状態の bit（`STATUS_*`。拍のラッチは取り込んだ後）。
    pub status: u16,
}

/// 試験の記録（DR-176）。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DspTrace {
    pub cycles: Vec<DspCycle>,
    /// CLKOUT で見えた音声クロックの拍の時刻（順に）。
    pub beats: Vec<Time>,
}

/// 68000 から見た状態（STATUS）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DspStatus {
    pub prgbus: bool,
    pub input_ready: bool,
    pub output_space: bool,
    pub command: bool,
    pub response: bool,
    pub underrun: bool,
    pub overrun: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct DspPort {
    pub dsp: Tms32010,
    pub prog: Vec<u16>,
    pub io: DspIo,
    clk: Clock,
    ctrl: DspCtrl,
    /// RS を Low にしているか。
    rs_low: bool,
    /// RS を Low にしてからの CLKOUT の数（0〜7。回路の DRS の C2–C0）。
    reset_cycles: u8,
    /// 前の CLKOUT で取った CTRL.RESET（回路の DRS の RS1。DR-171）。
    #[serde(default = "yes")]
    rs1: bool,
    prgbus: bool,
    /// BIO の同期化の FF（true で BIO が Low）。
    bio_ff: bool,
    /// ラッチに取り込んだ最後の拍の時刻。
    tick_seen: Option<Time>,
    /// DSP のサイクルの数（RESET の間も数える）。
    pub cycles: u64,
    /// DSP のデータバスに残っている前の値（間に合わない bit はこの値になる）。
    #[serde(default)]
    data_bus: u16,
    /// 間に合わずに前の値の混じった語を取り込んだ読出しの数。
    #[serde(default)]
    pub late_fetches: u64,
    /// プログラム RAM の読出しの間に合わない bit（命令サイクルと、個体と温度で決める。DR-083）。
    #[serde(default)]
    prog_time: AccessTime,
    /// プログラム RAM の個体と温度（DR-072 の `dram unit`・`dram temp` と同じ値。通常モードは個体 0・25 °C）。
    #[serde(default)]
    env: DramEnv,
    /// 試験の記録（DR-176）。既定は `None`。
    #[serde(skip)]
    pub trace: Option<DspTrace>,
}

impl Default for DspPort {
    fn default() -> Self {
        Self::new()
    }
}

impl DspPort {
    /// 電源投入時。RESET＝1、プログラム RAM の中身は 0 [V]。
    pub fn new() -> Self {
        Self {
            dsp: Tms32010::new(),
            prog: vec![0; PROG_WORDS],
            io: DspIo::default(),
            clk: Clock::new(PERIOD_DSP, 0),
            ctrl: DspCtrl::default(),
            rs_low: false,
            reset_cycles: 0,
            rs1: true,
            prgbus: false,
            bio_ff: false,
            tick_seen: None,
            cycles: 0,
            data_bus: 0,
            late_fetches: 0,
            prog_time: AccessTime::default(),
            env: DramEnv::default(),
            trace: None,
        }
    }

    pub fn ctrl(&self) -> DspCtrl {
        self.ctrl
    }

    /// CTRL の書込み。RS と PRGBUS は次の CLKOUT から変わる。
    pub fn set_ctrl(&mut self, ctrl: DspCtrl) {
        self.ctrl = ctrl;
    }

    /// CLKIN の 4 倍の周期（既定は 20 MHz の 4 倍＝200 ns）。プログラム RAM の読出しの間に合わない bit も
    /// 決め直す（DR-083）。
    pub fn set_input_period(&mut self, period: Time) {
        self.clk.set_period(period);
        self.prog_time.set(Path::Prog, period, self.env);
    }

    /// プログラム RAM の個体と温度（DR-083）。
    pub fn set_access_env(&mut self, env: DramEnv) {
        self.env = env;
        self.prog_time.set(Path::Prog, self.clk.period(), env);
    }

    /// プログラム RAM の読出しの間に合わなさ（DR-083）。
    pub fn prog_time(&self) -> &AccessTime {
        &self.prog_time
    }

    pub fn status(&self, input: &Fifo, output: &Fifo) -> DspStatus {
        DspStatus {
            prgbus: self.prgbus,
            input_ready: !input.is_empty(),
            output_space: output.ir(),
            command: self.io.command,
            response: self.io.responded,
            underrun: self.io.underrun,
            overrun: self.io.overrun,
        }
    }

    /// STATUS の UNDERRUN・OVERRUN を消す（W1C）。
    pub fn clear_flags(&mut self, underrun: bool, overrun: bool) {
        self.io.underrun &= !underrun;
        self.io.overrun &= !overrun;
    }

    /// 68000 がメールボックスに書く（コマンド到着）。
    pub fn write_mailbox(&mut self, v: u16) {
        self.io.mailbox = v;
        self.io.command = true;
    }

    /// 68000 が応答を読む（要求を下げる）。
    pub fn read_response(&mut self) -> u16 {
        self.io.responded = false;
        self.io.response
    }

    /// 68000 への要求（応答あり）。割込みのレベルは段階 3 で決める。
    pub fn irq(&self) -> bool {
        self.io.responded
    }

    /// 68000 からプログラム RAM を読む（語の番号）。PRGBUS＝0 ならバスエラーで `None`。
    pub fn prog_read(&self, word: u16) -> Option<u16> {
        self.prgbus
            .then(|| self.prog[usize::from(word) % PROG_WORDS])
    }

    /// 68000 からプログラム RAM に書く。PRGBUS＝0 ならバスエラーで `false`。
    pub fn prog_write(&mut self, word: u16, v: u16) -> bool {
        if self.prgbus {
            self.prog[usize::from(word) % PROG_WORDS] = v;
        }
        self.prgbus
    }

    /// RESET の間で、RS が Low になり PRGBUS が 1 になった後か（PRGBUS が 1 なら RS は Low で数は 7）。この間
    /// DSP は何もせず、ピンも変わらない（`run` は `run_idle` の道）。
    #[inline]
    pub fn idling(&self) -> bool {
        self.ctrl.reset && self.rs1 && self.prgbus && self.trace.is_none()
    }

    /// 何スロット分でも 1 回の `run` で進めてよいか（DR-136）：`idling` か、RESET でない（`idling` に変わら
    /// ない）。`run` は CLKOUT ごとに進めるので、その間に拍がなく、FIFO とメールボックスに外から触れなければ、
    /// スロットごとに呼んだのと同じ状態になる。
    #[inline]
    pub fn can_run_ahead(&self) -> bool {
        self.idling() || !self.ctrl.reset
    }

    /// `idling` の間の、`end` より前の CLKOUT をまとめて進める。CLKOUT ごとに進めたのと同じ状態になる。
    /// 何スロット分でもよい（DR-134）：その間、音声クロックの最後の拍が `beat` のままで、入力・出力の FIFO と
    /// メールボックスも変わらなければ、スロットごとに `run` を呼んだのと同じ状態になる（拍のラッチは、拍の
    /// 後の CLKOUT で取り、BIO の FF は最後の CLKOUT の条件）。
    #[inline]
    pub fn run_idle(&mut self, end: Time, beat: Option<Time>, input: &Fifo, output: &Fifo) {
        let next = self.clk.next();
        if next >= end {
            return;
        }
        let p = self.clk.period();
        // スロット（250 ns）の中の CLKOUT（200 ns）は 1 つか 2 つ。割り算は WebAssembly では重いので避ける
        let k = match end - next {
            d if d <= p => 1,
            d if d <= 2 * p => 2,
            _ => (end - 1 - next) / p + 1,
        };
        let last = next + (k - 1) * p;
        self.cycles += k;
        self.dsp.set_int(!self.io.command);
        if let Some(b) = beat
            && b + p / 2 <= last
        {
            self.tick_seen = Some(b);
        }
        self.io.tick = false;
        self.bio_ff = self.bio_input(input, output);
        self.clk.set_next(next + k * p);
    }

    /// `end` より前の CLKOUT を進める。
    pub fn run(&mut self, end: Time, input: &mut Fifo, output: &mut Fifo, audio: &AudioClock) {
        if self.idling() {
            self.run_idle(end, audio.beat_at(), input, output);
            return;
        }
        while let Some(t) = self.clk.take_before(end) {
            self.clkout(t, input, output, audio);
        }
    }

    /// `run` と同じに `end` より前の CLKOUT を進めるが、入力・出力の FIFO を変えうる CLKOUT
    /// （`may_touch_fifo`）の手前で止まる（DR-139）。次の CLKOUT の時刻を返す（止まらなければ `end` 以上）。
    /// RESET の間（`idling`）は呼ばない。
    pub fn run_until_fifo(
        &mut self,
        end: Time,
        input: &mut Fifo,
        output: &mut Fifo,
        audio: &AudioClock,
    ) -> Time {
        debug_assert!(!self.idling());
        // プログラム RAM の読出しに間に合わない bit があれば（Bend）、命令の語が変わりうるので進めない
        if self.prog_time.bits() != 0 {
            return self.clk.next();
        }
        while !self.may_touch_fifo()
            && let Some(t) = self.clk.take_before(end)
        {
            self.clkout(t, input, output, audio);
        }
        self.clk.next()
    }

    /// 次の CLKOUT で、入力・出力の FIFO を変えうるか（DR-139）：入力のポート 0 の IN、出力のポート 1 の
    /// OUT、0〜7 番地でポートに重なりうる TBLW を始めうるか、TBLR・TBLW の読み書きが残っている（命令の
    /// 途中だけ）。割込みを受け付ける CLKOUT でも命令の語で決める（控えめ）。プログラム RAM の読出しは
    /// 間に合う（Bend でない）とする。
    #[inline]
    fn may_touch_fifo(&self) -> bool {
        match self.dsp.fetch_at() {
            Some(pc) => matches!(
                self.prog[usize::from(pc) % PROG_WORDS] >> 8,
                0x40 | 0x49 | 0x7D
            ),
            None => self.dsp.table_pending(),
        }
    }

    /// CLKOUT の 1 周期（時刻 `t`）。
    #[inline(always)]
    fn clkout(&mut self, t: Time, input: &mut Fifo, output: &mut Fifo, audio: &AudioClock) {
        self.cycles += 1;
        self.pins();
        // 拍は 1 つ前の CLKOUT の立上り（t − tc/2）までのものを取る（DSY の TKS・TKP・TICK。DR-171）
        if let Some(b) = audio.beat_at()
            && b + self.clk.period() / 2 <= t
            && self.tick_seen != Some(b)
        {
            self.tick_seen = Some(b);
            self.io.tick = true;
        }
        if self.rs_low {
            self.io.tick = false;
        }
        self.bio_ff = self.bio_input(input, output);
        let tracing = self.trace.is_some();
        let int_low = self.io.command;
        let mut bus = Bus {
            prog: &mut self.prog,
            time: &mut self.prog_time,
            data_bus: &mut self.data_bus,
            late_fetches: &mut self.late_fetches,
            input,
            output,
            io: &mut self.io,
            bio_low: self.bio_ff,
            ops: tracing.then_some([None; 2]),
        };
        let status = if tracing { bus.status() } else { 0 };
        let cycle = self.dsp.tick(&mut bus);
        if let Some(ops) = bus.ops {
            let c = DspCycle {
                t,
                cycle,
                ops,
                rs_low: self.rs_low,
                prgbus: self.prgbus,
                int_low,
                bio_low: self.bio_ff,
                bio_sel: self.ctrl.bio,
                status,
            };
            self.note(c, audio.beat_at());
        }
    }

    /// 試験の記録に CLKOUT 1 つを足す（DR-176）。
    #[cold]
    fn note(&mut self, c: DspCycle, beat: Option<Time>) {
        let tr = self.trace.as_mut().unwrap();
        tr.cycles.push(c);
        if let Some(b) = beat
            && tr.beats.last() != Some(&b)
        {
            tr.beats.push(b);
        }
    }

    /// BIO の FF に取る条件（CTRL.BIOSEL）。
    #[inline]
    fn bio_input(&self, input: &Fifo, output: &Fifo) -> bool {
        match self.ctrl.bio {
            BioSel::InputReady => !input.is_empty(),
            BioSel::OutputSpace => output.ir(),
            BioSel::Mailbox => self.io.command,
            BioSel::AudioTick => self.io.tick,
        }
    }

    /// CLKOUT ごとの RS・PRGBUS・INT。RS・PRGBUS・数は回路の DRS（dspboard.md §04）と同じ式で、どれも前の値
    /// から決める。
    fn pins(&mut self) {
        let rs1 = self.rs1;
        self.rs1 = self.ctrl.reset;
        let (low, prg, c) = (self.rs_low, self.prgbus, self.reset_cycles);
        self.prgbus = rs1 && low && c >= PRGBUS_DELAY - 2;
        if low {
            self.reset_cycles = (c + 1).min(PRGBUS_DELAY - 1);
        } else if rs1 {
            self.reset_cycles = 0;
        }
        let new_low = rs1 || (low && (prg || c < RS_MIN));
        if new_low != low {
            self.rs_low = new_low;
            self.dsp.set_rs(new_low);
        }
        self.dsp.set_int(!self.io.command);
    }
}

struct Bus<'a> {
    prog: &'a mut [u16],
    /// プログラム RAM の読出しの間に合わない bit。
    time: &'a mut AccessTime,
    data_bus: &'a mut u16,
    late_fetches: &'a mut u64,
    input: &'a mut Fifo,
    output: &'a mut Fifo,
    io: &'a mut DspIo,
    bio_low: bool,
    /// 試験の記録（DR-176）：このサイクルのバスの動き。
    ops: Option<[Option<BusOp>; 2]>,
}

impl Bus<'_> {
    #[inline(always)]
    fn record(&mut self, op: BusOp) {
        if let Some(ops) = &mut self.ops {
            let slot = if ops[0].is_none() { 0 } else { 1 };
            ops[slot] = Some(op);
        }
    }

    fn status(&self) -> u16 {
        let mut s = 0;
        for (on, bit) in [
            (!self.input.is_empty(), STATUS_INPUT_READY),
            (self.output.ir(), STATUS_OUTPUT_SPACE),
            (self.io.command, STATUS_COMMAND),
            (self.io.responded, STATUS_RESPONSE),
            (self.io.underrun, STATUS_UNDERRUN),
            (self.io.overrun, STATUS_OVERRUN),
            (self.io.tick, STATUS_TICK),
        ] {
            if on {
                s |= bit;
            }
        }
        s
    }
}

impl tms32010::Bus for Bus<'_> {
    fn read_program(&mut self, addr: u16) -> u16 {
        let v = self.prog[usize::from(addr) % PROG_WORDS];
        let bus = &*self.data_bus;
        let got = self.time.read(v, || *bus);
        if got != v {
            *self.late_fetches += 1;
        }
        // 取り込んだ後、線は RAM の値に落ち着く
        *self.data_bus = v;
        self.record(BusOp::Read { addr, data: got });
        got
    }

    fn write_program(&mut self, addr: u16, data: u16) {
        // DSP がデータバスに出した値が残る（DR-083）
        *self.data_bus = data;
        let a = addr & 0x0FFF;
        self.record(BusOp::Write { addr: a, data });
        if a < 8 {
            self.io.port_tblw += 1;
            self.port_write(a as u8, data);
        } else {
            self.prog[usize::from(a)] = data;
        }
    }

    fn port_in(&mut self, port: u8) -> u16 {
        let v = self.port_value(port);
        // 周辺がデータバスに出した値が残る（DR-083）
        *self.data_bus = v;
        self.record(BusOp::In { port, data: v });
        v
    }

    fn port_out(&mut self, port: u8, data: u16) {
        *self.data_bus = data;
        self.record(BusOp::Out { port, data });
        self.port_write(port, data);
    }

    fn bio_low(&mut self) -> bool {
        self.bio_low
    }
}

impl Bus<'_> {
    /// IN のポートの値。
    fn port_value(&mut self, port: u8) -> u16 {
        match port {
            0 => {
                if self.input.is_empty() {
                    self.io.underrun = true;
                    self.io.underruns += 1;
                }
                self.input.shift_out()
            }
            2 => {
                let s = self.status();
                self.io.tick = false;
                s
            }
            3 => {
                self.io.command = false;
                self.io.mailbox
            }
            // 何も駆動しない：データバスに残っている前の値（DR-171）
            _ => *self.data_bus,
        }
    }

    /// OUT のポートへの書込み。
    fn port_write(&mut self, port: u8, data: u16) {
        match port {
            1 => {
                if !self.output.shift_in(data) {
                    self.io.overrun = true;
                    self.io.overruns += 1;
                }
            }
            2 => {
                self.io.response = data;
                self.io.responded = true;
            }
            _ => {}
        }
    }
}
