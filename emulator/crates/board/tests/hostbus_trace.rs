//! A 基板の CPU・メモリ部の HDL の模型（tests/hostbus_hdl）に渡す、68000 のバスサイクルの記録（DR-153）。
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
//! - `V 1`：形式の版。`P <0|1>`：カートリッジが差してあるか。`W <0|1>`：見張りのカウンタが働くか。
//! - `H <時刻>`：HSYNC の始まり（core の時刻。16 MHz の周期は 945、時刻 0 が縁 0）。昇順で、`C` より前に全部。
//! - `C <at> <番地> <FC> <DS> <RW> <種類> <n> <データ>`：バスサイクル。at は S0 の CPU クロック（S0 は縁 2at）、
//!   番地は 16 進、DS は 3（語）・2（UDS）・1（LDS）、RW は 1 が読出し。種類は D（DTACK。n は待ち）、
//!   T（ブリッジの時間切れの DTACK。n＝63）、B（BERR。n はサイクルのクロック数）、V（VPA。n は待ち）。
//!   データはバスの 16 bit（16 進）で、書込みは 68000 が出す値、読出しは読んだ値をそのレーンに置いたもの。

use fc85_board::console::{BOOT_ROM_BYTES, Console, System};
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

    fn text(&self, cart: bool, watchdog: bool) -> String {
        let mut s = format!("V 1\nP {}\nW {}\n", u8::from(cart), u8::from(watchdog));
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

/// 入力の窓の ACIA（仕様書 §09）：上位バイトレーンの VPA のサイクル。
fn acia(addr: u32, size: Size) -> bool {
    let a = addr & 0xFF_FFFF;
    (a & !1 == 0x26_0014 || a & !1 == 0x26_0016) && (size == Size::Word || a & 1 == 0)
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
                } else if acia(addr, size) {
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
        let addr = 0xFF_FFF1 | (u32::from(level) << 1);
        let (kind, n) = match r {
            IackReply::Autovector { waits } => ('V', waits),
            IackReply::Vector { waits, .. } => ('D', waits),
            IackReply::Spurious { clocks } => ('B', clocks),
        };
        self.log.push(at, addr, 7, 1, true, kind, n, 0);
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
    }
}

fn boot(cart: Option<&str>) -> Option<Console> {
    let b = rom("firmware/boot/build/boot.bin")?;
    let mut c = Console::new();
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

/// 筋書き：名前、記録。
fn scenarios(quick: bool) -> Vec<(&'static str, Log, bool)> {
    let f = |n: u64| if quick { n * FRAME / 4 } else { n * FRAME };
    let mut out = Vec::new();

    // Boot ROM で起動する（はじめは表示が止まっていて見張りだけ、BIOS が ACRTC を動かすと HSYNC）
    if let Some(mut c) = boot(None) {
        let mut log = Log::default();
        run_cpu(&mut c, &mut log, f(4));
        out.push(("bios", log, false));
    } else {
        eprintln!("firmware/boot/build/boot.bin がないので飛ばす");
    }
    // カートリッジのゲーム
    if let Some(mut c) = boot(Some("sdk/samples/game/build/game.bin")) {
        let mut log = Log::default();
        run_cpu(&mut c, &mut log, f(4));
        out.push(("game", log, true));
    } else {
        eprintln!("sdk/samples/game/build/game.bin か boot.bin がないので飛ばす");
    }
    // 表示を動かさない：リフレッシュは見張りだけ
    {
        let mut c = Console::new();
        let mut log = Log::default();
        let mut rng = Rng(0x1234_5678_9ABC_DEF1);
        synthetic(&mut c.sys, &mut log, &mut rng, 0, f(2));
        out.push(("random_watchdog", log, false));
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
        out.push((name, log, false));
    }
    out
}

#[test]
fn hostbus_traces() {
    let dir = std::env::var_os("FC85_HOSTBUS_TRACE");
    let quick = dir.is_none() || std::env::var_os("FC85_HOSTBUS_QUICK").is_some();
    let all = scenarios(quick);
    for (name, log, cart) in &all {
        // どの筋書きにも、リフレッシュで待った Main RAM のアクセスと HSYNC か見張りの一続きがある
        assert!(log.ram > 100, "{name}: Main RAM のアクセスが {}", log.ram);
        assert!(
            log.ram_waited > 0,
            "{name}: リフレッシュで待ったアクセスがない"
        );
        if let Some(d) = &dir {
            let p = std::path::Path::new(d).join(format!("{name}.trace"));
            std::fs::write(&p, log.text(*cart, true)).unwrap();
            eprintln!(
                "{name}: サイクル {}（D {}、T {}、B {}、V {}）、Main RAM {}（待った {}）、HSYNC {}",
                log.cycles,
                log.kinds[0],
                log.kinds[1],
                log.kinds[2],
                log.kinds[3],
                log.ram,
                log.ram_waited,
                log.hs.len()
            );
        }
    }
}
