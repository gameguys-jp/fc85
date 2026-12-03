//! B 基板の Temporal RAM の部（Temporal の窓の解読と答え、Temporal 子基板。docs/spec/bports.md §03・§04）の HDL の
//! 模型（tests/bports_hdl）に渡す記録（DR-173）。
//!
//! 環境変数 FC85_BPORTS_TRACE にフォルダを与えると、筋書きごとに `<名前>.bcpu`・`<名前>.bfab`・`<名前>.bvbl`・
//! `<名前>.tram0.hex`・`<名前>.tram.hex` を書く（`py tests/bports_hdl/run.py` が使う。FC85_BPORTS_QUICK を付けると
//! 短くする）。与えなければ、短く回して記録の作り方（筋書きが調べたいことを含むこと）だけを確かめる。
//!
//! 筋書きは、Temporal RAM と Staging RAM を乱数で埋め、案B の画面を動かして（VBlank を出すため）、Data Fabric の
//! チャネル 0・1 で Staging RAM と Temporal RAM の間（port 0 → 6、7 → 0、7 → 6）を続けて動かしながら、68000 の
//! 代わりに Temporal の窓を乱数で叩く（W・R の書込みは今のポインタの近くの値、CTRL の書込み、読出し、DIST の書込み、
//! 窓の中の外れた番地とバイトのアクセス）。合間に PORT_RESET（チャネルが止まっているときだけ）と RESET 命令を混ぜる。
//!
//! 形式（1 行に 1 つ、空白で区切る。番地とデータは 16 進、時刻とスロットは 10 進）：
//! - `.bcpu`：`V 1` の後に、時刻の順に
//!   - `C <at> <番地> <DS> <RW> <種類> <n> <データ>`：Temporal の窓（240000–240FFF）の 68000 のバスサイクル
//!     （video_trace.rs の `.cpu` の `C` の行と同じ。S0 は 16 MHz の縁 2at、DS は 3 語・2 UDS・1 LDS、RW は 1 が
//!     読出し、種類 D は n ウェイトの DTACK、B はバスエラーで n はサイクルのクロック数）。
//!   - `P <at> <due> <mask>`：Data Fabric の PORT_RESET（250100）の語の書込み。S0 は縁 2at、due はエミュレータが
//!     消去を効かせるスロット（c＋2）、mask は書いた値の bit 7–6（port 7・6）。
//!   - `R <at>`：RESET 命令（at から 124 クロックの間 RESET を出す）。
//! - `.bfab`：`V 1` の後に、スロットの順に `F <スロット> <ポート> <RW> <データ>`（Fabric の port 6 の書込みか port 7
//!   の読出し。RW は 1 が読出し、データは書いた値か読んだ値の 8 bit）。最後に
//!   `Z <スロット> <W> <R> <OVR> <UND> <SYNC> <RSYNC> <HOLD>`（記録の終わりのスロットの頭と、そのときの状態）。
//! - `.bvbl`：`V 1` の後に `B <時刻> <レベル>`：VBLANK が変わった時刻（core の時刻。その HSYNC の始まり）。
//! - `.tram0.hex`・`.tram.hex`：初めと終わりの Temporal RAM（64 KiB、1 行に 1 バイト。`$readmemh`）。

use fc85_board::console::System;
use fc85_board::fabric::{Dir, SlotRecord};
use fc85_chips::hd68000::{Bus, BusReply, Size};
use fc85_core::time::SLOT;
use std::fmt::Write as _;

/// 1 フレームの CPU クロック（約）。
const FRAME: u64 = 133_600;

/// Temporal の窓（74LS138 の出力 4、A12＝0。hostbus.md §04）。
fn temporal_window(addr: u32) -> bool {
    addr & 0xFF_F000 == 0x24_0000
}

const PORT_RESET: u32 = 0x25_0100;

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

/// 記録。
#[derive(Default)]
struct Log {
    cpu: String,
    vbl: String,
    lines: u64,
    vblank: bool,
    /// 数：W・R の書込み、CTRL の書込み、読出し、DIST の書込み、バスエラー、PORT_RESET、RESET 命令、VBLANK の立上り。
    counts: [u64; 8],
}

impl Log {
    fn cycle(&mut self, at: u64, addr: u32, size: Size, w: Option<u16>, r: BusReply) {
        let addr = addr & 0xFF_FFFF;
        if !temporal_window(addr) {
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
        let k = match (kind, w, addr & 0xFFF) {
            ('B', _, _) => 4,
            (_, None, _) => 2,
            (_, Some(_), 0x00 | 0x02) => 0,
            (_, Some(_), 0x04) => 1,
            _ => 3,
        };
        self.counts[k] += 1;
        writeln!(
            self.cpu,
            "C {at} {addr:06X} {ds} {} {kind} {n} {data:04X}",
            u8::from(w.is_none())
        )
        .unwrap();
    }

    /// VBLANK を見る（基板を進めた後。前に見てから HSYNC が 1 本までであること）。
    fn seen(&mut self, sys: &System) {
        let v = &sys.ports.acrtc.video;
        let new = v.lines - self.lines;
        assert!(
            new <= 1,
            "HSYNC を {new} 本まとめて見た（VBLANK の時刻が分からない）"
        );
        self.lines = v.lines;
        let (vb, _) = v.blank_levels();
        if vb != self.vblank {
            assert_eq!(new, 1, "HSYNC のないところで VBLANK が変わった");
            writeln!(self.vbl, "B {} {}", v.hsync_at, u8::from(vb)).unwrap();
            self.vblank = vb;
            if vb {
                self.counts[7] += 1;
            }
        }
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
        let len = match r {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        self.at += u64::from(len) + self.rng.next(3);
        self.sys.sync(self.at);
        self.log.seen(self.sys);
        r
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self.cycle(addr, Size::Word, Some(v));
        assert!(matches!(r, BusReply::Ok { .. }), "{addr:#x}: {r:?}");
    }

    fn acrtc(&mut self, reg: u16, v: u16) {
        self.ww(0x20_0000, reg);
        self.ww(0x20_0002, v);
    }

    fn idle(&mut self, n: u64) {
        self.at += n;
        self.sys.sync(self.at);
        self.log.seen(self.sys);
    }

    fn busy(&mut self, ch: usize) -> bool {
        self.sys.sync(self.at);
        self.sys.fabric.status(ch) & 0x01 != 0
    }
}

/// 案B（台帳 §3.4）の画面。tests/video.rs の `case_b` と同じ。
const CASE_B: [(u16, u16); 12] = [
    (0x82, 0xAA0D),
    (0x84, 0x127F),
    (0x86, 0x0106),
    (0x88, 0x2703),
    (0x8A, 0x00C0),
    (0xC2, 0x0040),
    (0xCA, 0x0040),
    (0xCC, 0x0000),
    (0xCE, 0x0000),
    (0x06, 0x4000),
    (0x02, 0x0200),
    (0x04, 0xC008),
];

/// Fabric のチャネル `ch` で、Staging RAM と Temporal RAM の間を `n` 語動かす（FORMAT 0：8 bit → 8 bit）。
fn start_channel(d: &mut Drv, ch: u32) {
    let (src, dst) = [(0, 6), (7, 0), (7, 6)][d.rng.next(3) as usize];
    let n = 1 + d.rng.next(64) as u16;
    let sa = d.rng.next(0x8000) as u16;
    let da = 0x8000 + d.rng.next(0x7F00) as u16;
    let f = 0x25_0000 + 0x40 * ch;
    for (off, v) in [
        (0x00, src),
        (0x02, dst),
        (0x06, sa),
        (0x0A, da),
        (0x0C, n),
        (0x0E, 1),
        (0x10, 1),
        (0x12, 0),
        (0x1A, 0),
        (0x1C, 1),
    ] {
        d.ww(f + off, v);
    }
}

/// 68000 の Temporal の窓のアクセスを 1 つ。
fn temporal_access(d: &mut Drv) {
    let (w, r) = (d.sys.ports.temporal.wptr, d.sys.ports.temporal.rptr);
    let near = |d: &mut Drv, p: u16| p.wrapping_add(d.rng.next(5) as u16).wrapping_sub(2);
    match d.rng.next(100) {
        0..=10 => {
            let v = near(d, r);
            d.cycle(0x24_0000, Size::Word, Some(v));
        }
        11..=21 => {
            let v = near(d, w);
            d.cycle(0x24_0002, Size::Word, Some(v));
        }
        22..=37 => {
            // CLEAR、SYNC・RSYNC・HOLD、W1C の組合せ（HOLD と CLEAR は少なめ）
            let masks = [
                0x306, 0x306, 0x30E, 0x300, 0x006, 0x004, 0x002, 0x10E, 0x20E, 0x001, 0x30F,
            ];
            let v = d.rng.next(0x1_0000) as u16 & masks[d.rng.next(masks.len() as u64) as usize];
            d.cycle(0x24_0004, Size::Word, Some(v));
        }
        38..=89 => {
            let off = 2 * d.rng.next(4) as u32;
            d.cycle(0x24_0000 + off, Size::Word, None);
        }
        90..=92 => {
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(0x24_0006, Size::Word, Some(v));
        }
        93..=96 => {
            // 窓の中の外れた番地（A11–A3 のどれかが 1）
            let offs = [
                0x008, 0x00A, 0x010, 0x016, 0x020, 0x040, 0x080, 0x100, 0x800,
            ];
            let off = offs[d.rng.next(offs.len() as u64) as usize];
            let w = (d.rng.next(2) == 0).then(|| d.rng.next(0x1_0000) as u16);
            d.cycle(0x24_0000 + off, Size::Word, w);
        }
        _ => {
            let off = d.rng.next(8) as u32;
            let w = (d.rng.next(2) == 0).then(|| d.rng.next(0x100) as u16);
            d.cycle(0x24_0000 + off, Size::Byte, w);
        }
    }
}

/// PORT_RESET の書込み（port 6・7 のどれか）。消去を効かせるスロットを Fabric に問う。
fn port_reset(d: &mut Drv) {
    let mask = [0x40, 0x80, 0xC0][d.rng.next(3) as usize];
    let at = d.at;
    let r = d.sys.write(at, PORT_RESET, 5, Size::Word, mask);
    let BusReply::Ok { waits, .. } = r else {
        panic!("PORT_RESET: {r:?}");
    };
    let from = d.sys.now() / SLOT;
    let due = (from..from + 64)
        .find(|&s| d.sys.fabric.port_reset_due(s) & 0xC0 != 0)
        .expect("PORT_RESET の消去のスロット");
    writeln!(d.log.cpu, "P {at} {due} {:02X}", mask >> 6).unwrap();
    d.log.counts[5] += 1;
    d.at += 4 + u64::from(waits) + d.rng.next(3);
    d.sys.sync(d.at);
    d.log.seen(d.sys);
}

/// 1 つの筋書きの記録。
struct Scenario {
    name: &'static str,
    log: Log,
    fab: String,
    ram0: Vec<u8>,
    ram: Vec<u8>,
    /// 数：port 6 の書込み、port 7 の読出し、OVERRUN・UNDERRUN が立った読出し。
    fcounts: [u64; 3],
}

fn random_temporal(name: &'static str, seed: u64, len: u64) -> Scenario {
    let mut rng = Rng(seed);
    let mut sys = System::new();
    for b in sys.ports.temporal.mem.iter_mut() {
        *b = rng.next(0x100) as u8;
    }
    for b in sys.ports.staging.iter_mut() {
        *b = rng.next(0x100) as u8;
    }
    let ram0 = sys.ports.temporal.mem.clone();
    sys.slot_trace = Some(Vec::new());
    let mut log = Log::default();
    {
        let mut d = Drv {
            sys: &mut sys,
            log: &mut log,
            rng,
            at: 8,
        };
        for (r, v) in CASE_B {
            d.acrtc(r, v);
        }
        let end = d.at + len;
        while d.at < end {
            for ch in 0..2 {
                if !d.busy(ch as usize) && d.rng.next(4) != 0 {
                    start_channel(&mut d, ch);
                }
            }
            match d.rng.next(1000) {
                0..=549 => temporal_access(&mut d),
                550..=559 => {
                    // PORT_RESET は、両方のチャネルが止まって少し経ってから（その前後の port 6・7 のアクセスは、
                    // 回路が q1(c)・q1(c+1) でも消しうるので比べられない。bports.md §09）。直前に始めたチャネルの
                    // START は c＋2 のスロットから効くので、先に少し進めてから止まるのを待つ
                    d.idle(16);
                    for _ in 0..100 {
                        if !d.busy(0) && !d.busy(1) {
                            break;
                        }
                        d.idle(16);
                    }
                    d.idle(8);
                    port_reset(&mut d);
                    d.idle(8);
                }
                560 => {
                    let at = d.at;
                    d.sys.reset_out(at);
                    writeln!(d.log.cpu, "R {at}").unwrap();
                    d.log.counts[6] += 1;
                    let n = 124 + d.rng.next(4);
                    d.idle(n);
                    // RESET は ACRTC も止めるので、画面を動かし直す
                    for (r, v) in CASE_B {
                        d.acrtc(r, v);
                    }
                }
                563..=799 => {
                    let n = 1 + d.rng.next(20);
                    d.idle(n);
                }
                _ => {
                    let n = 1 + d.rng.next(300);
                    d.idle(n);
                }
            }
        }
        // 終わり：チャネルが止まり、待っている消去がなくなるまで進める
        for _ in 0..10_000 {
            if !d.busy(0) && !d.busy(1) {
                break;
            }
            d.idle(16);
        }
        d.idle(40);
        while d.sys.ports.temporal.pending() {
            d.idle(2);
        }
    }
    let z = sys.now() / SLOT;
    let mut fab = String::from("V 1\n");
    let mut fcounts = [0; 3];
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
            (6, Dir::Write) => fcounts[0] += 1,
            (7, Dir::Read) => fcounts[1] += 1,
            _ => continue,
        }
        writeln!(
            fab,
            "F {slot} {} {} {:02X}",
            a.port,
            u8::from(a.dir == Dir::Read),
            a.data & 0xFF
        )
        .unwrap();
    }
    let t = &sys.ports.temporal;
    let b = |v: bool| u8::from(v);
    writeln!(
        fab,
        "Z {z} {:04X} {:04X} {} {} {} {} {}",
        t.wptr,
        t.rptr,
        b(t.overrun),
        b(t.underrun),
        b(sys.temporal_sync),
        b(sys.temporal_rsync),
        b(t.hold)
    )
    .unwrap();
    for line in log.cpu.lines() {
        let f: Vec<&str> = line.split(' ').collect();
        if f[0] == "C" && f[4] == "1" && f[2] == "240004" && f[5] == "D" {
            let v = u16::from_str_radix(f[7], 16).unwrap();
            if v & 0x300 != 0 {
                fcounts[2] += 1;
            }
        }
    }
    Scenario {
        name,
        log,
        fab,
        ram0,
        ram: sys.ports.temporal.mem.clone(),
        fcounts,
    }
}

fn hex8(bytes: &[u8]) -> String {
    let mut s = String::with_capacity(bytes.len() * 3);
    for b in bytes {
        writeln!(s, "{b:02X}").unwrap();
    }
    s
}

#[test]
fn bports_traces() {
    let dir = std::env::var_os("FC85_BPORTS_TRACE");
    let quick = dir.is_none() || std::env::var_os("FC85_BPORTS_QUICK").is_some();
    let len = if quick { 3 * FRAME / 4 } else { 3 * FRAME };
    let mut out = Vec::new();
    for (name, seed) in [
        ("random_temporal", 0x7E3B_0C0D_1985_0001_u64),
        ("random_temporal2", 0x0D15_7A0C_2468_ACE1),
    ] {
        out.push(random_temporal(name, seed, len));
    }
    for s in &out {
        let c = &s.log.counts;
        // W・R・CTRL の書込み、読出し、DIST の書込み、バスエラー、PORT_RESET、RESET 命令、VBLANK の立上り、Fabric の
        // 両向き、印の立った CTRL の読出し
        let n = if quick { 1 } else { 4 };
        assert!(
            c[0] > 100 * n
                && c[1] > 50 * n
                && c[2] > 300 * n
                && c[3] > 5 * n
                && c[4] > 10 * n
                && c[5] >= n
                && c[6] >= 1
                && c[7] >= if quick { 1 } else { 2 }
                && s.fcounts[0] > 1000 * n
                && s.fcounts[1] > 1000 * n
                && s.fcounts[2] > 10 * n,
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
        w("bcpu", &format!("V 1\n{}", s.log.cpu));
        w("bvbl", &format!("V 1\n{}", s.log.vbl));
        w("bfab", &s.fab);
        w("tram0.hex", &hex8(&s.ram0));
        w("tram.hex", &hex8(&s.ram));
        eprintln!(
            "{}: 68000 {:?}、Fabric {:?}",
            s.name, s.log.counts, s.fcounts
        );
    }
}
