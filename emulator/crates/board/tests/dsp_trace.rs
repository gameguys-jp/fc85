//! DSP 子基板（docs/spec/dspboard.md）の HDL の模型（tests/dspboard_hdl の dboard）に渡す記録（DR-176）。
//!
//! 環境変数 FC85_DSP_TRACE にフォルダを与えると、筋書きごとに `<名前>.dcpu`・`<名前>.dfab`・`<名前>.ddsp`・
//! `<名前>.dtrg`・`<名前>.dend`・`<名前>.dprog` を書く（`py tests/dspboard_hdl/run.py` が使う。FC85_DSP_QUICK を付けると
//! 短くする）。与えなければ、短く回して記録の作り方（筋書きが調べたいことを含むこと）だけを確かめる。
//!
//! 筋書き：68000 の代わりに、PRGBUS を待ってプログラムの窓から DSP のプログラム（`program`）と表の語を書き、RESET を
//! 解く。DSP は IN 2 で語ありを見てから Fabric の port 3 の語を IN 0 で読み、変えて、空きを見てから OUT 1 で port 4 に
//! 出す。拍のラッチを数えて表に書き（TBLW）、BIO が Low なら表を読む（TBLR）。コマンドは割込み（INT）で受けて IN 3 で
//! 読み、OUT 2 で答える：種類 0 は答えを返すだけ（TBLW で 0 番地にも書く）、1 は IN 0 を k＋1 回（空なら UNDERRUN）、
//! 2 は OUT 1 を k＋1 回と TBLW で 1 番地（満杯なら OVERRUN）、3 は表を TBLR で読む。68000 は Fabric のチャネル 0
//! （port 0 → 3）と 1（port 4 → 0）を同じ語数で動かし、bridge の窓（CTRL・STATUS・MAILBOX・RESPONSE の読み書き、外れた
//! 番地とバイト）とプログラムの窓（PRGBUS でないときとバイトはバスエラー）を乱数で叩く。合間に、チャネルが止まって
//! いるときに DSP の RESET（PRGBUS を待って表を書き直す。ときどき RESET 命令か、PRGBUS を待たずにすぐ解く短い RESET）と、
//! UNDERRUN・OVERRUN のコマンドを混ぜる。
//! port 3 は満杯にしない（回路は DSP の読出しがエミュレータより遅れるので、満杯の近くでは語を落としうる）。
//!
//! 形式（1 行に 1 つ、空白で区切る。番地とデータは 16 進、時刻とスロットは 10 進。時刻は core の単位）：
//! - `.dcpu`：`V 1` の後に、時刻の順に
//!   - `C <at> <番地> <DS> <RW> <種類> <n> <データ> <近> <IRQ>`：bridge（220000–220FFF）とプログラムの窓
//!     （280000–281FFF）の 68000 のバスサイクル（bports_trace.rs と同じ）。近は STATUS の読出しの bit のうち、
//!     エミュレータの値が読んだ時点（スロット K＋1 の終わり）の前後 `NEAR` に変わったものと、その間に `dips` が立つ
//!     もの（回路とは時刻がずれうるので、違ってよい）。IRQ は STATUS の読出しの時点の IRQ2（IRQ_EN と RESPONSE）で、近の bit 4 が立っていれば違ってよい。
//!   - `R <at>`：RESET 命令（at から 124 クロック）。
//! - `.dfab`：`V 1` の後に、スロットの順に `W <スロット> <データ>`（Fabric の port 3 の書込み）と
//!   `R <スロット> <データ>`（port 4 の読出し）。
//! - `.ddsp`：`V 1` の後に、命令サイクルごとに `D <時刻> <種類> <番地> <データ> <RS> <PRG> <INT> <BIO> <近>`。時刻は
//!   CLKOUT の頭（立下り）。種類は実チップのピンの動き：N なし（RS の間）、F プログラム RAM の読出し（MEN。値を
//!   比べる）、f 値を捨てる先読み（MEN。比べない）、I IN（DEN。番地はポート、値を比べる）、O OUT（WE）、W TBLW（WE）。
//!   エミュレータのコアは、命令のフェッチをその命令の最初のサイクルで、IN・OUT のポートと TBLR・TBLW の表の読み書きを
//!   実チップと同じサイクルで行う。実チップは次の命令を 1 サイクル前に読む（TMS32010.md §3.3）ので、実チップの
//!   サイクル j の MEN はコアのサイクル j＋1 のフェッチ、分岐の 2 語目はサイクル j のもの。どちらでもないサイクル
//!   （TBLR・TBLW・RET などの 1 サイクル目、割込みの前）は捨てる先読みにする。RS・PRG・INT・BIO はそのサイクルの
//!   ピン（1 で Low・PRGBUS・Low・Low）。近の bit 0〜5 は IN 2 の値の bit、bit 8 は BIO、bit 9 は INT で、エミュレータの
//!   値が前後 4 サイクルの間に変わったもの（拍のラッチの bit 6 は比べる）と、OUT 1・IN 0 の直後に回路の 67401 の
//!   IR・OR と PS1 が下がりうるもの（`dips`。dspboard.md §07 の差）。
//! - `.dtrg`：`V 1` の後に `B <時刻>`（音声クロックの拍。TRIGGER 3 はそこから 8 MHz の 2 クロック High）。
//! - `.dend`：`V 1`、`Z <CTRL> <CMD> <RSP> <UND> <OVR> <port 3 の語数>` と、port 4 に残った語を順に `Y <語>`。
//! - `.dprog`：終わりのプログラム RAM（4096 語。$readmemh の形）。

use fc85_board::console::System;
use fc85_board::dsp::{BioSel, BusOp, DspCycle, DspTrace, PROG_WORDS};
use fc85_board::fabric::{Dir, SlotRecord};
use fc85_chips::hd68000::{Bus, BusReply, Size};
use fc85_chips::tms32010::Cycle;
use fc85_core::time::{PERIOD_DSP, SLOT, Time};
use std::collections::HashMap;
use std::fmt::Write as _;

const BRIDGE: u32 = 0x22_0000;
const PROG: u32 = 0x28_0000;
const FABRIC: u32 = 0x25_0000;
const AUDIO_N: u32 = 0x25_0102;

/// 比べる時点の前後（core の時刻）。回路とエミュレータの時刻のずれ（DSP の時計の位相、2 つの時計の間の受け渡し、
/// Fabric の SI・SO の時刻、68000 の読む時刻）より長く取る。
const NEAR: Time = 4 * PERIOD_DSP;

fn window(addr: u32) -> bool {
    addr & 0xFF_F000 == BRIDGE || addr & 0xFF_E000 == PROG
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

// ---------------------------------------------------------------- DSP のプログラム

/// 命令の語、ラベルの番地、ラベル。
#[derive(Clone, Copy)]
enum A {
    W(u16),
    To(&'static str),
    At(&'static str),
}
use A::{At, To, W};

fn assemble(src: &[A]) -> Vec<u16> {
    let mut labels = HashMap::new();
    let mut pc = 0u16;
    for a in src {
        match a {
            At(l) => {
                labels.insert(*l, pc);
            }
            _ => pc += 1,
        }
    }
    src.iter()
        .filter_map(|a| match a {
            W(w) => Some(*w),
            To(l) => Some(labels[l]),
            At(_) => None,
        })
        .collect()
}

// データ RAM（ページ 0）
const S: u16 = 0;
const X: u16 = 1;
const Y: u16 = 2;
const ONE: u16 = 3;
const TWO: u16 = 4;
const CMDW: u16 = 5;
const TY: u16 = 6;
const K: u16 = 7;
const SLO: u16 = 8;
const SHI: u16 = 9;
const RESP: u16 = 10;
const MASK: u16 = 11;
const TB: u16 = 12;
const TV: u16 = 13;
const MTICK: u16 = 14;
const TICKS: u16 = 15;
const M7FF: u16 = 16;
const M800: u16 = 17;
const TMP: u16 = 18;

// TMS32010 の命令（台帳 TMS32010.md §2・付録の符号。直接番地）
const fn add(d: u16) -> A {
    W(d)
}
const fn sub(d: u16) -> A {
    W(0x1000 | d)
}
const fn lac(d: u16) -> A {
    W(0x2000 | d)
}
const fn lac8(d: u16) -> A {
    W(0x2800 | d)
}
const fn lar1(d: u16) -> A {
    W(0x3900 | d)
}
const fn inp(d: u16, port: u16) -> A {
    W(0x4000 | port << 8 | d)
}
const fn out(d: u16, port: u16) -> A {
    W(0x4800 | port << 8 | d)
}
const fn sacl(d: u16) -> A {
    W(0x5000 | d)
}
const fn sach(d: u16, shift: u16) -> A {
    W(0x5800 | shift << 8 | d)
}
const fn adds(d: u16) -> A {
    W(0x6100 | d)
}
const fn zalh(d: u16) -> A {
    W(0x6500 | d)
}
const fn zals(d: u16) -> A {
    W(0x6600 | d)
}
const fn tblr(d: u16) -> A {
    W(0x6700 | d)
}
const fn xor(d: u16) -> A {
    W(0x7800 | d)
}
const fn and(d: u16) -> A {
    W(0x7900 | d)
}
const fn or(d: u16) -> A {
    W(0x7A00 | d)
}
const fn tblw(d: u16) -> A {
    W(0x7D00 | d)
}
const fn lack(k: u16) -> A {
    W(0x7E00 | k)
}
const LARP1: A = W(0x6881);
const LDPK0: A = W(0x6E00);
const ZAC: A = W(0x7F89);
const EINT: A = W(0x7F82);
const RET: A = W(0x7F8D);
const B: A = W(0xF900);
const BZ: A = W(0xFF00);
const BIOZ: A = W(0xF600);
const BANZ: A = W(0xF400);

fn program() -> Vec<u16> {
    assemble(&[
        B,
        To("init"),
        // 割込みは 2 番地
        B,
        To("isr"),
        At("init"),
        LDPK0,
        lack(1),
        sacl(ONE),
        lack(2),
        sacl(TWO),
        lack(0x40),
        sacl(MTICK),
        sacl(TMP),
        lac8(TMP),
        sub(ONE),
        sacl(MASK),
        lack(8),
        sacl(TMP),
        lac8(TMP),
        sacl(M800),
        sacl(TB),
        sub(ONE),
        sacl(M7FF),
        ZAC,
        sacl(TICKS),
        sacl(Y),
        EINT,
        At("loop"),
        inp(S, 2),
        // 拍：数えて表に書く
        lac(S),
        and(MTICK),
        BZ,
        To("no_tick"),
        lac(TICKS),
        add(ONE),
        sacl(TICKS),
        lac(TB),
        tblw(TICKS),
        lac(TB),
        add(ONE),
        and(M7FF),
        or(M800),
        sacl(TB),
        At("no_tick"),
        // 語あり：読んで変え、空きを待って出す
        lac(S),
        and(ONE),
        BZ,
        To("no_input"),
        inp(X, 0),
        lac(X),
        add(X),
        xor(TICKS),
        sacl(Y),
        At("wait_space"),
        inp(S, 2),
        lac(S),
        and(TWO),
        BZ,
        To("wait_space"),
        out(Y, 1),
        At("no_input"),
        BIOZ,
        To("bio"),
        B,
        To("loop"),
        At("bio"),
        lac(TB),
        tblr(TV),
        lac(TV),
        add(ONE),
        sacl(TV),
        B,
        To("loop"),
        // 割込み：ACC を残し、コマンドを読んで答える
        At("isr"),
        sacl(SLO),
        sach(SHI, 0),
        inp(CMDW, 3),
        zals(CMDW),
        sach(TY, 2),
        zals(CMDW),
        and(MASK),
        sacl(K),
        lac(TY),
        BZ,
        To("echo"),
        sub(ONE),
        BZ,
        To("under"),
        sub(ONE),
        BZ,
        To("over"),
        lac(K),
        and(M7FF),
        or(M800),
        tblr(RESP),
        B,
        To("respond"),
        At("echo"),
        lac(CMDW),
        xor(TICKS),
        sacl(RESP),
        ZAC,
        tblw(RESP),
        B,
        To("respond"),
        At("under"),
        lar1(K),
        LARP1,
        At("u_loop"),
        inp(X, 0),
        BANZ,
        To("u_loop"),
        lac(X),
        sacl(RESP),
        B,
        To("respond"),
        At("over"),
        lar1(K),
        LARP1,
        At("o_loop"),
        lac(Y),
        add(ONE),
        sacl(Y),
        out(Y, 1),
        BANZ,
        To("o_loop"),
        lack(1),
        tblw(Y),
        lac(K),
        sacl(RESP),
        At("respond"),
        out(RESP, 2),
        zalh(SHI),
        adds(SLO),
        EINT,
        RET,
    ])
}

// ---------------------------------------------------------------- 68000 の代わり

/// 記録の 68000 のバスサイクル。
struct Cpu {
    at: u64,
    addr: u32,
    ds: u8,
    read: bool,
    kind: char,
    n: u32,
    data: u16,
    /// STATUS の読出しなら、エミュレータが値を決めた時刻（スロット K＋1 の終わり）。
    status_at: Option<Time>,
    irq: bool,
}

enum CpuRec {
    C(Cpu),
    R(u64),
}

/// 数：読出し、書込み、バスエラー、STATUS の読出し、RESPONSE の読出し、MAILBOX の書込み、CTRL の書込み、
/// プログラムの窓の書込み、DSP の RESET、RESET 命令、チャネルの始め、UNDERRUN・OVERRUN のコマンド、短い RESET。
#[derive(Default)]
struct Log {
    cpu: Vec<CpuRec>,
    counts: [u64; 13],
}

impl Log {
    fn cycle(&mut self, sys: &System, at: u64, addr: u32, size: Size, w: Option<u16>, r: BusReply) {
        let addr = addr & 0xFF_FFFF;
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
        let status = kind == 'D' && w.is_none() && addr == BRIDGE + 2;
        self.counts[match (kind, w) {
            ('B', _) => 2,
            (_, None) => 0,
            _ => 1,
        }] += 1;
        if status {
            self.counts[3] += 1;
        }
        if kind == 'D' {
            match (addr, w) {
                (0x22_0006, None) => self.counts[4] += 1,
                (0x22_0004, Some(_)) => self.counts[5] += 1,
                (0x22_0000, Some(_)) => self.counts[6] += 1,
                (a, Some(_)) if a >= PROG => self.counts[7] += 1,
                _ => {}
            }
        }
        self.cpu.push(CpuRec::C(Cpu {
            at,
            addr,
            ds,
            read: w.is_none(),
            kind,
            n,
            data,
            status_at: status.then_some((at / 2 + 2) * SLOT),
            irq: sys.dsp_irq_en && sys.ports.dsp.irq(),
        }));
    }
}

struct Drv<'a> {
    sys: &'a mut System,
    log: &'a mut Log,
    rng: Rng,
    at: u64,
    /// CTRL.RESET が 0。
    running: bool,
    /// RESET を解いた時刻（CPU クロック）。
    started: u64,
    bsel: u16,
    ie: bool,
}

impl Drv<'_> {
    fn cycle(&mut self, addr: u32, size: Size, w: Option<u16>) -> BusReply {
        let gap = self.rng.next(3);
        self.cycle_gap(addr, size, w, gap)
    }

    /// バスサイクルの後に `gap` クロック空けて次へ。
    fn cycle_gap(&mut self, addr: u32, size: Size, w: Option<u16>, gap: u64) -> BusReply {
        let r = match w {
            Some(v) => self.sys.write(self.at, addr, 5, size, v),
            None => self.sys.read(self.at, addr, 5, size),
        };
        if window(addr) {
            self.log.cycle(self.sys, self.at, addr, size, w, r);
        }
        let len = match r {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        let to = self.at + u64::from(len) + gap;
        self.advance(to);
        r
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self.cycle(addr, Size::Word, Some(v));
        assert!(matches!(r, BusReply::Ok { .. }), "{addr:#x}: {r:?}");
    }

    fn rw(&mut self, addr: u32) -> u16 {
        match self.cycle(addr, Size::Word, None) {
            BusReply::Ok { data, .. } => data,
            r => panic!("{addr:#x}: {r:?}"),
        }
    }

    fn berr(&mut self, addr: u32, size: Size, w: Option<u16>) {
        let r = self.cycle(addr, size, w);
        assert!(matches!(r, BusReply::BusError { .. }), "{addr:#x}: {r:?}");
    }

    fn status(&mut self) -> u16 {
        self.rw(BRIDGE + 2)
    }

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

    fn busy(&mut self, ch: usize) -> bool {
        self.sys.sync(self.at);
        self.sys.fabric.status(ch) & 0x01 != 0
    }

    /// 両方のチャネルが止まり、DSP の 2 つの FIFO が空か。
    fn calm(&mut self) -> bool {
        !self.busy(0)
            && !self.busy(1)
            && self.sys.ports.dsp_in.is_empty()
            && self.sys.ports.dsp_out.is_empty()
    }

    /// 両方のチャネルが止まるまで待つ（止まらなければ false）。
    fn quiet(&mut self) -> bool {
        for _ in 0..400 {
            if !self.busy(0) && !self.busy(1) {
                return true;
            }
            self.idle(16);
        }
        false
    }

    fn ctrl(&self, reset: bool) -> u16 {
        u16::from(reset) | self.bsel << 1 | u16::from(self.ie) << 3
    }

    /// PRGBUS を待ち（STATUS の bit 0）、回路の同期化の分だけ待つ。
    fn wait_prgbus(&mut self) {
        for _ in 0..200 {
            if self.status() & 1 != 0 {
                self.idle(4);
                return;
            }
            self.idle(2);
        }
        panic!("PRGBUS が出ない");
    }

    /// RESET を解く（BIOSEL と IRQ_EN は乱数）。
    fn start_dsp(&mut self) {
        self.bsel = self.rng.next(4) as u16;
        self.ie = self.rng.next(4) != 0;
        let v = self.ctrl(false);
        self.ww(BRIDGE, v);
        self.running = true;
        self.started = self.at;
    }
}

/// チャネル `ch`（0：port 0 → 3、1：port 4 → 0）を `n` 語動かす。
fn start_channel(d: &mut Drv, ch: u32, n: u16) {
    let f = FABRIC + 0x40 * ch;
    let regs = if ch == 0 {
        let sa = d.rng.next(0x7000) as u16 & !1;
        [
            (0x00, 0),
            (0x02, 3),
            (0x06, sa),
            (0x0A, 0),
            (0x0C, n),
            (0x0E, 2),
            (0x10, 0),
            (0x12, 1),
            (0x14, 0xFFFF),
            (0x16, 0),
            (0x18, 0),
            (0x1A, 0),
            (0x1C, 1),
        ]
    } else {
        let da = 0x8000 + (d.rng.next(0x7000) as u16 & !1);
        [
            (0x00, 4),
            (0x02, 0),
            (0x06, 0),
            (0x0A, da),
            (0x0C, n),
            (0x0E, 0),
            (0x10, 2),
            (0x12, 1),
            (0x14, 0xFFFF),
            (0x16, 0),
            (0x18, 0),
            (0x1A, 0),
            (0x1C, 1),
        ]
    };
    for (off, v) in regs {
        d.ww(f + off, v);
    }
    d.log.counts[10] += 1;
}

/// PRGBUS の間：プログラムを書き（`prog` があれば）、表の語をいくつか書き、読み返す。バイトはバスエラー。
fn load(d: &mut Drv, prog: Option<&[u16]>) {
    if let Some(prog) = prog {
        for (i, &w) in prog.iter().enumerate() {
            d.ww(PROG + 2 * i as u32, w);
        }
    }
    let n = 8 + d.rng.next(16);
    for _ in 0..n {
        let a = 0x800 + d.rng.next(0x800) as u32;
        let v = d.rng.next(0x1_0000) as u16;
        d.ww(PROG + 2 * a, v);
    }
    for _ in 0..6 {
        let a = d.rng.next(0x1000) as u32;
        d.rw(PROG + 2 * a);
    }
    let a = PROG + 2 * d.rng.next(0x1000) as u32 + d.rng.next(2) as u32;
    let w = (d.rng.next(2) == 0).then(|| d.rng.next(0x100) as u16);
    d.berr(a, Size::Byte, w);
}

/// DSP の RESET：止めて PRGBUS を待ち、表を書き直して解く。ときどき RESET 命令（CTRL を既定に戻す）。
fn dsp_reset(d: &mut Drv) {
    if !d.quiet() {
        return;
    }
    d.idle(60);
    if !d.calm() {
        return;
    }
    let short = d.log.counts[12] == 0 || d.rng.next(3) == 0;
    let v = d.ctrl(true);
    d.running = false;
    d.log.counts[8] += 1;
    if short {
        // 短い RESET：PRGBUS を待たずにすぐ解く。2 つの書込みの間は 5〜7 クロック（3〜4.4 サイクル）で、RS の L を
        // 5 サイクル以上に延ばす DRS の数を見る。最初の 1 回はいつもこれ
        d.log.counts[12] += 1;
        let gap = d.rng.next(2);
        d.cycle_gap(BRIDGE, Size::Word, Some(v), gap);
        d.start_dsp();
        return;
    }
    d.ww(BRIDGE, v);
    d.wait_prgbus();
    if d.rng.next(2) == 0 {
        // RESET 命令は S0 の縁（2at）から 124 クロック
        let at = d.at + 4;
        d.idle(4);
        d.sys.reset_out(at);
        d.log.cpu.push(CpuRec::R(at));
        d.log.counts[9] += 1;
        let n = 124 + d.rng.next(4);
        d.idle(n);
        d.bsel = 0;
        d.ie = false;
        d.rw(BRIDGE);
    }
    load(d, None);
    d.start_dsp();
}

/// コマンドを 1 つ進める：応答があれば読み、COMMAND が 0 ならコマンド（種類 0 か 3）を書く。
fn command(d: &mut Drv) {
    let s = d.status();
    if s & 0x10 != 0 {
        d.rw(BRIDGE + 6);
    } else if s & 0x08 == 0 {
        let v = if d.rng.next(3) == 0 {
            0xC000 | d.rng.next(0x800) as u16
        } else {
            d.rng.next(0x4000) as u16
        };
        d.ww(BRIDGE + 4, v);
    }
}

/// チャネルを止めた間の UNDERRUN（種類 1）か OVERRUN（種類 2）のコマンド。OVERRUN の後は port 4 をチャネル 1 で空ける。
fn starve(d: &mut Drv) {
    if !d.running || !d.quiet() {
        return;
    }
    // 主の流れが最後の語を出し終わるまで
    d.idle(120);
    if !d.calm() {
        return;
    }
    // 前のコマンドを片付ける
    for _ in 0..50 {
        let s = d.status();
        if s & 0x10 != 0 {
            d.rw(BRIDGE + 6);
        } else if s & 0x08 == 0 {
            break;
        }
        d.idle(8);
    }
    if d.status() & 0x18 != 0 {
        return;
    }
    let over = d.rng.next(2) == 0;
    let v = if over {
        0x8000 | (64 + d.rng.next(8) as u16)
    } else {
        0x4000 | d.rng.next(6) as u16
    };
    d.ww(BRIDGE + 4, v);
    d.log.counts[11] += 1;
    let mut answered = false;
    for _ in 0..400 {
        if d.status() & 0x10 != 0 {
            answered = true;
            break;
        }
        d.idle(8);
    }
    assert!(answered, "コマンド {v:04X} に答えない");
    d.rw(BRIDGE + 6);
    let n = d.sys.ports.dsp_out.len() as u16;
    if n > 0 {
        start_channel(d, 1, n);
        d.quiet();
    }
    if d.rng.next(2) == 0 {
        d.ww(BRIDGE + 2, 0x60);
    }
}

/// bridge の窓のほかのアクセス。
fn bridge_misc(d: &mut Drv) {
    match d.rng.next(7) {
        0 => {
            d.rw(BRIDGE);
        }
        1 => {
            d.bsel = d.rng.next(4) as u16;
            d.ie = d.rng.next(4) != 0;
            let v = d.ctrl(!d.running) | (d.rng.next(0x1000) as u16) << 4;
            d.ww(BRIDGE, v);
        }
        2 => {
            d.rw(BRIDGE + 4);
        }
        3 => {
            let v = d.rng.next(0x1_0000) as u16;
            d.ww(BRIDGE + 6, v);
        }
        4 => {
            let v = d.rng.next(0x1_0000) as u16;
            d.ww(BRIDGE + 2, v);
        }
        _ => {
            d.status();
        }
    }
}

/// バスエラーになるアクセス。
fn bus_error(d: &mut Drv) {
    let w = (d.rng.next(2) == 0).then(|| d.rng.next(0x1_0000) as u16);
    match d.rng.next(4) {
        0 => {
            let a = BRIDGE + d.rng.next(8) as u32;
            d.berr(a, Size::Byte, w.map(|v| v & 0xFF));
        }
        1 => {
            let offs = [
                0x08, 0x0A, 0x0C, 0x0E, 0x10, 0x16, 0x1E, 0x20, 0x40, 0x80, 0x100, 0x800,
            ];
            let a = BRIDGE + offs[d.rng.next(offs.len() as u64) as usize];
            d.berr(a, Size::Word, w);
        }
        2 if d.running && d.at > d.started + 16 => {
            let a = PROG + 2 * d.rng.next(0x1000) as u32;
            d.berr(a, Size::Word, w);
        }
        _ => {
            let a = (PROG + d.rng.next(0x2000) as u32) | 1;
            d.berr(a, Size::Byte, w.map(|v| v & 0xFF));
        }
    }
}

/// 1 つの筋書きの記録。
struct Scenario {
    name: &'static str,
    cpu: String,
    fab: String,
    dsp: String,
    trg: String,
    end: String,
    prog: String,
    counts: [u64; 13],
    /// 数：Fabric の port 3 の書込み、port 4 の読出し、割込み、IN 2、TBLR、TBLW、UNDERRUN、OVERRUN、拍。
    dcounts: [u64; 9],
}

/// 前後 `NEAR` の間に `f` の値が変わった bit。
fn changed(cs: &[DspCycle], at: Time, f: impl Fn(&DspCycle) -> u16) -> u16 {
    let lo = cs.partition_point(|c| c.t + NEAR < at);
    let hi = cs.partition_point(|c| c.t <= at + NEAR);
    let (mut any, mut all) = (0, !0);
    for c in &cs[lo.saturating_sub(1)..hi] {
        let v = f(c);
        any |= v;
        all &= v;
    }
    any & !all
}

/// サイクル j で、回路の IN 2 の bit が OUT 1・IN 0 の後の少しの間だけエミュレータと違いうるもの（dspboard.md §07）。
/// OUT 1 の後は PS1 が立ってから SI4 の 1 サイクルの間 67401 の IR が下がるので、前の 4 サイクルに OUT 1 があれば
/// bit 1（出力に空き）。IN 0 の間は SO3 で OR が下がるので、前の 3 サイクルに IN 0 があれば bit 0（入力に語あり）。
fn dips(cs: &[DspCycle], j: usize) -> u16 {
    let mut m = 0;
    for (k, c) in cs[j.saturating_sub(4)..j].iter().rev().enumerate() {
        for op in c.ops.iter().flatten() {
            match *op {
                BusOp::Out { port: 1, .. } => m |= 0x02,
                BusOp::In { port: 0, .. } if k < 3 => m |= 0x01,
                _ => {}
            }
        }
    }
    m
}

/// 時刻 at の前後 `NEAR` のサイクルの `dips`。
fn dips_around(cs: &[DspCycle], at: Time) -> u16 {
    let lo = cs.partition_point(|c| c.t + NEAR < at);
    let hi = cs.partition_point(|c| c.t <= at + NEAR);
    (lo.saturating_sub(1)..hi).fold(0, |m, j| m | dips(cs, j))
}

/// 68000 の STATUS の bit（PRGBUS と IN 2 の bit 0〜5 を 1 つ上げたもの）。
fn status68(c: &DspCycle) -> u16 {
    u16::from(c.prgbus) | (c.status & 0x3F) << 1
}

/// 実チップのサイクル j のピンの動き（頭の注）。
fn pins(cs: &[DspCycle], j: usize, next_pc: u16) -> (char, u16, u16) {
    let c = &cs[j];
    let fetch_next = || match cs.get(j + 1) {
        Some(DspCycle {
            cycle: Cycle::Exec { .. },
            ops: [Some(BusOp::Read { addr, data }), _],
            ..
        }) => ('F', *addr, *data),
        _ => ('f', next_pc, 0),
    };
    if c.cycle == Cycle::Reset {
        return ('N', 0, 0);
    }
    for op in c.ops.iter().flatten() {
        match *op {
            BusOp::In { port, data } => return ('I', u16::from(port), data),
            BusOp::Out { port, data } => return ('O', u16::from(port), data),
            _ => {}
        }
    }
    match (c.cycle, c.ops) {
        (Cycle::Busy, [Some(BusOp::Read { addr, data }), _]) => ('F', addr, data),
        (Cycle::Busy, [Some(BusOp::Write { addr, data }), _]) => ('W', addr, data),
        (Cycle::Exec { .. }, [_, Some(BusOp::Read { addr, data })]) => ('F', addr, data),
        _ => fetch_next(),
    }
}

fn random_dsp(name: &'static str, seed: u64, len: u64) -> Scenario {
    let mut rng = Rng(seed);
    let mut sys = System::new();
    for b in sys.ports.staging.iter_mut() {
        *b = rng.next(0x100) as u8;
    }
    sys.ports.dsp.trace = Some(DspTrace::default());
    sys.slot_trace = Some(Vec::new());
    let prog = program();
    let mut log = Log::default();
    {
        let mut d = Drv {
            sys: &mut sys,
            log: &mut log,
            rng,
            at: 0,
            running: false,
            started: 0,
            bsel: 0,
            ie: false,
        };
        d.advance(8);
        // 拍は 8 MHz の 6〜45 クロックごと（TRIGGER 3 の High は 2 クロック）
        let n = 6 + d.rng.next(40) as u16;
        d.ww(AUDIO_N, n);
        d.wait_prgbus();
        load(&mut d, Some(&prog));
        d.start_dsp();
        let end = d.at + len;
        while d.at < end {
            match d.rng.next(1000) {
                0..=59 => {
                    if d.running && d.calm() {
                        let n = 1 + d.rng.next(40) as u16;
                        start_channel(&mut d, 0, n);
                        start_channel(&mut d, 1, n);
                    }
                }
                60..=179 => command(&mut d),
                180..=259 => {
                    d.status();
                }
                260..=309 => bridge_misc(&mut d),
                310..=339 => bus_error(&mut d),
                340..=351 => dsp_reset(&mut d),
                352..=371 => starve(&mut d),
                _ => {
                    let n = 1 + d.rng.next(40);
                    d.idle(n);
                }
            }
        }
        assert!(d.quiet(), "チャネルが止まらない");
        if d.status() & 0x10 != 0 {
            d.rw(BRIDGE + 6);
        }
        d.idle(40);
    }
    let cs = sys.ports.dsp.trace.take().unwrap();
    let cycles = &cs.cycles;
    // 68000
    let mut cpu = String::from("V 1\n");
    for r in &log.cpu {
        match r {
            CpuRec::C(c) => {
                let near = c.status_at.map_or(0, |e| {
                    changed(cycles, e, status68) | dips_around(cycles, e) << 1
                });
                writeln!(
                    cpu,
                    "C {} {:06X} {} {} {} {} {:04X} {:02X} {}",
                    c.at,
                    c.addr,
                    c.ds,
                    u8::from(c.read),
                    c.kind,
                    c.n,
                    c.data,
                    near,
                    u8::from(c.irq)
                )
                .unwrap();
            }
            CpuRec::R(at) => writeln!(cpu, "R {at}").unwrap(),
        }
    }
    // Fabric
    let mut fab = String::from("V 1\n");
    let mut dcounts = [0; 9];
    for rec in sys.slot_trace.take().unwrap() {
        let SlotRecord {
            slot,
            access: Some(a),
            access_done: true,
            ..
        } = rec
        else {
            continue;
        };
        match (a.port, a.dir) {
            (3, Dir::Write) => {
                dcounts[0] += 1;
                writeln!(fab, "W {slot} {:04X}", a.data).unwrap();
            }
            (4, Dir::Read) => {
                dcounts[1] += 1;
                writeln!(fab, "R {slot} {:04X}", a.data).unwrap();
            }
            _ => {}
        }
    }
    // DSP
    let mut dsp = String::from("V 1\n");
    let mut next_pc = 0u16;
    for (j, c) in cycles.iter().enumerate() {
        let (k, addr, data) = pins(cycles, j, next_pc);
        let lo = j.saturating_sub(4);
        let hi = (j + 5).min(cycles.len());
        let mut near = 0u16;
        let w = &cycles[lo..hi];
        let dip = dips(cycles, j);
        if k == 'I' && addr == 2 {
            dcounts[3] += 1;
            let any = w.iter().fold(0, |a, x| a | (x.status & 0x3F));
            let all = w.iter().fold(0x3F, |a, x| a & x.status);
            near |= any & !all | dip;
        }
        let bio_dip = match c.bio_sel {
            BioSel::InputReady => dip & 0x01,
            BioSel::OutputSpace => dip & 0x02,
            _ => 0,
        };
        if bio_dip != 0 || w.iter().any(|x| x.bio_low != c.bio_low) {
            near |= 0x100;
        }
        if w.iter().any(|x| x.int_low != c.int_low) {
            near |= 0x200;
        }
        match (c.cycle, k) {
            (Cycle::Interrupt, _) => dcounts[2] += 1,
            (Cycle::Busy, 'F') => dcounts[4] += 1,
            (Cycle::Busy, 'W') => dcounts[5] += 1,
            _ => {}
        }
        if let Cycle::Exec { pc, .. } = c.cycle {
            let two = matches!(c.ops[1], Some(BusOp::Read { .. }));
            next_pc = (pc + 1 + u16::from(two)) & 0x0FFF;
        }
        let b = u8::from;
        writeln!(
            dsp,
            "D {} {k} {addr:03X} {data:04X} {} {} {} {} {near:03X}",
            c.t,
            b(c.rs_low),
            b(c.prgbus),
            b(c.int_low),
            b(c.bio_low)
        )
        .unwrap();
    }
    let p = &sys.ports;
    dcounts[6] = p.dsp.io.underruns;
    dcounts[7] = p.dsp.io.overruns;
    dcounts[8] = cs.beats.len() as u64;
    let mut trg = String::from("V 1\n");
    for b in &cs.beats {
        writeln!(trg, "B {b}").unwrap();
    }
    let c = p.dsp.ctrl();
    let bsel = match c.bio {
        fc85_board::dsp::BioSel::InputReady => 0,
        fc85_board::dsp::BioSel::OutputSpace => 1,
        fc85_board::dsp::BioSel::Mailbox => 2,
        fc85_board::dsp::BioSel::AudioTick => 3,
    };
    let io = &p.dsp.io;
    let b = u8::from;
    let mut end = format!(
        "V 1\nZ {:X} {} {} {} {} {}\n",
        u16::from(c.reset) | bsel << 1 | u16::from(sys.dsp_irq_en) << 3,
        b(io.command),
        b(io.responded),
        b(io.underrun),
        b(io.overrun),
        p.dsp_in.len()
    );
    let mut out = p.dsp_out.clone();
    while out.or() {
        writeln!(end, "Y {:04X}", out.shift_out()).unwrap();
    }
    let mut prog = String::new();
    for w in &p.dsp.prog[..PROG_WORDS] {
        writeln!(prog, "{w:04X}").unwrap();
    }
    Scenario {
        name,
        cpu,
        fab,
        dsp,
        trg,
        end,
        prog,
        counts: log.counts,
        dcounts,
    }
}

#[test]
fn dsp_traces() {
    let dir = std::env::var_os("FC85_DSP_TRACE");
    let quick = dir.is_none() || std::env::var_os("FC85_DSP_QUICK").is_some();
    let len = if quick { 16_000 } else { 64_000 };
    let mut out = Vec::new();
    for (name, seed) in [
        ("random_dsp", 0xD5B0_1985_3201_0001_u64),
        ("random_dsp2", 0x7E53_2010_0BD0_0002),
    ] {
        out.push(random_dsp(name, seed, len));
    }
    for s in &out {
        let c = &s.counts;
        let f = &s.dcounts;
        let n = if quick { 1 } else { 4 };
        assert!(
            c[0] > 100 * n
                && c[1] > 80 * n
                && c[2] >= 3 * n
                && c[3] > 80 * n
                && c[4] > 10 * n
                && c[5] > 10 * n
                && c[7] > 100
                && c[8] >= 1
                && c[11] >= 1
                && c[12] >= 1
                && f[0] > 50 * n
                && f[1] > 50 * n
                && f[2] > 10 * n
                && f[3] > 200 * n
                && f[4] > 5 * n
                && f[5] > 5 * n
                && f[8] > 100 * n,
            "{}: 68000 {c:?}、DSP {f:?}",
            s.name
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
        w("dcpu", &s.cpu);
        w("dfab", &s.fab);
        w("ddsp", &s.dsp);
        w("dtrg", &s.trg);
        w("dend", &s.end);
        w("dprog", &s.prog);
        eprintln!("{}: 68000 {:?}、DSP {:?}", s.name, s.counts, s.dcounts);
    }
}
