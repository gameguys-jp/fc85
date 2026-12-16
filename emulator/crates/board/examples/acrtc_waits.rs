//! 68000 から ACRTC への語のアクセスの T1 と待ちを、2CLK の位相ごとに出す。FPGA 版の HDL
//! （hardware/fpga/common/acrtc_cpu.v）の試験台 `acrtc_cpu_tb.v` と同じ形の行を書く（突き合わせは
//! hardware/fpga/test_build.py）。
//!
//! `cargo run --release -p fc85-board --example acrtc_waits -- <出力>`
//!
//! 1 行は「p T1 待ち」：p は S4 の縁の p 単位前に 2CLK の立上りがあること（0〜2815）、T1 は S4 の縁からの時刻
//! （単位は 1/15.12 GHz）。DMA に待たされないアクセス（`acrtc_timing`。DR-158）。
use fc85_board::console::acrtc_timing;
use fc85_core::time::{PERIOD_2CLK, PERIOD_8M};
use std::io::Write;

fn main() {
    let Some(path) = std::env::args().nth(1) else {
        eprintln!("使い方：acrtc_waits <出力>");
        std::process::exit(2);
    };
    let mut o = std::io::BufWriter::new(std::fs::File::create(path).expect("出力を作れない"));
    let s0 = 1_000_000 * PERIOD_8M;
    let s4 = s0 + 2 * PERIOD_8M;
    for p in 0..PERIOD_2CLK {
        let (t1, w) = acrtc_timing(s0, s4 - p);
        writeln!(o, "{p} {} {w}", t1 - s4).unwrap();
    }
}
