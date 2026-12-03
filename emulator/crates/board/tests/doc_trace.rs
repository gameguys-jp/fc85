//! DOC 子基板（docs/spec/docboard.md）の HDL の模型（tests/docboard_hdl の docb）に渡す記録（DR-177）。
//!
//! 環境変数 FC85_DOC_TRACE にフォルダを与えると、筋書きごとに `<名前>.dcyc`・`<名前>.dfab`・`<名前>.dcpu`・
//! `<名前>.dwave` を書く（`py tests/docboard_hdl/run.py` が使う。FC85_DOC_QUICK を付けると短くする）。与えなければ、
//! 短く回して記録の作り方（筋書きが調べたいことを含むこと）だけを確かめる。
//!
//! 筋書き：DOC の E の位相を決め（E High から始める）、68000 の代わりに、DOC のオシレータの数（8〜28。29 以上は
//! 波形 RAM のリフレッシュが 2 ms を越えうる。DR-031）とオシレータのレジスタを書いて走らせる。そのあと、Data Fabric の
//! チャネル 0（Staging RAM → port 2。波形 RAM に書く）と 1（port 2 → Staging RAM。波形 RAM を読む）を乱数の番地と
//! 長さで動かし、合間に DOC のレジスタを 68000 のブリッジで乱数で読み書きし、ときどきチャネルを STOP で打ち切る。
//! Staging RAM の中身は 0 でない乱数（波形の 0 はオシレータを止める）。
//!
//! 形式（1 行に 1 つ、空白で区切る。番地とデータは 16 進、時刻とスロットは 10 進。時刻は core の単位、スロットは
//! Fabric のスロットの番号で、スロット s の頭は時刻 s×SLOT）：
//! - `.dcyc`：`V 1` の後に、E の周期ごとに `C <立下り> <低> <番地> <値> <高> <番地> <値>`。
//!   - 低（その E Low の DOC）：`O` オシレータの読出し（番地 16 bit と読んだ値）、`F` リフレッシュ（番地は行×256、
//!     値は 0）、`S` 止まっている（RAS̄・CAS̄ を出さない）。
//!   - 高（続く E High の窓）：`N` 窓なし（番地はエミュレータの U49 の行×256）、`W`・`R` P2A の書込み・読出し（番地と
//!     値）、`w`・`r` 68000 のブリッジの書込み・読出し（番地はレジスタの番号、値は書いた値か DOC が出した値）、`-`
//!     記録の終わり（E が上がる前）。
//! - `.dfab`：`V 1` の後に、スロットの順に、port 2 のアクセスの始まり `S <スロット> <W|R> <番地> <値>`（値は書込みの
//!   データ。読出しは 0）、Fabric が答えを数えたスロット `D <スロット> <値>`（読出しは読んだ値）、打切り
//!   `X <スロット>`（そのスロットの後、次のスロットの頭の前に打ち切った）。最後に `E <スロットの数>`。
//! - `.dcpu`：`V 1` の後に、68000 のブリッジのアクセスごとに `C <S0> <レジスタ> <W|R> <値> <DTACK> <認識> <待ち>`
//!   （`HostDone`。値は書いた値か読んだ値。DTACK はブリッジが DTACK を出した 16 MHz の縁、認識は 68000 がそれを
//!   見た立下り、待ちは 68000 のクロックの数）。
//! - `.dwave`：終わりの波形 RAM（64 KiB。1 行に 32 byte、$readmemh の形）。

use fc85_board::console::System;
use fc85_board::doc::{DocTrace, HighUse};
use fc85_board::fabric::{Access, Dir, SlotRecord};
use fc85_chips::es5503::Slot;
use fc85_chips::hd68000::{Bus, BusReply, Size};
use fc85_core::time::{PERIOD_16M, Time};
use std::collections::HashMap;
use std::fmt::Write as _;

const DOC: u32 = 0x21_0000;
const FABRIC: u32 = 0x25_0000;
/// 書込みのチャネル（0）が読む Staging RAM と、読出しのチャネル（1）が書く Staging RAM の範囲。
const ST_WRITE: u64 = 0x0000;
const ST_READ: u64 = 0x4000;
const ST_SPAN: u64 = 0x3000;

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

/// 数：DOC のレジスタの書込み、読出し、チャネルの始め（書込み、読出し）、STOP。
#[derive(Default)]
struct Counts([u64; 5]);

struct Drv<'a> {
    sys: &'a mut System,
    rng: Rng,
    at: u64,
    /// 走査するオシレータの数。
    n_osc: u8,
    c: Counts,
}

impl Drv<'_> {
    fn advance(&mut self, to: u64) {
        if to > self.at {
            self.at = to;
            self.sys.sync(to);
        }
    }

    fn idle(&mut self, n: u64) {
        let to = self.at + n;
        self.advance(to);
    }

    /// バスサイクルの後に 0〜2 クロック空けて次へ。
    fn cycle(&mut self, addr: u32, size: Size, w: Option<u16>) -> BusReply {
        let r = match w {
            Some(v) => self.sys.write(self.at, addr, 5, size, v),
            None => self.sys.read(self.at, addr, 5, size),
        };
        let len = match r {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        let gap = self.rng.next(3);
        self.advance(self.at + u64::from(len) + gap);
        r
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self.cycle(addr, Size::Word, Some(v));
        assert!(matches!(r, BusReply::Ok { .. }), "{addr:#x}: {r:?}");
    }

    fn doc_w(&mut self, reg: u8, v: u8) {
        let r = self.cycle(DOC + 2 * u32::from(reg), Size::Byte, Some(v.into()));
        assert!(matches!(r, BusReply::Ok { .. }), "{reg:#x}: {r:?}");
        self.c.0[0] += 1;
    }

    fn doc_r(&mut self, reg: u8) {
        let r = self.cycle(DOC + 2 * u32::from(reg), Size::Byte, None);
        assert!(matches!(r, BusReply::Ok { .. }), "{reg:#x}: {r:?}");
        self.c.0[1] += 1;
    }

    fn busy(&mut self, ch: usize) -> bool {
        self.sys.sync(self.at);
        self.sys.fabric.status(ch) & 0x01 != 0
    }

    /// オシレータ `n` のレジスタの 1 つを乱数で書く（止める bit は 1/8 で立てる）。
    fn osc_reg(&mut self, n: u8) {
        let (base, v) = match self.rng.next(6) {
            0 => (0x00, self.rng.next(0x100)),
            1 => (0x20, self.rng.next(0x10)),
            2 => (0x40, self.rng.next(0x100)),
            3 => (0x80, self.rng.next(0x100)),
            4 => (0xC0, self.rng.next(0x40)),
            _ => {
                let halt = u64::from(self.rng.next(8) == 0);
                (
                    0xA0,
                    self.rng.next(0x10) << 4 | self.rng.next(4) << 1 | halt,
                )
            }
        };
        self.doc_w(base + n, v as u8);
    }
}

/// チャネル `ch` を動かす：0 は Staging RAM → 波形 RAM、1 は波形 RAM → Staging RAM（byte、`n` 個）。
fn start_channel(d: &mut Drv, ch: u32, n: u16) {
    let f = FABRIC + 0x40 * ch;
    let wa = d.rng.next(0x1_0000 - u64::from(n)) as u16;
    let (src, dst, sa, da) = if ch == 0 {
        let sa = (ST_WRITE + d.rng.next(ST_SPAN)) as u16;
        (0, 2, sa, wa)
    } else {
        let da = (ST_READ + d.rng.next(ST_SPAN)) as u16;
        (2, 0, wa, da)
    };
    for (off, v) in [
        (0x00, src),
        (0x02, dst),
        (0x06, sa),
        (0x0A, da),
        (0x0C, n),
        (0x0E, 1),
        (0x10, 1),
        (0x12, 0),
        (0x14, 0xFFFF),
        (0x16, 0),
        (0x18, 0),
        (0x1A, 0),
        (0x1C, 1),
    ] {
        d.ww(f + off, v);
    }
    d.c.0[2 + ch as usize] += 1;
}

struct Scenario {
    name: &'static str,
    cyc: String,
    fab: String,
    cpu: String,
    wave: String,
    counts: [u64; 5],
    /// E の周期の数：オシレータの読出し、リフレッシュ、止まっている、窓なし、P2A の書込み・読出し、68000 の書込み・
    /// 読出し。
    ecounts: [u64; 8],
    /// Fabric の port 2：始め、答え、打切り、打ち切った書込みの窓が前の U50 の値を書いたもの（DR-177）。
    fcounts: [u64; 4],
}

/// Fabric のスロットの列から、port 2 のアクセスの始まり・答え・打切りを書く。打ち切った書込みの番地と値を
/// `aborted` に入れる。
fn port2_events(
    slots: &[SlotRecord],
    fcounts: &mut [u64; 4],
    aborted: &mut HashMap<u16, u8>,
) -> String {
    let mut out = String::from("V 1\n");
    let mut cur: Option<Access> = None;
    let mut last = 0;
    let same = |x: &Access, y: &Access| x.ch == y.ch && x.dir == y.dir && x.addr == y.addr;
    for r in slots {
        let a = r.access.filter(|a| a.port == 2);
        if let Some(c) = cur
            && !a.is_some_and(|a| same(&a, &c))
        {
            // 答えのないまま、アクセスが消えた
            writeln!(out, "X {last}").unwrap();
            fcounts[2] += 1;
            if c.dir == Dir::Write {
                aborted.insert(c.addr, c.data as u8);
            }
            cur = None;
        }
        if let Some(a) = a {
            if cur.is_none() {
                let (k, v) = match a.dir {
                    Dir::Write => ('W', a.data & 0xFF),
                    Dir::Read => ('R', 0),
                };
                writeln!(out, "S {} {k} {:04X} {v:02X}", r.slot, a.addr).unwrap();
                fcounts[0] += 1;
                cur = Some(a);
            }
            if r.access_done {
                let v = if a.dir == Dir::Read { a.data & 0xFF } else { 0 };
                writeln!(out, "D {} {v:02X}", r.slot).unwrap();
                fcounts[1] += 1;
                cur = None;
            }
        }
        last = r.slot;
    }
    if let Some(c) = cur {
        writeln!(out, "X {last}").unwrap();
        fcounts[2] += 1;
        if c.dir == Dir::Write {
            aborted.insert(c.addr, c.data as u8);
        }
    }
    writeln!(out, "E {}", last + 1).unwrap();
    out
}

fn random_doc(name: &'static str, seed: u64, len: u64, phase: Time) -> Scenario {
    let mut rng = Rng(seed);
    let mut sys = System::new();
    sys.ports.doc = true;
    for b in sys.ports.staging.iter_mut() {
        *b = 1 + rng.next(0xFF) as u8;
    }
    // E High から始める（次の立下りが半周期の内）
    assert!(phase > 0 && phase <= 8 * PERIOD_16M);
    sys.ports.doc_board.set_phase(0, phase);
    sys.ports.doc_board.trace = Some(DocTrace::default());
    sys.slot_trace = Some(Vec::new());
    let mut d = Drv {
        sys: &mut sys,
        rng,
        at: 0,
        n_osc: 0,
        c: Counts::default(),
    };
    // オシレータの数を先に書く（走査が始まらないと波形 RAM の行がリフレッシュされない）
    d.n_osc = 8 + d.rng.next(21) as u8;
    d.doc_w(0xE1, (d.n_osc - 1) * 2);
    for n in 0..d.n_osc {
        for base in [0x00, 0x20, 0x40, 0x80, 0xC0, 0xA0] {
            let v = match base {
                0x20 => d.rng.next(0x10),
                0xC0 => d.rng.next(0x40),
                0xA0 => d.rng.next(0x10) << 4 | d.rng.next(4) << 1,
                _ => d.rng.next(0x100),
            };
            d.doc_w(base + n, v as u8);
        }
    }
    let end = d.at + len;
    while d.at < end {
        match d.rng.next(1000) {
            0..=59 => {
                if !d.busy(0) {
                    let n = 1 + d.rng.next(48) as u16;
                    start_channel(&mut d, 0, n);
                }
            }
            60..=99 => {
                if !d.busy(1) {
                    let n = 1 + d.rng.next(48) as u16;
                    start_channel(&mut d, 1, n);
                }
            }
            100..=111 => {
                let ch = d.rng.next(2) as u32;
                if d.busy(ch as usize) {
                    d.ww(FABRIC + 0x40 * ch + 0x1C, 2);
                    d.c.0[4] += 1;
                }
            }
            112..=411 => {
                let n = d.rng.next(u64::from(d.n_osc)) as u8;
                d.osc_reg(n);
            }
            412..=561 => {
                let reg = d.rng.next(0xE3) as u8;
                d.doc_r(reg);
            }
            _ => {
                let n = 1 + d.rng.next(40);
                d.idle(n);
            }
        }
    }
    // チャネルが止まるのを待ち、最後の窓の答えまで回す
    for _ in 0..400 {
        if !d.busy(0) && !d.busy(1) {
            break;
        }
        d.idle(16);
    }
    assert!(!d.busy(0) && !d.busy(1), "チャネルが止まらない");
    d.idle(40);
    let counts = d.c.0;
    let tr = sys.ports.doc_board.trace.take().unwrap();
    // Fabric の port 2
    let mut fcounts = [0; 4];
    let mut aborted = HashMap::new();
    let fab = port2_events(&sys.slot_trace.take().unwrap(), &mut fcounts, &mut aborted);
    // E の周期
    let mut cyc = String::from("V 1\n");
    let mut ecounts = [0; 8];
    for c in &tr.cycles {
        let (lk, la, lv) = match c.slot {
            Slot::Osc { addr, wave, .. } => {
                ecounts[0] += 1;
                ('O', addr & 0xFFFF, wave)
            }
            Slot::Refresh => {
                ecounts[1] += 1;
                ('F', u32::from(c.refresh_row) << 8, 0)
            }
            Slot::Stopped => {
                ecounts[2] += 1;
                ('S', 0, 0)
            }
        };
        let (i, hk, ha, hv) = match c.high {
            Some(HighUse::Idle { row }) => (3, 'N', u16::from(row) << 8, 0),
            Some(HighUse::P2aWrite { addr, data }) => (4, 'W', addr, data),
            Some(HighUse::P2aRead { addr, data }) => (5, 'R', addr, data),
            Some(HighUse::HostWrite { reg, data }) => (6, 'w', u16::from(reg), data),
            Some(HighUse::HostRead { reg, data }) => (7, 'r', u16::from(reg), data),
            None => (8, '-', 0, 0),
        };
        if i < ecounts.len() {
            ecounts[i] += 1;
        }
        if hk == 'W' && aborted.get(&ha).is_some_and(|&v| v != hv) {
            fcounts[3] += 1;
        }
        writeln!(
            cyc,
            "C {} {lk} {la:04X} {lv:02X} {hk} {ha:04X} {hv:02X}",
            c.fall
        )
        .unwrap();
    }
    // 68000 のブリッジ
    let mut cpu = String::from("V 1\n");
    for h in &tr.host {
        let (k, v) = match (h.write, h.read) {
            (Some(v), _) => ('W', v),
            (None, Some(v)) => ('R', v),
            (None, None) => ('R', 0),
        };
        writeln!(
            cpu,
            "C {} {:02X} {k} {v:02X} {} {} {}",
            h.s0, h.reg, h.dtack, h.recognized, h.waits
        )
        .unwrap();
    }
    // 波形 RAM
    let mut wave = String::new();
    for line in sys.ports.doc_board.wave.chunks(32) {
        let words: Vec<String> = line.iter().map(|b| format!("{b:02X}")).collect();
        writeln!(wave, "{}", words.join(" ")).unwrap();
    }
    Scenario {
        name,
        cyc,
        fab,
        cpu,
        wave,
        counts,
        ecounts,
        fcounts,
    }
}

#[test]
fn doc_traces() {
    let dir = std::env::var_os("FC85_DOC_TRACE");
    let quick = dir.is_none() || std::env::var_os("FC85_DOC_QUICK").is_some();
    let len = if quick { 16_000 } else { 64_000 };
    let mut out = Vec::new();
    // 位相：E の縁が 16 MHz の縁と重なるもの（FF は前の値を取る）と、縁の 20 ns 後のもの
    for (name, seed, phase) in [
        ("random_doc", 0xD0C5_5503_1985_0001_u64, 4 * PERIOD_16M),
        ("random_doc2", 0x7E5A_4864_0D0C_0002, 5 * PERIOD_16M + 302),
    ] {
        out.push(random_doc(name, seed, len, phase));
    }
    for s in &out {
        let (c, e, f) = (&s.counts, &s.ecounts, &s.fcounts);
        let n = if quick { 1 } else { 4 };
        assert!(
            c[0] > 150 * n
                && c[1] > 50 * n
                && c[2] > 3 * n
                && c[3] > 2 * n
                && c[4] >= 1
                && e[0] > 1000 * n
                && e[1] > 50 * n
                && e[2] <= 2
                && e[4] > 50 * n
                && e[5] > 30 * n
                && e[6] > 50 * n
                && e[7] > 20 * n
                && f[1] > 80 * n
                && f[2] >= 1,
            "{}: 68000 {c:?}、E {e:?}、Fabric {f:?}",
            s.name
        );
    }
    // 打ち切った書込みが前の U50 の値を書く場合（答えを次のスロットに数える前の STOP）を含む
    assert!(
        out.iter().map(|s| s.fcounts[3]).sum::<u64>() >= 1,
        "打ち切った書込みの窓がない"
    );
    let Some(dir) = dir else {
        return;
    };
    let dir = std::path::PathBuf::from(dir);
    std::fs::create_dir_all(&dir).unwrap();
    for s in out {
        let w = |ext: &str, text: &str| {
            std::fs::write(dir.join(format!("{}.{ext}", s.name)), text).unwrap()
        };
        w("dcyc", &s.cyc);
        w("dfab", &s.fab);
        w("dcpu", &s.cpu);
        w("dwave", &s.wave);
        eprintln!(
            "{}: 68000 {:?}、E {:?}、Fabric {:?}",
            s.name, s.counts, s.ecounts, s.fcounts
        );
    }
}
