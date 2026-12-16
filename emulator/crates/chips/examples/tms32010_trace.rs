//! TMS32010 のマシンサイクルごとの動きを 1 行ずつ出す。FPGA 版の HDL（hardware/fpga/common/tms32010.v）の
//! 試験台 `tms32010_tb.v` と同じ手順で、同じ形の行を書く（突き合わせは hardware/fpga/test_build.py）。
//!
//! `cargo run --release -p fc85-chips --example tms32010_trace -- <プログラム> <サイクル数> <種> <出力>`
//!
//! - プログラム：16 進の語を 1 行に 1 つ（4096 語まで。足りない所は 0）。TBLW で書き換わる。
//! - サイクルごとに xorshift32 で 1 つ値 r を引き、RS・INT・BIO と IN の値をそこから決める。RS は初めの
//!   5 サイクルと、真ん中からの 5 サイクルで Low（変わったときだけ `set_rs` を呼ぶ。board 層と同じ）。
//!   INT は r の上位 6 bit が 0 のサイクルだけ Low（毎サイクル `set_int` を呼ぶ）。BIO は r の
//!   bit 0 が 1 なら Low。IN の値は r の bit 19〜4 にポートの番号を 12 bit 左に寄せて排他的論理和をとったもの。
//! - 行：サイクル、種類（Z RS、S 再開、X 命令、U 途中、N 割込み）、プログラムの読出し 2 つ、書込み、IN、OUT、
//!   BIO、と、そのサイクルの後の PC・ACC・P・T・AR0・AR1・状態語・スタック。最後にデータ RAM と未定義の数。
use fc85_chips::tms32010::{Bus, Cycle, Tms32010};
use std::fmt::Write as _;
use std::io::Write as _;

#[derive(Default)]
struct Ev {
    reads: Vec<u16>,
    write: Option<(u16, u16)>,
    port_in: Option<(u8, u16)>,
    port_out: Option<(u8, u16)>,
    bio: Option<bool>,
}

struct Board {
    prog: Vec<u16>,
    r: u32,
    ev: Ev,
}

impl Bus for Board {
    fn read_program(&mut self, addr: u16) -> u16 {
        self.ev.reads.push(addr);
        self.prog[usize::from(addr & 0x0FFF)]
    }
    fn write_program(&mut self, addr: u16, data: u16) {
        self.ev.write = Some((addr, data));
        self.prog[usize::from(addr & 0x0FFF)] = data;
    }
    fn port_in(&mut self, port: u8) -> u16 {
        let v = ((self.r >> 4) as u16) ^ (u16::from(port) << 12);
        self.ev.port_in = Some((port, v));
        v
    }
    fn port_out(&mut self, port: u8, data: u16) {
        self.ev.port_out = Some((port, data));
    }
    fn bio_low(&mut self) -> bool {
        let low = self.r & 1 != 0;
        self.ev.bio = Some(low);
        low
    }
}

fn xorshift(mut x: u32) -> u32 {
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    x
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() != 5 {
        eprintln!("使い方：tms32010_trace <プログラム> <サイクル数> <種> <出力>");
        std::process::exit(2);
    }
    let mut prog: Vec<u16> = std::fs::read_to_string(&args[1])
        .expect("プログラムを読めない")
        .lines()
        .filter_map(|l| l.split("//").next().unwrap().split_whitespace().next())
        .map(|w| u16::from_str_radix(w, 16).expect("16 進でない語"))
        .collect();
    prog.resize(4096, 0);
    let cycles: u64 = args[2].parse().expect("サイクル数");
    let seed: u32 = args[3].parse().expect("種");
    let mut dsp = Tms32010::new();
    let mut b = Board {
        prog,
        r: seed,
        ev: Ev::default(),
    };
    let mut out = String::new();
    // RS は変わったときだけ渡す（board 層の dsp.rs と同じ。電源投入の後の最初のサイクルで Low にする）
    let mut rs_prev = false;
    for n in 0..cycles {
        b.r = xorshift(b.r);
        let rs_low = n < 5 || (n >= cycles / 2 && n < cycles / 2 + 5);
        if rs_low != rs_prev {
            dsp.set_rs(rs_low);
            rs_prev = rs_low;
        }
        dsp.set_int(b.r >> 26 != 0);
        b.ev = Ev::default();
        let kind = match dsp.tick(&mut b) {
            Cycle::Reset => 'Z',
            Cycle::Restart => 'S',
            Cycle::Exec { .. } => 'X',
            Cycle::Busy => 'U',
            Cycle::Interrupt => 'N',
        };
        let e = &b.ev;
        let rd = |i: usize| e.reads.get(i).map_or("---".into(), |a| format!("{a:03x}"));
        let _ = write!(out, "{n} {kind} {} {} ", rd(0), rd(1));
        match e.write {
            Some((a, d)) => write!(out, "{a:03x}:{d:04x} "),
            None => write!(out, "---:---- "),
        }
        .unwrap();
        for io in [e.port_in, e.port_out] {
            match io {
                Some((p, d)) => write!(out, "{p}:{d:04x} "),
                None => write!(out, "-:---- "),
            }
            .unwrap();
        }
        match e.bio {
            Some(l) => write!(out, "{} ", u8::from(l)),
            None => write!(out, "- "),
        }
        .unwrap();
        let s = dsp.stack();
        let _ = writeln!(
            out,
            "{:03x} {:08x} {:08x} {:04x} {:04x} {:04x} {:04x} {:03x}{:03x}{:03x}{:03x}",
            dsp.pc(),
            dsp.acc(),
            dsp.p(),
            dsp.t(),
            dsp.ar(0),
            dsp.ar(1),
            dsp.status(),
            s[0],
            s[1],
            s[2],
            s[3]
        );
    }
    out.push_str("RAM");
    for a in 0..144u8 {
        let _ = write!(out, " {:04x}", dsp.data(a));
    }
    let _ = writeln!(out, "\nILLEGAL {:04x}", dsp.illegal_count() & 0xFFFF);
    std::fs::File::create(&args[4])
        .and_then(|mut f| f.write_all(out.as_bytes()))
        .expect("出力を書けない");
}
