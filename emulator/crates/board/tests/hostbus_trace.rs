//! A 基板の CPU・メモリ部、Staging RAM・文字 ROM の部、入出力の部の HDL の模型（tests/hostbus_hdl）に渡す、68000 の
//! バスサイクルの記録（DR-153、DR-157、DR-166）。
//!
//! 環境変数 FC85_HOSTBUS_TRACE にフォルダを与えると、筋書きごとに `<名前>.trace` を書く
//! （`py tests/hostbus_hdl/run.py` が使う。FC85_HOSTBUS_QUICK を付けると短くする）。与えなければ、短く回して
//! 記録の作り方（HSYNC の見落としがないこと、待ったアクセスがあること）だけを確かめる。
//! Boot ROM とサンプルの ROM がなければ（firmware/boot/build、sdk/samples/game/build）、その筋書きを飛ばす。
//!
//! 68000 は `Bus` を包んだ `Rec` を通して基板に触れる。`run_frame` を使わない（後回しの同期をしない）ので、
//! 基板はバスサイクルと割込みの問い合わせのたびに追いつき、そのつど HSYNC の数を見て始まりの時刻を集める。
//!
//! 記録の形式（1 行に 1 つ、空白で区切る）：
//! - `V 3`：形式の版。`P <0|1>`：カートリッジが差してあるか。`W <0|1>`：見張りのカウンタが働くか。
//! - `H <時刻>`：HSYNC の始まり（core の時刻。16 MHz の周期は 945、時刻 0 が縁 0）。昇順で、`C` より前に全部。
//! - `C <at> <番地> <FC> <DS> <RW> <種類> <n> <データ>`：バスサイクル。at は S0 の CPU クロック（S0 は縁 2at）、
//!   番地は 16 進、DS は 3（語）・2（UDS）・1（LDS）、RW は 1 が読出し。種類は D（DTACK。n は待ち）、
//!   T（ブリッジの時間切れの DTACK。n＝63）、B（BERR。n はサイクルのクロック数）、V（VPA。n は待ち）。
//!   データはバスの 16 bit（16 進）で、書込みは 68000 が出す値、読出しは読んだ値をそのレーンに置いたもの。
//!
//! 入出力の部（DR-166）のために、C の行と時刻の順に混ぜる行：
//! - `I <at> <A> <B>`：CPU クロック at に、パッド（PORT_A・PORT_B。押したビットが 1、16 進）を替えた。
//! - `X <at> <n> <値>`：at に AXISn（16 進）を替えた。
//! - `R <at>`：RESET 命令が at から 124 クロックの間、RESET を出した。
//!
//! Staging RAM・文字 ROM の部（DR-157）のために、同じ名前で 3 つのファイルを足す：
//! - `<名前>.fab`：Data Fabric が port 0（Staging RAM）か port 9（文字 ROM）にアクセスしたスロット。1 行に 1 つ、
//!   スロットの順に `F <スロット> <ポート> <RW> <番地> <語> <終わり> <データ>`。スロットは頭の時刻÷250 ns
//!   （スロット k の頭は縁 4k）、RW は 1 が読出し、番地は 16 進（PS か PD）、語は 1 が 16 bit、終わりは 1 が
//!   このスロットでアクセスが終わった（port 9 は 2 スロット目）。データは 16 進で、書込みは FD に出した値、
//!   読出しは終わったスロットで読んだ値（8 bit は下位バイト）。
//! - `<名前>.fab1`：port 1（ACRTC の DMA）にアクセスしたスロット。形は `.fab` と同じで、行の頭が `G`（FPGA 版の
//!   模擬 hardware/fpga/sim.py が比べる。DR-248）。
//! - `<名前>.crom.hex`：文字 ROM の中身（32 KiB、1 行に 1 バイト。`$readmemh`）。
//! - `<名前>.stg.hex`：終わりの Staging RAM の中身（64 KiB、1 行に 1 バイト。電源投入では 0）。

use fc85_board::console::{BOOT_ROM_BYTES, Console, System};
use fc85_board::fabric::{Dir, SlotRecord};
use fc85_chips::hd68000::{Bus, BusReply, IackReply, RunState, Size};
use fc85_core::time::{PERIOD_21M, Time};
use std::fmt::Write as _;

fn rom(rel: &str) -> Option<Vec<u8>> {
    let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../..")
        .join(rel);
    std::fs::read(p).ok()
}

/// 1 フレームの CPU クロック（約）。
const FRAME: u64 = 133_600;

/// 記録の中身。
#[derive(Default)]
struct Log {
    lines: u64,
    hs: Vec<Time>,
    out: String,
    cycles: u64,
    ram: u64,
    ram_waited: u64,
    kinds: [u64; 4],
    /// I・X・R の行の数。
    events: [u64; 3],
}

impl Log {
    fn seen(&mut self, sys: &System) {
        let v = &sys.ports.acrtc.video;
        let new = v.lines - self.lines;
        assert!(new <= 2, "HSYNC を {new} 本まとめて見た（記録が欠ける）");
        if new == 2 {
            self.hs.push(v.hsync_prev);
        }
        if new >= 1 {
            self.hs.push(v.hsync_at);
        }
        self.lines = v.lines;
    }

    #[allow(clippy::too_many_arguments)]
    fn push(
        &mut self,
        at: u64,
        addr: u32,
        fc: u8,
        ds: u8,
        read: bool,
        kind: char,
        n: u32,
        data: u16,
    ) {
        let addr = addr & 0xFF_FFFF;
        writeln!(
            self.out,
            "C {at} {addr:06X} {fc} {ds} {} {kind} {n} {data:04X}",
            u8::from(read)
        )
        .unwrap();
        self.cycles += 1;
        self.kinds[match kind {
            'D' => 0,
            'T' => 1,
            'B' => 2,
            _ => 3,
        }] += 1;
        if (0x10_0000..0x12_0000).contains(&addr) {
            self.ram += 1;
            if kind == 'D' && n > 0 {
                self.ram_waited += 1;
            }
        }
    }

    fn pads(&mut self, at: u64, a: u16, b: u16) {
        writeln!(self.out, "I {at} {a:02X} {b:02X}").unwrap();
        self.events[0] += 1;
    }

    fn axis(&mut self, at: u64, n: usize, v: u16) {
        writeln!(self.out, "X {at} {n} {v:02X}").unwrap();
        self.events[1] += 1;
    }

    fn reset(&mut self, at: u64) {
        writeln!(self.out, "R {at}").unwrap();
        self.events[2] += 1;
    }

    fn text(&self, cart: bool, watchdog: bool) -> String {
        let mut s = format!("V 3\nP {}\nW {}\n", u8::from(cart), u8::from(watchdog));
        for t in &self.hs {
            writeln!(s, "H {t}").unwrap();
        }
        s + &self.out
    }
}

/// 68000 と基板の間に入って、バスサイクルを記録する。
struct Rec<'a> {
    sys: &'a mut System,
    log: &'a mut Log,
}

/// 入力の窓の ACIA（仕様書 §09、input.md §04）：VPA のサイクル。読出しは上位バイトレーンだけで、書込みは
/// 奇数番地のバイトも受ける（DR-164）。受けないアクセスはバスエラーなので、ここには来ない。
fn acia(addr: u32) -> bool {
    let a = addr & 0xFF_FFFE;
    a == 0x26_0014 || a == 0x26_0016
}

fn lanes(addr: u32, size: Size) -> u8 {
    match size {
        Size::Word => 3,
        Size::Byte if addr & 1 == 0 => 2,
        Size::Byte => 1,
    }
}

impl Rec<'_> {
    #[allow(clippy::too_many_arguments)]
    fn cycle(
        &mut self,
        at: u64,
        addr: u32,
        fc: u8,
        size: Size,
        w: Option<u16>,
        r: BusReply,
        timeouts: u64,
    ) {
        self.log.seen(self.sys);
        let ds = lanes(addr, size);
        let (kind, n, data) = match r {
            BusReply::Ok { data, waits } => {
                let kind = if self.sys.log.bridge_timeouts != timeouts {
                    'T'
                } else if acia(addr) {
                    'V'
                } else {
                    'D'
                };
                let bus = match w {
                    Some(v) if size == Size::Byte => (v & 0xFF) * 0x101,
                    Some(v) => v,
                    None if ds == 2 => (data & 0xFF) << 8,
                    None if ds == 1 => data & 0xFF,
                    None => data,
                };
                (kind, waits, bus)
            }
            BusReply::BusError { clocks } => ('B', clocks, w.unwrap_or(0)),
        };
        self.log.push(at, addr, fc, ds, w.is_none(), kind, n, data);
    }
}

impl Bus for Rec<'_> {
    fn read(&mut self, at: u64, addr: u32, fc: u8, size: Size) -> BusReply {
        let t = self.sys.log.bridge_timeouts;
        let r = self.sys.read(at, addr, fc, size);
        self.cycle(at, addr, fc, size, None, r, t);
        r
    }

    fn write(&mut self, at: u64, addr: u32, fc: u8, size: Size, value: u16) -> BusReply {
        let t = self.sys.log.bridge_timeouts;
        let r = self.sys.write(at, addr, fc, size, value);
        self.cycle(at, addr, fc, size, Some(value), r, t);
        r
    }

    fn iack(&mut self, at: u64, level: u8) -> IackReply {
        let r = self.sys.iack(at, level);
        self.log.seen(self.sys);
        // UDS と LDS を両方出す語の読出し（台帳 HD68000.md §2.4。DR-236）
        let addr = 0xFF_FFF0 | (u32::from(level) << 1);
        let (kind, n) = match r {
            IackReply::Autovector { waits } => ('V', waits),
            IackReply::Vector { waits, .. } => ('D', waits),
            IackReply::Spurious { clocks } => ('B', clocks),
        };
        self.log.push(at, addr, 7, 3, true, kind, n, 0);
        r
    }

    fn ipl(&mut self, at: u64) -> u8 {
        let l = self.sys.ipl(at);
        self.log.seen(self.sys);
        l
    }

    fn reset_out(&mut self, at: u64) {
        self.sys.reset_out(at);
        self.log.seen(self.sys);
        self.log.reset(at);
    }
}

/// 記録を取り始めた本体（Fabric のアクセスのスロットも覚える）。
fn console() -> Console {
    let mut c = Console::new();
    c.sys.slot_trace = Some(Vec::new());
    c
}

fn boot(cart: Option<&str>) -> Option<Console> {
    let b = rom("firmware/boot/build/boot.bin")?;
    let mut c = console();
    let n = b.len().min(BOOT_ROM_BYTES);
    c.sys.boot_rom[..n].copy_from_slice(&b[..n]);
    if let Some(ch) = rom("firmware/charrom/build/char.bin") {
        let n = ch.len().min(c.sys.ports.char_rom.len());
        c.sys.ports.char_rom[..n].copy_from_slice(&ch[..n]);
    }
    if let Some(p) = cart {
        c.sys.cart = Some(rom(p)?);
    }
    Some(c)
}

/// 電源投入から CPU クロック `until` まで、68000 を記録しながら動かす。
fn run_cpu(c: &mut Console, log: &mut Log, until: u64) {
    let mut r = Rec {
        sys: &mut c.sys,
        log,
    };
    if c.cpu.clock == 0 {
        c.cpu.reset(&mut r);
    }
    while c.cpu.clock < until {
        c.cpu.step(&mut r);
        assert_ne!(c.cpu.state, RunState::Halted, "68000 が止まった");
    }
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

/// CPU の代わりに、乱数のバスサイクルを `from` から `until` まで出す。Main RAM、ROM、文字 ROM、Staging RAM、
/// 窓のない番地、ACRTC の状態の読出し、カートリッジ、割込みの応答を混ぜ、空きの長さも乱数で選ぶ。
fn synthetic(sys: &mut System, log: &mut Log, rng: &mut Rng, from: u64, until: u64) {
    let mut r = Rec { sys, log };
    let mut at = from;
    while at < until {
        let x = rng.next(100);
        let size = if rng.next(3) == 0 {
            Size::Byte
        } else {
            Size::Word
        };
        let odd = |a: u32| if size == Size::Word { a & !1 } else { a };
        let (addr, write) = match x {
            0..=44 => (odd(0x10_0000 + rng.next(0x2_0000) as u32), rng.next(5) < 2),
            45..=52 => (odd(rng.next(0x1_0000) as u32), false),
            53..=57 => (odd(0x01_0000 + rng.next(0x1_0000) as u32), false),
            58..=69 => (odd(0x12_0000 + rng.next(0x1_0000) as u32), rng.next(2) == 0),
            70..=72 => {
                let a = [0x30_0000, 0x20_1000, 0x29_0000, 0x13_0000][rng.next(4) as usize];
                (odd(a + rng.next(0x100) as u32), rng.next(2) == 0)
            }
            73..=75 => (0x20_0000, false),
            76..=77 => (odd(0x40_0000 + rng.next(0x1000) as u32), false),
            78..=81 => {
                let level = 1 + rng.next(7) as u8;
                let len = match r.iack(at, level) {
                    IackReply::Autovector { waits } | IackReply::Vector { waits, .. } => 4 + waits,
                    IackReply::Spurious { clocks } => clocks,
                };
                at += u64::from(len) + rng.next(3);
                continue;
            }
            82..=97 => {
                at += 1 + rng.next(40);
                continue;
            }
            _ => {
                // 長い空き：HSYNC を見落とさないように、1 ラインより短い間隔で基板を追いつかせる
                let end = at + 1 + rng.next(3000);
                while at < end {
                    at = (at + 256).min(end);
                    r.sys.sync(at);
                    r.log.seen(r.sys);
                }
                continue;
            }
        };
        let size = if addr == 0x20_0000 { Size::Word } else { size };
        let reply = if write {
            r.write(at, addr, 5, size, rng.next(0x1_0000) as u16)
        } else {
            r.read(at, addr, 5, size)
        };
        let len = match reply {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        at += u64::from(len) + rng.next(3);
    }
    r.sys.sync(until);
    r.log.seen(r.sys);
}

/// Fabric のチャネル `ch` を止め、乱数の転送を設定して始める（Staging RAM の狭い範囲 `HOT` と文字 ROM の
/// 間で：port 9 → 0、0 → 0、0 → 6、9 → 6）。止めるのは読出しの途中のこともある（切れた port 9 の読出し）。
/// 返すのは次のサイクルの S0。
fn program(r: &mut Rec, rng: &mut Rng, mut at: u64, ch: u32) -> u64 {
    let base = 0x25_0000 + 0x40 * ch;
    let (src, dst) = [(9, 0), (0, 0), (0, 6), (9, 6)][rng.next(4) as usize];
    // port 9 は 8 bit の読出し：FORMAT は 8_8 か 8_16。port 6 は 8 bit の書込み
    let format = match (src, dst) {
        (9, 0) => [0, 2][rng.next(2) as usize],
        (0, 0) => rng.next(6) as u16,
        _ => [0, 3, 4][rng.next(3) as usize],
    };
    let src_addr = if src == 9 {
        rng.next(0x8000) as u16
    } else {
        HOT + rng.next(0x100) as u16
    };
    let regs = [
        (0x1C, 2), // STOP
        (0x00, src),
        (0x02, dst),
        (0x06, src_addr),
        (0x0A, HOT + rng.next(0x100) as u16),
        (0x0C, 4 + rng.next(60) as u16),
        (0x0E, rng.next(3) as u16),
        (0x10, rng.next(3) as u16),
        (0x12, format),
        // TRG_NOW、半分は TRG_LOOP（終わったら設定し直して続ける）
        (0x1A, [0x00, 0x10][rng.next(2) as usize]),
        (0x1C, 1), // START
    ];
    for (off, v) in regs {
        let reply = r.write(at, base + off, 5, Size::Word, v);
        let BusReply::Ok { waits, .. } = reply else {
            panic!("Fabric のレジスタ {off:#x} がバスエラー")
        };
        at += 4 + u64::from(waits) + rng.next(3);
    }
    at
}

/// Staging RAM のうち、Fabric と CPU が取り合う範囲（バイトの番地）。
const HOT: u16 = 0x1200;

/// Fabric の 2 つのチャネルを Staging RAM の狭い範囲と文字 ROM の間で動かし続け、CPU は同じ範囲の
/// Staging RAM と文字 ROM を読み書きする。Main RAM と空きも混ぜる。ときどきチャネルを設定し直す。
fn fabric_mix(sys: &mut System, log: &mut Log, rng: &mut Rng, from: u64, until: u64) {
    let mut r = Rec { sys, log };
    let mut at = from;
    let mut due = [from, from + 300];
    while at < until {
        for (ch, d) in due.iter_mut().enumerate() {
            if at >= *d {
                at = program(&mut r, rng, at, ch as u32);
                *d = at + 200 + rng.next(3000);
            }
        }
        let size = if rng.next(3) == 0 {
            Size::Byte
        } else {
            Size::Word
        };
        let odd = |a: u32| if size == Size::Word { a & !1 } else { a };
        let x = rng.next(100);
        let (addr, write) = match x {
            0..=34 => (
                odd(0x12_0000 + u32::from(HOT) + rng.next(0x140) as u32),
                rng.next(3) == 0,
            ),
            35..=39 => (odd(0x12_0000 + rng.next(0x1_0000) as u32), rng.next(2) == 0),
            40..=59 => (odd(0x01_0000 + rng.next(0x1_0000) as u32), rng.next(8) == 0),
            60..=84 => (odd(0x10_0000 + rng.next(0x2_0000) as u32), rng.next(5) < 2),
            _ => {
                at += 1 + rng.next(12);
                continue;
            }
        };
        let reply = if write {
            r.write(at, addr, 5, size, rng.next(0x1_0000) as u16)
        } else {
            r.read(at, addr, 5, size)
        };
        let len = match reply {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        at += u64::from(len) + rng.next(3);
    }
    r.sys.sync(until);
    r.log.seen(r.sys);
}

/// 同じ AXIS を続けて替える間隔（CPU クロック）。回路の 74LS670 は掃引の 1 周と変換の 1 回（約 1.4 ms）まで
/// 前の値を返すので、試験台は替えてから 14,000 クロック（1.75 ms）の間は前の値も認める。それより空ける。
const AXIS_GAP: u64 = 16_000;

/// 入出力の部（DR-166）の筋書き：入力の窓（PORT、AXIS、STATUS の W1C、ENABLE、無視する語、ACIA の語と偶数・
/// 奇数番地のバイト、答えのない語とバイトと番地）、映像の窓のレジスタ、B 基板の窓（DSP bridge、ADPCM、
/// Temporal、Fabric のチャネル 1 の設定）と DSP のプログラムの窓、拡張の窓を読み書きし、その間でパッドと AXIS を
/// 替え、ときどき RESET 命令を出す。Main RAM と空きも混ぜる。パッドは 8 クロック以上、同じ AXIS は AXIS_GAP
/// 以上空けて替える。
fn input_mix(sys: &mut System, log: &mut Log, rng: &mut Rng, from: u64, until: u64) {
    let mut r = Rec { sys, log };
    let mut at = from;
    let mut pad_at = 0;
    let mut axis_at = [0u64; 8];
    while at < until {
        let x = rng.next(100);
        let (addr, size, write) = match x {
            0..=2 => {
                if at >= pad_at + 8 {
                    let (pa, pb) = (r.sys.input.port_a, r.sys.input.port_b);
                    let a = if rng.next(3) == 0 {
                        pa
                    } else {
                        rng.next(256) as u16
                    };
                    let b = if rng.next(3) == 0 {
                        pb
                    } else {
                        rng.next(256) as u16
                    };
                    r.sys.set_ports(a, b);
                    r.log.pads(at, a, b);
                    pad_at = at;
                }
                continue;
            }
            3..=4 => {
                let n = rng.next(8) as usize;
                if at >= axis_at[n] + AXIS_GAP {
                    let v = rng.next(256) as u16;
                    r.sys.input.axis[n] = v;
                    r.log.axis(at, n, v);
                    axis_at[n] = at;
                }
                continue;
            }
            5 => {
                if rng.next(4) == 0 {
                    // RESET 命令：RESET を 124 クロック出し、次の命令の先取りはその後
                    r.reset_out(at);
                    at += 124;
                }
                continue;
            }
            6..=37 => {
                let (off, size, write) = match rng.next(24) {
                    0..=3 => (2 * rng.next(2) as u32, Size::Word, false),
                    4..=8 => (0x04 + 2 * rng.next(8) as u32, Size::Word, false),
                    9..=11 => (0x18, Size::Word, false),
                    12 => (0x1A, Size::Word, false),
                    13..=14 => (0x18, Size::Word, true),
                    15 => (0x1A, Size::Word, true),
                    16 => (2 * rng.next(10) as u32, Size::Word, true),
                    17..=19 => {
                        let o = 0x14 + 2 * rng.next(2) as u32;
                        match rng.next(5) {
                            0 => (o, Size::Word, rng.next(2) == 0),
                            1 | 2 => (o, Size::Byte, rng.next(3) == 0),
                            _ => (o + 1, Size::Byte, rng.next(2) == 0),
                        }
                    }
                    20 => (0x1C + 2 * rng.next(2) as u32, Size::Word, rng.next(2) == 0),
                    21 => (rng.next(0x14) as u32, Size::Byte, rng.next(2) == 0),
                    22 => (
                        0x20 + 2 * rng.next(0x70) as u32,
                        Size::Word,
                        rng.next(2) == 0,
                    ),
                    _ => (
                        0x100 + 2 * rng.next(0x780) as u32,
                        Size::Word,
                        rng.next(2) == 0,
                    ),
                };
                (0x26_0000 + off, size, write)
            }
            38..=42 => {
                let off = 0x20 + 2 * rng.next(4) as u32;
                match rng.next(6) {
                    0..=2 => (0x27_0000 + off, Size::Word, true),
                    3 => (0x27_0022 + 2 * rng.next(2) as u32, Size::Word, false),
                    4 => (0x27_0000 + off + rng.next(2) as u32, Size::Byte, true),
                    _ => (0x27_0028 + 2 * rng.next(12) as u32, Size::Word, true),
                }
            }
            43..=54 => match rng.next(8) {
                0 | 1 => (0x25_0040 + 2 * rng.next(16) as u32, Size::Word, false),
                2 => {
                    let off =
                        [0x00, 0x02, 0x06, 0x0A, 0x0C, 0x0E, 0x10, 0x12][rng.next(8) as usize];
                    (0x25_0040 + off, Size::Word, true)
                }
                3 => (0x22_0000 + 2 * rng.next(8) as u32, Size::Word, false),
                4 => (0x23_0000 + 2 * rng.next(8) as u32, Size::Word, false),
                5 => (0x24_0000 + 2 * rng.next(8) as u32, Size::Word, false),
                6 => (
                    0x28_0000 + 2 * rng.next(0x1000) as u32,
                    Size::Word,
                    rng.next(2) == 0,
                ),
                _ => {
                    let a = 0x30_0000 + rng.next(0x10_0000) as u32;
                    if rng.next(2) == 0 {
                        (a, Size::Byte, rng.next(2) == 0)
                    } else {
                        (a & !1, Size::Word, rng.next(2) == 0)
                    }
                }
            },
            55..=84 => {
                let a = 0x10_0000 + rng.next(0x2_0000) as u32;
                if rng.next(3) == 0 {
                    (a, Size::Byte, rng.next(5) < 2)
                } else {
                    (a & !1, Size::Word, rng.next(5) < 2)
                }
            }
            85..=96 => {
                at += 1 + rng.next(40);
                continue;
            }
            _ => {
                let end = at + 1 + rng.next(800);
                while at < end {
                    at = (at + 256).min(end);
                    r.sys.sync(at);
                    r.log.seen(r.sys);
                }
                continue;
            }
        };
        let reply = if write {
            r.write(at, addr, 5, size, rng.next(0x1_0000) as u16)
        } else {
            r.read(at, addr, 5, size)
        };
        let len = match reply {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        at += u64::from(len) + rng.next(3);
    }
    r.sys.sync(until);
    r.log.seen(r.sys);
}

/// 1 つの筋書きの記録。
struct Scenario {
    name: &'static str,
    log: Log,
    cart: bool,
    /// Fabric の port 0・9 のアクセスのスロットと、port 1 のアクセスのスロット。
    fab: Vec<SlotRecord>,
    fab1: Vec<SlotRecord>,
    crom: Vec<u8>,
    /// 終わりの Staging RAM。
    stg: Vec<u8>,
}

impl Scenario {
    fn new(name: &'static str, log: Log, cart: bool, sys: &mut System) -> Self {
        let (fab1, fab) = sys
            .slot_trace
            .take()
            .unwrap_or_default()
            .into_iter()
            .filter(|r| r.access.is_some_and(|a| a.port <= 1 || a.port == 9))
            .partition(|r| r.access.is_some_and(|a| a.port == 1));
        Self {
            name,
            log,
            cart,
            fab,
            fab1,
            crom: sys.ports.char_rom.clone(),
            stg: sys.ports.staging.clone(),
        }
    }

    fn fab_text(&self) -> String {
        Self::slots_text(&self.fab, 'F')
    }

    fn slots_text(slots: &[SlotRecord], tag: char) -> String {
        let mut s = String::new();
        for r in slots {
            let a = r.access.unwrap();
            writeln!(
                s,
                "{tag} {} {} {} {:04X} {} {} {:04X}",
                r.slot,
                a.port,
                u8::from(a.dir == Dir::Read),
                a.addr,
                u8::from(a.word),
                u8::from(r.access_done),
                a.data
            )
            .unwrap();
        }
        s
    }

    /// 数：port 0 の読出し・書込み（終わったもの）、port 9 の読出し（終わったもの、切れたもの）。
    fn fab_counts(&self) -> [u64; 4] {
        let mut n = [0; 4];
        for (i, r) in self.fab.iter().enumerate() {
            let a = r.access.unwrap();
            match (a.port, a.dir, r.access_done) {
                (0, Dir::Read, true) => n[0] += 1,
                (0, Dir::Write, true) => n[1] += 1,
                (9, _, true) => n[2] += 1,
                (9, _, false) => {
                    let next = self.fab.get(i + 1);
                    if !next.is_some_and(|x| {
                        x.slot == r.slot + 1 && x.access.is_some_and(|b| b.port == 9)
                    }) {
                        n[3] += 1;
                    }
                }
                _ => {}
            }
        }
        n
    }
}

fn hex(bytes: &[u8]) -> String {
    let mut s = String::with_capacity(bytes.len() * 3);
    for b in bytes {
        writeln!(s, "{b:02X}").unwrap();
    }
    s
}

/// 筋書き。
fn scenarios(quick: bool) -> Vec<Scenario> {
    let f = |n: u64| if quick { n * FRAME / 4 } else { n * FRAME };
    let mut out = Vec::new();

    // Boot ROM で起動する（はじめは表示が止まっていて見張りだけ、BIOS が ACRTC を動かすと HSYNC）。
    // FPGA の模擬と突き合わせるときは、長さを FC85_HOSTBUS_BIOS_FRAMES で変え、FC85_HOSTBUS_BIOS_CART で
    // カートリッジ（絶対の道）を差す（hardware/fpga/sim.py）。FC85_HOSTBUS_BIOS_MIDI のファイルの行「68000 の
    // クロック byte（16 進）」は、始めに MIDI IN の線に置く（sim.py --midi）。FC85_HOSTBUS_BIOS_DOC があれば DOC
    // 子基板を挿す（sim.py --doc。DR-264）。FPGA に入れていないレジスタの崩れは止める。FC85_HOSTBUS_BIOS_BENDS の行
    // 「68000 のクロック 命令」はベンド点の命令で、効いた時刻を FC85_HOSTBUS_BIOS_BENDS_OUT に書く（sim.py --script
    // --bus。DR-271）
    let bios_cart = std::env::var("FC85_HOSTBUS_BIOS_CART").ok();
    if let Some(mut c) = boot(bios_cart.as_deref()) {
        c.sys.ports.doc = std::env::var_os("FC85_HOSTBUS_BIOS_DOC").is_some();
        // FC85_HOSTBUS_BIOS_CHARS があれば、文字 ROM をそのファイルにする（sim.py --charrom）
        if let Ok(p) = std::env::var("FC85_HOSTBUS_BIOS_CHARS") {
            let ch = std::fs::read(&p).unwrap_or_else(|e| panic!("{p}：{e}"));
            let n = ch.len().min(c.sys.ports.char_rom.len());
            c.sys.ports.char_rom[..n].copy_from_slice(&ch[..n]);
        }
        if c.sys.ports.doc {
            c.sys.ports.doc_board.doc.set_decay(false);
        }
        if let Ok(p) = std::env::var("FC85_HOSTBUS_BIOS_MIDI") {
            let text = std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{p}：{e}"));
            for line in text.lines() {
                let mut w = line.split_whitespace();
                if let (Some(t), Some(b)) = (w.next(), w.next()) {
                    let t: u64 = t.parse().unwrap_or_else(|e| panic!("{p}：{line}：{e}"));
                    let b =
                        u8::from_str_radix(b, 16).unwrap_or_else(|e| panic!("{p}：{line}：{e}"));
                    c.sys.midi_receive(t, &[b]);
                }
            }
        }
        let mut log = Log::default();
        let n = std::env::var("FC85_HOSTBUS_BIOS_FRAMES")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(4);
        if let Ok(p) = std::env::var("FC85_HOSTBUS_BIOS_BENDS") {
            let text = std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{p}：{e}"));
            let mut applied = String::new();
            for line in text.lines() {
                let (t, cmd) = line.split_once(' ').expect("ベンドの行");
                let t: u64 = t.parse().expect("ベンドの時刻");
                if t > 0 {
                    run_cpu(&mut c, &mut log, t);
                }
                applied += &format!("{} {cmd}\n", c.sys.now());
                c.sys.bend(cmd).unwrap_or_else(|e| panic!("{cmd}：{e}"));
            }
            if let Ok(o) = std::env::var("FC85_HOSTBUS_BIOS_BENDS_OUT") {
                std::fs::write(&o, applied).unwrap_or_else(|e| panic!("{o}：{e}"));
            }
        }
        run_cpu(&mut c, &mut log, f(n));
        out.push(Scenario::new("bios", log, bios_cart.is_some(), &mut c.sys));
    } else {
        eprintln!("firmware/boot/build/boot.bin がないので飛ばす");
    }
    // カートリッジのゲーム
    if let Some(mut c) = boot(Some("sdk/samples/game/build/game.bin")) {
        let mut log = Log::default();
        run_cpu(&mut c, &mut log, f(4));
        out.push(Scenario::new("game", log, true, &mut c.sys));
    } else {
        eprintln!("sdk/samples/game/build/game.bin か boot.bin がないので飛ばす");
    }
    // 表示を動かさない：リフレッシュは見張りだけ
    {
        let mut c = console();
        let mut log = Log::default();
        let mut rng = Rng(0x1234_5678_9ABC_DEF1);
        synthetic(&mut c.sys, &mut log, &mut rng, 0, f(2));
        out.push(Scenario::new("random_watchdog", log, false, &mut c.sys));
    }
    // Fabric が Staging RAM と文字 ROM を使い続け、CPU が同じ範囲を読み書きする（表示は止めたまま。文字 ROM は乱数）
    {
        let mut c = console();
        let mut rng = Rng(0x5A5A_0F0F_1357_2468);
        for b in c.sys.ports.char_rom.iter_mut() {
            *b = rng.next(256) as u8;
        }
        let mut log = Log::default();
        fabric_mix(&mut c.sys, &mut log, &mut rng, 0, f(2));
        out.push(Scenario::new("random_fabric", log, false, &mut c.sys));
    }
    // 入出力の部（表示は止めたまま。STATUS の bit 4 を見るためにカートリッジを差す）
    {
        let mut c = console();
        c.sys.cart = Some(vec![0xFF; 0x1_0000]);
        let mut log = Log::default();
        let mut rng = Rng(0x0BAD_CAFE_1985_0601);
        input_mix(&mut c.sys, &mut log, &mut rng, 0, f(4));
        out.push(Scenario::new("random_input", log, true, &mut c.sys));
    }
    // 起動の後、HSYNC が出ている間の乱数のサイクル。映像のクロックを遅くして HSYNC を見張りの満了のすぐ後に
    // 来させるもの（一続きが 2 つ続く）と、止めて見張りに替わるもの（ACRTC の窓はブリッジの時間切れ）
    for (name, period, seed) in [
        ("random_hsync", PERIOD_21M, 0x0F0F_1234_5555_0001_u64),
        ("random_slow", 799, 0x2222_3333_4444_5555),
        ("random_stopped", 0, 0x7777_1111_9999_3333),
    ] {
        let Some(mut c) = boot(None) else { continue };
        let mut log = Log::default();
        run_cpu(&mut c, &mut log, f(2));
        c.sys.sync(c.cpu.clock);
        log.seen(&c.sys);
        c.sys.ports.acrtc.set_video_period(period);
        let mut rng = Rng(seed);
        let from = c.cpu.clock + 8;
        synthetic(&mut c.sys, &mut log, &mut rng, from, from + f(2));
        out.push(Scenario::new(name, log, false, &mut c.sys));
    }
    out
}

#[test]
fn hostbus_traces() {
    let dir = std::env::var_os("FC85_HOSTBUS_TRACE");
    let quick = dir.is_none() || std::env::var_os("FC85_HOSTBUS_QUICK").is_some();
    let all = scenarios(quick);
    for s in &all {
        let (name, log) = (s.name, &s.log);
        // どの筋書きにも、リフレッシュで待った Main RAM のアクセスと HSYNC か見張りの一続きがある
        assert!(log.ram > 100, "{name}: Main RAM のアクセスが {}", log.ram);
        assert!(
            log.ram_waited > 0,
            "{name}: リフレッシュで待ったアクセスがない"
        );
        let n = s.fab_counts();
        if name == "random_fabric" {
            // Fabric の port 0 の読み書き、port 9 の読出し、STOP で切れた読出しがある
            assert!(
                n[0] > 100 && n[1] > 100 && n[2] > 100 && n[3] > 0,
                "{name}: Fabric {n:?}"
            );
            // 文字 ROM の CPU の読出しが Fabric と取り合って待つ
            assert!(
                log.out
                    .lines()
                    .filter(|l| l.split(' ').nth(2).is_some_and(|a| a.starts_with("01")))
                    .any(|l| l
                        .split(' ')
                        .nth(7)
                        .is_some_and(|w| w.parse::<u32>().unwrap() > 1)),
                "{name}: 文字 ROM の待ちが 1 を超えない"
            );
        }
        if name == "random_input" {
            // 入力の窓のアクセス、ACIA の VPA、パッドと AXIS の変化、RESET 命令がある
            let inp = log
                .out
                .lines()
                .filter(|l| {
                    l.starts_with("C ")
                        && l.split(' ').nth(2).is_some_and(|a| a.starts_with("2600"))
                })
                .count();
            assert!(
                inp > 500
                    && log.kinds[3] > 20
                    && log.events[0] > 50
                    && log.events[1] > 20
                    && log.events[2] > 2,
                "{name}: 入力の窓 {inp}、VPA {}、I・X・R {:?}",
                log.kinds[3],
                log.events
            );
        }
        if let Some(d) = &dir {
            let d = std::path::Path::new(d);
            std::fs::write(d.join(format!("{name}.trace")), log.text(s.cart, true)).unwrap();
            std::fs::write(d.join(format!("{name}.fab")), s.fab_text()).unwrap();
            std::fs::write(
                d.join(format!("{name}.fab1")),
                Scenario::slots_text(&s.fab1, 'G'),
            )
            .unwrap();
            std::fs::write(d.join(format!("{name}.crom.hex")), hex(&s.crom)).unwrap();
            std::fs::write(d.join(format!("{name}.stg.hex")), hex(&s.stg)).unwrap();
            eprintln!(
                "{name}: サイクル {}（D {}、T {}、B {}、V {}）、Main RAM {}（待った {}）、HSYNC {}、\
                 Fabric の port 0 の読出し {}・書込み {}、port 9 の読出し {}（切れた {}）、I・X・R {:?}",
                log.cycles,
                log.kinds[0],
                log.kinds[1],
                log.kinds[2],
                log.kinds[3],
                log.ram,
                log.ram_waited,
                log.hs.len(),
                n[0],
                n[1],
                n[2],
                n[3],
                log.events
            );
        }
    }
}
