//! フレームごとの画面の CRC：FPGA 版（hardware/fpga、docs/impl/fpga.md）が USB シリアルに出す値と突き合わせる。
//! Boot ROM と文字 ROM（と、与えればカートリッジ。DOC 子基板はなし）で動かし、表示の範囲 256×192 の色（0RGB の
//! 12 bit を 16 bit の語にしたもの）を、左上から 1 ラインずつ CRC-32（多項式 04C11DB7、上の bit から、初めは
//! FFFFFFFF、反転なし）にかけ、フレームの番号とともに出す。FPGA の common/frame_crc.v と同じ数え方。リポジトリの根で
//! `cargo run --release --manifest-path emulator/Cargo.toml -p fc85-api --example frame_crc -- [フレーム数] [カートリッジ]`
//!
//! MIDI（FPGA の模擬の `sim.py --midi`）：環境変数 FC85_MIDI_IN のファイルの行「68000 のクロック byte（16 進）」を
//! 始めに MIDI IN の線に置き、FC85_MIDI_OUT があれば、ACIA が送り終えた byte を同じ形の行で書く（クロックは
//! 送り終えた時刻）。
use std::io::Write;

use fc85_api::{Area, Config, Machine};

fn crc_word(mut c: u32, d: u16) -> u32 {
    for k in (0..16).rev() {
        let bit = ((c >> 31) ^ u32::from(d >> k)) & 1;
        c <<= 1;
        if bit != 0 {
            c ^= 0x04C1_1DB7;
        }
    }
    c
}

/// 1 µs の 68000 のクロック。
const CPU_CLOCKS_PER_US: u64 = 8;

fn main() {
    let frames: u64 = std::env::args()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(120);
    let boot = std::fs::read("firmware/boot/build/boot.bin").expect("firmware/boot/build/boot.bin");
    let chars =
        std::fs::read("firmware/charrom/build/char.bin").expect("firmware/charrom/build/char.bin");
    let cart = std::env::args()
        .nth(2)
        .map(|p| std::fs::read(&p).unwrap_or_else(|e| panic!("{p}：{e}")));
    let config = Config {
        boot: Some(boot),
        chars: Some(chars),
        cart,
        doc: false,
        bends: vec![],
        line: true,
    };
    let mut m = Machine::new(config).expect("組立て");
    if let Ok(p) = std::env::var("FC85_MIDI_IN") {
        let text = std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{p}：{e}"));
        for line in text.lines() {
            let mut w = line.split_whitespace();
            if let (Some(t), Some(b)) = (w.next(), w.next()) {
                let t: u64 = t.parse().unwrap_or_else(|e| panic!("{p}：{line}：{e}"));
                let b = u8::from_str_radix(b, 16).unwrap_or_else(|e| panic!("{p}：{line}：{e}"));
                m.midi_in_at(t, &[b]);
            }
        }
    }
    let mut midi_out = std::env::var("FC85_MIDI_OUT").ok().map(|p| {
        std::io::BufWriter::new(std::fs::File::create(&p).unwrap_or_else(|e| panic!("{p}：{e}")))
    });
    let mut pic = Vec::new();
    for f in 0..frames {
        m.run_frames(1);
        m.screen_xrgb(Area::Active, &mut pic);
        let mut c = 0xFFFF_FFFFu32;
        for &p in &pic {
            let rgb = ((p >> 12) & 0xF00) | ((p >> 8) & 0x0F0) | ((p >> 4) & 0x00F);
            c = crc_word(c, rgb as u16);
        }
        println!("{f:5} {c:08x}");
        let sent = m.take_midi_out();
        if let Some(w) = midi_out.as_mut() {
            for b in sent {
                writeln!(w, "{} {:02x}", b.us * CPU_CLOCKS_PER_US, b.byte).expect("FC85_MIDI_OUT");
            }
        }
    }
}
