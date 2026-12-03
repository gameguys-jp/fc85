//! B 基板の ADPCM・本体 DAC・音声クロックの部（docs/spec/bports.md §05）の HDL の模型（tests/bports_hdl の aboard）に渡す
//! 記録（DR-174）。
//!
//! 環境変数 FC85_BPORTS_TRACE にフォルダを与えると、筋書きごとに `<名前>.acpu`・`<名前>.afab`・`<名前>.ast`・
//! `<名前>.avck` を書く（`py tests/bports_hdl/run.py --part audio` が使う。FC85_BPORTS_QUICK を付けると短くする）。
//! 与えなければ、短く回して記録の作り方（筋書きが調べたいことを含むこと）だけを確かめる。
//!
//! 筋書きは、Staging RAM を乱数で埋め、Data Fabric のチャネル 0 で port 0 → 5（ADPCM の FIFO）、チャネル 1 で port 0 → 2
//! （本体 DAC の FIFO。FORMAT 2 と XOR で上位 byte も変える）を、ときどき少しずつ動かしながら、68000 の代わりに ADPCM の窓
//! （CTRL・STATUS・DAC_CTRL・DAC_STATUS・DAC_DATA の読み書き、外れた番地とバイト）と AUDIO_N を乱数で叩く。合間に
//! PORT_RESET（port 5 は ADPCM の RESET の間、port 2 は DIRECT の間、チャネルが止まっているとき）と RESET 命令（RESET の
//! 間で DIRECT でないとき）を混ぜる。2 本目は、MSM5205 の XT と音声クロックの入力をジャンパで外部のクロックにする。
//!
//! 状態はスロットごとに見る（基板を 1 スロットずつ進める）。バスサイクルの中で進んだスロットは見られないので、`G` で
//! 飛ばす。状態はスロットの終わりの値で、回路では q1(s+1) の縁の後（68000 の書込みは q1(K+2) の縁で効き、エミュレータは
//! スロット K＋1 の後に効かせるので、どちらも含む）。
//!
//! 形式（1 行に 1 つ、空白で区切る。番地とデータは 16 進、時刻とスロットは 10 進）：
//! - `.acpu`：`V 1` の後に、時刻の順に
//!   - `C <at> <番地> <DS> <RW> <種類> <n> <データ>`：ADPCM の窓（230000–230FFF）の 68000 のバスサイクル（bports_trace.rs と
//!     同じ）。
//!   - `P <at> <due> <mask>`：PORT_RESET（250100）。due はエミュレータが消去を効かせるスロット、mask の bit 1 が port 5、
//!     bit 0 が port 2。
//!   - `N <at> <due> <値>`：AUDIO_N（250102）。due はエミュレータが N を効かせるスロット（c＋2）。
//!   - `R <at>`：RESET 命令（at から 124 クロック）。
//! - `.afab`：`V 1` の後に `F <スロット> <ポート> <データ>`（Fabric の port 5・2 の書込み。データは 16 bit）。
//! - `.avck`：`V 1`、`X <MSM5205 の発振の周期>`、`A <音声クロックの入力の周期>`（どちらも core の時刻）、`E 0 <レベル>`
//!   （電源投入時の V̄C̄K̄）の後に `E <時刻> <レベル>`（V̄C̄K̄ の縁。core の時刻）。
//! - `.ast`：`V 1` の後に、スロットの順に
//!   - `S <スロット> <数5> <語5> <Q5> <UND5> <SEC> <O> <D> <CTRL> <IRQ> <数2> <語2> <Q2> <UND2> <DIRECT> <DAC>`：
//!     前の `S` から変わったか、`G` の後の最初の状態。数は 74S169 の 7 bit、語は FIFO の中の語の数、Q は 67401 の出力、
//!     SEC は次が byte の 2 つ目か、O はもう片方のニブル、D は MSM5205 の D3–D0、CTRL は ADPCM の CTRL の 6 bit、IRQ は
//!     半分空きの割込み、DAC は 74LS298 の語。
//!   - `G <a> <b>`：スロット a〜b の状態は見ていない（比べない）。
//!   - `K <a> <b> <拍> <TRG3>`：スロット a〜b の拍の数（音声クロックの縁で分周器が読み込んだ数）と、b の終わりの TRIGGER 3。
//!     拍があったか TRG3 が変わった区間だけ。
//!   - 最後に `Z <スロット> <AUDIO_N> <語5> <語2>` と、FIFO の中の語を port 5、port 2 の順に `Y <語>`。

use fc85_board::bend::Mode;
use fc85_board::console::System;
use fc85_board::fabric::{Dir, SlotRecord};
use fc85_chips::hd68000::{Bus, BusReply, Size};
use fc85_core::time::{PERIOD_8M, PERIOD_384K, SLOT, Time};
use std::fmt::Write as _;

/// 1 フレームの CPU クロック（約）。
const FRAME: u64 = 133_600;

const ADPCM: u32 = 0x23_0000;
const PORT_RESET: u32 = 0x25_0100;
const AUDIO_N: u32 = 0x25_0102;

/// ADPCM の窓（74LS138 の出力 3、A12＝0。hostbus.md §04）。
fn adpcm_window(addr: u32) -> bool {
    addr & 0xFF_F000 == ADPCM
}

/// 決まった乱数（xorshift）。
struct Rng(u64);

impl Rng {
    fn next(&mut self, n: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % n
    }
}

/// スロットの終わりの状態（`.ast` の `S`）。
#[derive(Clone, PartialEq, Eq)]
struct State {
    c5: u8,
    l5: usize,
    p5: u16,
    u5: bool,
    sec: bool,
    oth: u8,
    d: u8,
    ctrl: u8,
    irq: bool,
    c2: u8,
    l2: usize,
    p2: u16,
    u2: bool,
    dir: bool,
    dac: u16,
}

fn state(sys: &System) -> State {
    let p = &sys.ports;
    let a = &p.adpcm_port;
    let c = a.ctrl();
    let (sec, oth) = a.nibble_state();
    State {
        c5: p.adpcm.count(),
        l5: p.adpcm.len(),
        p5: p.adpcm.peek(),
        u5: a.underrun,
        sec,
        oth,
        d: a.msm.data(),
        ctrl: u8::from(c.reset)
            | u8::from(c.s1) << 1
            | u8::from(c.s2) << 2
            | u8::from(c.low_first) << 3
            | u8::from(c.no_replace) << 4
            | u8::from(c.half_irq) << 5,
        irq: a.irq(&p.adpcm),
        c2: p.dac.count(),
        l2: p.dac.len(),
        p2: p.dac.peek(),
        u2: p.main_dac.underrun,
        dir: p.main_dac.direct,
        dac: p.main_dac.latch,
    }
}

/// 記録。
#[derive(Default)]
struct Log {
    cpu: String,
    st: String,
    vck: String,
    /// 次に見るスロット。
    next: u64,
    /// このスロットからこのスロットまでは比べない（PORT_RESET と RESET 命令の間）。
    blind_from: u64,
    blind: u64,
    last: Option<State>,
    gap: bool,
    ticks: u64,
    trg3: bool,
    vck_level: bool,
    /// 数：68000 の読出し、書込み、バスエラー、PORT_RESET、AUDIO_N、RESET 命令、見たスロット、飛ばしたスロット。
    counts: [u64; 8],
}

impl Log {
    fn cycle(&mut self, at: u64, addr: u32, size: Size, w: Option<u16>, r: BusReply) {
        let addr = addr & 0xFF_FFFF;
        if !adpcm_window(addr) {
            return;
        }
        let ds = match size {
            Size::Word => 3,
            Size::Byte if addr & 1 == 0 => 2,
            Size::Byte => 1,
        };
        let wbus = w.map(|v| {
            if size == Size::Byte {
                (v & 0xFF) * 0x101
            } else {
                v
            }
        });
        let (kind, n, data) = match r {
            BusReply::Ok { data, waits } => ('D', waits, wbus.unwrap_or(data)),
            BusReply::BusError { clocks } => ('B', clocks, wbus.unwrap_or(0)),
        };
        self.counts[match (kind, w) {
            ('B', _) => 2,
            (_, None) => 0,
            _ => 1,
        }] += 1;
        writeln!(
            self.cpu,
            "C {at} {addr:06X} {ds} {} {kind} {n} {data:04X}",
            u8::from(w.is_none())
        )
        .unwrap();
    }

    /// 基板を進めた後：終わったスロットを見る。2 つ以上進んでいたら、最後のほかは見ていない。
    fn seen(&mut self, sys: &System) {
        let done = sys.now() / SLOT;
        if done <= self.next {
            return;
        }
        let last = done - 1;
        if last > self.next {
            writeln!(self.st, "G {} {}", self.next, last - 1).unwrap();
            self.counts[7] += last - self.next;
            self.gap = true;
        }
        if (self.blind_from..=self.blind).contains(&last) {
            writeln!(self.st, "G {last} {last}").unwrap();
            self.counts[7] += 1;
            self.gap = true;
        } else {
            let s = state(sys);
            if self.gap || self.last.as_ref() != Some(&s) {
                let b = |v: bool| u8::from(v);
                writeln!(
                    self.st,
                    "S {last} {:02X} {} {:02X} {} {} {:X} {:X} {:02X} {} {:02X} {} {:04X} {} {} {:04X}",
                    s.c5,
                    s.l5,
                    s.p5,
                    b(s.u5),
                    b(s.sec),
                    s.oth,
                    s.d,
                    s.ctrl,
                    b(s.irq),
                    s.c2,
                    s.l2,
                    s.p2,
                    b(s.u2),
                    b(s.dir),
                    s.dac
                )
                .unwrap();
                self.last = Some(s);
                self.gap = false;
            }
            self.counts[6] += 1;
        }
        // 拍と TRIGGER 3
        let ticks = sys.ports.audio.ticks;
        let trg3 = sys.ports.audio.level();
        if ticks != self.ticks || trg3 != self.trg3 {
            writeln!(
                self.st,
                "K {} {last} {} {}",
                self.next,
                ticks - self.ticks,
                u8::from(trg3)
            )
            .unwrap();
            self.ticks = ticks;
            self.trg3 = trg3;
        }
        // V̄C̄K̄ の縁（24 クロック以上あくので、見る間に 1 つまで）
        let a = &sys.ports.adpcm_port;
        if a.vck() != self.vck_level {
            self.vck_level = a.vck();
            writeln!(
                self.vck,
                "E {} {}",
                a.vck_edge_at(),
                u8::from(self.vck_level)
            )
            .unwrap();
        }
        self.next = done;
    }
}

/// CPU の代わりに、バスサイクルを直接出す。
struct Drv<'a> {
    sys: &'a mut System,
    log: &'a mut Log,
    rng: Rng,
    at: u64,
}

impl Drv<'_> {
    fn cycle(&mut self, addr: u32, size: Size, w: Option<u16>) -> BusReply {
        let r = match w {
            Some(v) => self.sys.write(self.at, addr, 5, size, v),
            None => self.sys.read(self.at, addr, 5, size),
        };
        self.log.cycle(self.at, addr, size, w, r);
        self.log.seen(self.sys);
        let len = match r {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        let to = self.at + u64::from(len) + self.rng.next(3);
        self.advance(to);
        r
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self.cycle(addr, Size::Word, Some(v));
        assert!(matches!(r, BusReply::Ok { .. }), "{addr:#x}: {r:?}");
    }

    /// CPU クロック `to` まで、1 スロットずつ進めて見る。
    fn advance(&mut self, to: u64) {
        while self.at < to {
            self.at = (self.at + 2).min(to);
            self.sys.sync(self.at);
            self.log.seen(self.sys);
        }
    }

    fn idle(&mut self, n: u64) {
        let to = self.at + n;
        self.advance(to);
    }

    fn busy(&mut self, ch: usize) -> bool {
        self.sys.sync(self.at);
        self.log.seen(self.sys);
        self.sys.fabric.status(ch) & 0x01 != 0
    }

    /// 両方のチャネルが止まるまで待つ（止まらなければ false）。
    fn quiet(&mut self) -> bool {
        self.idle(16);
        for _ in 0..2000 {
            if !self.busy(0) && !self.busy(1) {
                self.idle(8);
                return true;
            }
            self.idle(16);
        }
        false
    }
}

/// Fabric のチャネル `ch`（0：port 0 → 5、1：port 0 → 2）を、FIFO に入る数だけ動かす（チャネルが FIFO の空きを待って
/// 止まり続けないように）。
fn start_channel(d: &mut Drv, ch: u32) {
    let len = if ch == 0 {
        d.sys.ports.adpcm.len()
    } else {
        d.sys.ports.dac.len()
    };
    if len > 56 {
        return;
    }
    let room = (64 - len) as u64;
    let most = if d.rng.next(4) == 0 {
        room
    } else {
        room.min(12)
    };
    let n = 1 + d.rng.next(most) as u16;
    let sa = d.rng.next(0xFF00) as u16;
    let (dst, format, xor) = if ch == 0 {
        (5, 0, 0)
    } else {
        (2, 2, d.rng.next(0x1_0000) as u16)
    };
    let f = 0x25_0000 + 0x40 * ch;
    for (off, v) in [
        (0x00, 0),
        (0x02, dst),
        (0x06, sa),
        (0x0A, 0),
        (0x0C, n),
        (0x0E, 1),
        (0x10, 0),
        (0x12, format),
        (0x14, 0xFFFF),
        (0x16, xor),
        (0x18, 0),
        (0x1A, 0),
        (0x1C, 1),
    ] {
        d.ww(f + off, v);
    }
}

/// ADPCM の CTRL の値（S1・S2 の両方 H の Bend のモードは除く）。
fn ctrl_value(d: &mut Drv, reset: bool) -> u16 {
    let mut v = d.rng.next(0x1_0000) as u16 & !1 | u16::from(reset);
    if v & 6 == 6 {
        v &= !4;
    }
    v
}

/// 68000 の ADPCM の窓のアクセスを 1 つ。
fn adpcm_access(d: &mut Drv) {
    match d.rng.next(100) {
        0..=9 => {
            let reset = d.rng.next(12) == 0;
            let v = ctrl_value(d, reset);
            d.cycle(ADPCM, Size::Word, Some(v));
        }
        10..=15 => {
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(ADPCM + 2, Size::Word, Some(v));
        }
        16..=19 => {
            // DIRECT は少なめ（FIFO を読まなくなる）
            let v = d.rng.next(0x1_0000) as u16 & !1 | u16::from(d.rng.next(6) == 0);
            d.cycle(ADPCM + 0x10, Size::Word, Some(v));
        }
        20..=24 => {
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(ADPCM + 0x12, Size::Word, Some(v));
        }
        25..=29 => {
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(ADPCM + 0x14, Size::Word, Some(v));
        }
        30..=79 => {
            let off = [0x00, 0x02, 0x02, 0x10, 0x12, 0x14][d.rng.next(6) as usize];
            d.cycle(ADPCM + off, Size::Word, None);
        }
        80..=86 => {
            let n = [1, 2, 3, 4, 5, 6, 7, 8, 12, 16, 24, 33, 40, 64, 200][d.rng.next(15) as usize];
            audio_n(d, n);
        }
        87..=93 => {
            // 窓の中の外れた番地（A11–A5・A3 のどれかが 1、ほかの A4・A2・A1 の組）
            let offs = [
                0x004, 0x006, 0x008, 0x016, 0x018, 0x01E, 0x020, 0x040, 0x080, 0x100, 0x800,
            ];
            let off = offs[d.rng.next(offs.len() as u64) as usize];
            let w = (d.rng.next(2) == 0).then(|| d.rng.next(0x1_0000) as u16);
            d.cycle(ADPCM + off, Size::Word, w);
        }
        _ => {
            let off = [0, 1, 2, 3, 0x10, 0x11, 0x12, 0x14, 0x15][d.rng.next(9) as usize];
            let w = (d.rng.next(2) == 0).then(|| d.rng.next(0x100) as u16);
            d.cycle(ADPCM + off, Size::Byte, w);
        }
    }
}

/// AUDIO_N の書込み。
fn audio_n(d: &mut Drv, n: u16) {
    let at = d.at;
    let r = d.sys.write(at, AUDIO_N, 5, Size::Word, n);
    let BusReply::Ok { waits, .. } = r else {
        panic!("AUDIO_N: {r:?}");
    };
    // 取込みのスロット c ＝ (at＋3＋1)÷2。N は c＋2 のスロットの頭から効く（fabric.rs の頭の注）
    let due = (at + 4) / 2 + 2;
    writeln!(d.log.cpu, "N {at} {due} {n:03X}").unwrap();
    d.log.counts[4] += 1;
    d.log.seen(d.sys);
    let to = at + 4 + u64::from(waits) + d.rng.next(3);
    d.advance(to);
}

/// PORT_RESET の書込み（mask の bit 5・2）。消去を効かせるスロットを Fabric に問い、その後まで比べない。
fn port_reset(d: &mut Drv, mask: u16) {
    let at = d.at;
    let r = d.sys.write(at, PORT_RESET, 5, Size::Word, mask);
    let BusReply::Ok { waits, .. } = r else {
        panic!("PORT_RESET: {r:?}");
    };
    let from = d.sys.now() / SLOT;
    let due = (from.saturating_sub(4)..from + 64)
        .find(|&s| d.sys.fabric.port_reset_due(s) & 0x24 != 0)
        .expect("PORT_RESET の消去のスロット");
    writeln!(
        d.log.cpu,
        "P {at} {due} {}",
        u16::from(mask & 0x20 != 0) << 1 | u16::from(mask & 0x04 != 0)
    )
    .unwrap();
    d.log.counts[3] += 1;
    // 回路は書込みの信号の間ずっと消すので、S0 のスロットから due の後まで比べない
    if d.log.blind + 1 < d.log.next {
        d.log.blind_from = d.log.next;
    }
    d.log.blind = d.log.blind.max(due + 1);
    d.log.seen(d.sys);
    let to = at + 4 + u64::from(waits) + d.rng.next(3);
    d.advance(to);
}

/// 1 つの筋書きの記録。
struct Scenario {
    name: &'static str,
    log: Log,
    fab: String,
    end: String,
    /// 数：Fabric の port 5 の書込み、port 2 の書込み、ADPCM の UNDERRUN（空の FIFO から取ろうとした回数）、拍。
    fcounts: [u64; 4],
}

fn random_audio(name: &'static str, seed: u64, len: u64, external: bool) -> Scenario {
    let mut rng = Rng(seed);
    let mut sys = System::new();
    for b in sys.ports.staging.iter_mut() {
        *b = rng.next(0x100) as u8;
    }
    // 外部のクロック（DR-035）：MSM5205 の XT を約 4 倍、音声クロックの入力を 16 MHz と非同期に
    let (xt, ac): (Time, Time) = if external {
        (PERIOD_384K / 4 + 7, PERIOD_8M + 311)
    } else {
        (PERIOD_384K, PERIOD_8M)
    };
    if external {
        sys.bends.mode = Mode::Bend;
        sys.bends.clocks.adpcm = Some(xt);
        sys.bends.clocks.audio = Some(ac);
        sys.apply_bends();
    }
    sys.slot_trace = Some(Vec::new());
    let mut log = Log {
        vck_level: sys.ports.adpcm_port.vck(),
        ..Log::default()
    };
    writeln!(log.vck, "X {xt}\nA {ac}\nE 0 {}", u8::from(log.vck_level)).unwrap();
    {
        let mut d = Drv {
            sys: &mut sys,
            log: &mut log,
            rng,
            at: 0,
        };
        d.advance(8);
        // 始め：ADPCM の RESET を解き、DIRECT を下げ、N を小さく
        let v = ctrl_value(&mut d, false);
        d.ww(ADPCM, v);
        d.ww(ADPCM + 0x10, 0);
        audio_n(&mut d, 6);
        let end = d.at + len;
        while d.at < end {
            // port 5 はときどき空にする（UNDERRUN と置換を出すため）
            for (ch, p) in [(0, 250), (1, 8)] {
                if !d.busy(ch as usize) && d.rng.next(p) == 0 {
                    start_channel(&mut d, ch);
                }
            }
            match d.rng.next(1000) {
                0..=299 => adpcm_access(&mut d),
                300..=301 => {
                    // PORT_RESET の port 5 は ADPCM の RESET の間（取込みとぶつからない。bports.md §09）
                    let v = ctrl_value(&mut d, true);
                    d.ww(ADPCM, v);
                    if d.quiet() {
                        port_reset(&mut d, 0x20);
                        d.idle(8);
                    }
                    let v = ctrl_value(&mut d, false);
                    d.ww(ADPCM, v);
                }
                302..=303 => {
                    // port 2 は DIRECT の間
                    d.ww(ADPCM + 0x10, 1);
                    let mask = if d.rng.next(2) == 0 { 0x04 } else { 0x24 };
                    if mask & 0x20 != 0 {
                        let v = ctrl_value(&mut d, true);
                        d.ww(ADPCM, v);
                    }
                    if d.quiet() {
                        port_reset(&mut d, mask);
                        d.idle(8);
                    }
                    d.ww(ADPCM + 0x10, 0);
                    if mask & 0x20 != 0 {
                        let v = ctrl_value(&mut d, false);
                        d.ww(ADPCM, v);
                    }
                }
                304 => {
                    // RESET 命令は、ADPCM の RESET の間で DIRECT でないとき（RESET で替わるのは CTRL と DIRECT の既定）
                    let v = ctrl_value(&mut d, true);
                    d.ww(ADPCM, v);
                    d.ww(ADPCM + 0x10, 0);
                    // RESET は S0 の縁（2at）から：q1(s+1) で見るスロット s は at÷2−1 から比べない
                    let at = d.at + 4;
                    d.log.blind_from = at / 2 - 1;
                    d.log.blind = (at + 124) / 2 + 3;
                    d.idle(4);
                    d.sys.reset_out(at);
                    writeln!(d.log.cpu, "R {at}").unwrap();
                    d.log.counts[5] += 1;
                    let n = 124 + d.rng.next(4);
                    d.idle(n);
                    let v = ctrl_value(&mut d, false);
                    d.ww(ADPCM, v);
                }
                305..=799 => {
                    let n = 1 + d.rng.next(20);
                    d.idle(n);
                }
                _ => {
                    let n = 1 + d.rng.next(200);
                    d.idle(n);
                }
            }
        }
        assert!(d.quiet(), "チャネルが止まらない");
        d.idle(40);
    }
    let z = sys.now() / SLOT - 1;
    let mut fab = String::from("V 1\n");
    let mut fcounts = [0; 4];
    for rec in sys.slot_trace.take().unwrap() {
        let SlotRecord {
            slot,
            access: Some(a),
            ..
        } = rec
        else {
            continue;
        };
        match (a.port, a.dir) {
            (5, Dir::Write) => fcounts[0] += 1,
            (2, Dir::Write) => fcounts[1] += 1,
            _ => continue,
        }
        writeln!(fab, "F {slot} {} {:04X}", a.port, a.data).unwrap();
    }
    fcounts[2] = sys.ports.adpcm_port.underruns;
    fcounts[3] = sys.ports.audio.ticks;
    let p = &sys.ports;
    let mut end = format!(
        "Z {z} {:03X} {} {}\n",
        p.audio_n,
        p.adpcm.len(),
        p.dac.len()
    );
    for f in [&p.adpcm, &p.dac] {
        let mut f = f.clone();
        while f.or() {
            writeln!(end, "Y {:04X}", f.shift_out()).unwrap();
        }
    }
    Scenario {
        name,
        log,
        fab,
        end,
        fcounts,
    }
}

#[test]
fn audio_traces() {
    let dir = std::env::var_os("FC85_BPORTS_TRACE");
    let quick = dir.is_none() || std::env::var_os("FC85_BPORTS_QUICK").is_some();
    let len = if quick { 3 * FRAME / 4 } else { 3 * FRAME };
    let mut out = Vec::new();
    for (name, seed, external) in [
        ("random_audio", 0x5A0D_1985_A0D1_0001_u64, false),
        ("random_audio_ext", 0x0E7C_10C4_5205_0002, true),
    ] {
        out.push(random_audio(name, seed, len, external));
    }
    for s in &out {
        let c = &s.log.counts;
        // 読出し、書込み、バスエラー、PORT_RESET、AUDIO_N、RESET 命令、見たスロット、Fabric の port 5・2、UNDERRUN、拍
        let n = if quick { 1 } else { 4 };
        assert!(
            c[0] > 200 * n
                && c[1] > 100 * n
                && c[2] > 20 * n
                && c[3] >= n
                && c[4] > 10 * n
                && c[5] >= 1
                && c[6] > 10 * c[7]
                && s.fcounts[0] > 50 * n
                && s.fcounts[1] > 200 * n
                && s.fcounts[2] > 5 * n
                && s.fcounts[3] > 1000 * n,
            "{}: 68000 {c:?}、Fabric {:?}",
            s.name,
            s.fcounts
        );
    }
    let Some(dir) = dir else {
        return;
    };
    let dir = std::path::PathBuf::from(dir);
    std::fs::create_dir_all(&dir).unwrap();
    for s in out {
        let w = |ext: &str, text: &str| {
            std::fs::write(dir.join(format!("{}.{ext}", s.name)), text).unwrap()
        };
        w("acpu", &format!("V 1\n{}", s.log.cpu));
        w("afab", &s.fab);
        w("avck", &format!("V 1\n{}", s.log.vck));
        w("ast", &format!("V 1\n{}{}", s.log.st, s.end));
        eprintln!(
            "{}: 68000 {:?}、Fabric {:?}",
            s.name, s.log.counts, s.fcounts
        );
    }
}
