//! HD63484 の描画の VRAM への書込みを、tick・番地・値の列で出す。FPGA 版の HDL（hardware/fpga/common/acrtc.v）
//! の試験台 `acrtc_tb.v` と同じ手順で、同じ形の行を書く（突き合わせは hardware/fpga/test_build.py）。
//!
//! `cargo run --release -p fc85-chips --example acrtc_writes -- <コマンドの列> <出力>`
//!
//! - コマンドの列：16 進の語を 1 行に 1 つ（`//` から後は注釈）。
//! - レジスタは BIOS の acrtc_init と同じに設定し、VRAM は番地から決まる値で埋めておく（読出しの値も確かめる）。
//! - tick ごとに、その tick の前に、WFR なら残りの語を 1 つ書く。
use fc85_chips::hd63484::{Hd63484, SR_WFR, Vram};
use std::io::Write;

struct Mem {
    m: Vec<u16>,
    log: Vec<(u64, u32, u16)>,
    now: u64,
}

impl Vram for Mem {
    fn read(&mut self, addr: u32) -> u16 {
        self.m[(addr & 0xFFFF) as usize]
    }
    fn write(&mut self, addr: u32, data: u16) {
        self.log.push((self.now, addr & 0xFFFF, data));
        self.m[(addr & 0xFFFF) as usize] = data;
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() != 3 {
        eprintln!("使い方：acrtc_writes <コマンドの列> <出力>");
        std::process::exit(2);
    }
    let words: Vec<u16> = std::fs::read_to_string(&args[1])
        .expect("コマンドの列を読めない")
        .lines()
        .filter_map(|l| l.split("//").next().unwrap().split_whitespace().next())
        .map(|w| u16::from_str_radix(w, 16).expect("16 進でない語"))
        .collect();
    let mut a = Hd63484::new();
    let mut m = Mem {
        m: (0..65536u32)
            .map(|i| (i.wrapping_mul(0x9E37) >> 3) as u16)
            .collect(),
        log: vec![],
        now: 0,
    };
    let reg = |a: &mut Hd63484, ar: u16, v: u16| {
        a.write(false, ar);
        a.write(true, v);
    };
    // BIOS の acrtc_init と同じ
    reg(&mut a, 0x02, 0x8200);
    for (ar, v) in [
        (0x82, 0xAA0D),
        (0x84, 0x127F),
        (0x86, 0x0106),
        (0x88, 0x2703),
        (0x8A, 0x00C0),
    ] {
        reg(&mut a, ar, v);
    }
    for (ar, v) in [(0xCA, 0x0040), (0xCC, 0x0000), (0xCE, 0x0000)] {
        reg(&mut a, ar, v);
    }
    reg(&mut a, 0x06, 0x4000);
    reg(&mut a, 0x02, 0x0200);
    reg(&mut a, 0x04, 0xC008);
    a.write(false, 0);
    let mut k = 0;
    let mut done_at = None;
    for t in 0..4_000_000u64 {
        if k < words.len() && a.status() & SR_WFR != 0 {
            a.write(true, words[k]);
            k += 1;
        }
        m.now = t;
        a.tick(&mut m);
        if k == words.len() && a.idle() {
            done_at = Some(t + 1);
            break;
        }
    }
    let mut o = std::io::BufWriter::new(std::fs::File::create(&args[2]).expect("出力を作れない"));
    for (t, ad, d) in &m.log {
        writeln!(o, "W {t} {ad:04x} {d:04x}").unwrap();
    }
    let (x, y) = a.cp();
    writeln!(o, "END {} CP {x} {y}", done_at.map_or(-1, |t| t as i64)).unwrap();
    println!(
        "書込み {}、終わり {:?}、CP ({x}, {y})",
        m.log.len(),
        done_at
    );
}
