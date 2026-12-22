//! ES5503 の DOC サイクルごとの動きを 1 行ずつ出す。FPGA 版の HDL（hardware/fpga/common/es5503.v）の試験台
//! `es5503_tb.v` と同じ手順で、同じ形の行を書く（突き合わせは hardware/fpga/test_build.py）。
//!
//! `cargo run --release -p fc85-chips --example es5503_trace -- <手順> <波形> <出力>`
//!
//! - 手順：1 行に 1 つの DOC サイクル。32 bit の 16 進の語で、bit 31–24 A/D の入力、19 RES が Low、18 波形 RAM へ
//!   書く、17–16 ホストのアクセス（0 なし、1 書込み、2 読出し）、15–8 レジスタの番号（波形 RAM へ書くときは番地の
//!   上位）、7–0 値（書かないときは波形 RAM へ書く番地の下位と値の両方に使う）。
//! - 波形：64 KiB の 16 進の byte。
//! - 行：サイクル、読んだ値（なければ --）、CA、CSTRB̄ が Low か、SIG、IRQ̄ が Low か、読んだ波形の番地と値
//!   （なければ ----:--）。レジスタの崩れは止めておく（HDL にない）。
use fc85_chips::es5503::{Es5503, Slot, WaveBus};
use std::fmt::Write as _;
use std::io::Write as _;

struct Wave(Vec<u8>);

impl WaveBus for Wave {
    fn read_wave(&mut self, addr: u32) -> u8 {
        self.0[(addr & 0xFFFF) as usize]
    }
}

fn hex(path: &str) -> Vec<u32> {
    std::fs::read_to_string(path)
        .unwrap_or_else(|e| panic!("{path}：{e}"))
        .split_whitespace()
        .map(|w| u32::from_str_radix(w, 16).expect("16 進でない語"))
        .collect()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() != 4 {
        eprintln!("使い方：es5503_trace <手順> <波形> <出力>");
        std::process::exit(2);
    }
    let ops = hex(&args[1]);
    let mut wave = Wave(hex(&args[2]).into_iter().map(|v| v as u8).collect());
    wave.0.resize(0x1_0000, 0);
    let mut doc = Es5503::new();
    doc.set_decay(false);
    let mut out = String::new();
    for (n, op) in ops.iter().enumerate() {
        doc.set_ad_input((op >> 24) as u8);
        let (reg, v) = ((op >> 8) as u8, *op as u8);
        if op & 1 << 19 != 0 {
            doc.set_reset(true);
            doc.set_reset(false);
        }
        if op & 1 << 18 != 0 {
            wave.0[usize::from(reg) << 8 | usize::from(v)] = v;
        }
        let rd = match op >> 16 & 3 {
            1 => {
                doc.write(reg, v);
                "--".into()
            }
            2 => format!("{:02x}", doc.read(reg)),
            _ => "--".to_string(),
        };
        let t = doc.tick(&mut wave);
        let w = match t.slot {
            Slot::Osc { addr, wave, .. } => format!("{:04x}:{wave:02x}", addr & 0xFFFF),
            _ => "----:--".into(),
        };
        let _ = writeln!(
            out,
            "{n} {rd} {:x} {} {} {} {w}",
            t.channel,
            u8::from(t.strobe),
            t.sig,
            u8::from(t.irq)
        );
    }
    std::fs::File::create(&args[3])
        .and_then(|mut f| f.write_all(out.as_bytes()))
        .expect("出力を書けない");
}
