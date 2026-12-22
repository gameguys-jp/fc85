//! フレームごとの画面の CRC：FPGA 版（hardware/fpga、docs/impl/fpga.md）が USB シリアルに出す値と突き合わせる。
//! Boot ROM と文字 ROM（と、与えればカートリッジ。DOC 子基板はなし）で動かし、表示の範囲 256×192 の色（0RGB の
//! 12 bit を 16 bit の語にしたもの）を、左上から 1 ラインずつ CRC-32（多項式 04C11DB7、上の bit から、初めは
//! FFFFFFFF、反転なし）にかけ、フレームの番号とともに出す。FPGA の common/frame_crc.v と同じ数え方。リポジトリの根で
//! `cargo run --release --manifest-path emulator/Cargo.toml -p fc85-api --example frame_crc -- [フレーム数] [カートリッジ]`
//!
//! MIDI（FPGA の模擬の `sim.py --midi`）：環境変数 FC85_MIDI_IN のファイルの行「68000 のクロック byte（16 進）」を
//! 始めに MIDI IN の線に置き、FC85_MIDI_OUT があれば、ACIA が送り終えた byte を同じ形の行で書く（クロックは
//! 送り終えた時刻）。
//!
//! 本体 DAC：環境変数 FC85_DAC_OUT があれば、音声クロックの拍ごとの DAC のラッチの値（16 bit の語）を、時刻 0 から
//! 256 拍ずつ同じ CRC-32 にかけ、ブロックごとに 1 行を書く。FPGA の common/dac_crc.v と同じ数え方。拍より短い間隔で
//! 進めてラッチを見るので、CPU が DIRECT で書く値は、拍の時点の値と違うことがある。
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
/// 本体 DAC のラッチを見る間隔（µs）。行き過ぎ（命令 1 つ）を足しても、拍（N＝512 で 64 µs）より短い。
const DAC_STEP_US: u64 = 20;
/// 検査値の 1 ブロックの拍の数。
const DAC_BLOCK: u64 = 256;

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
    let mut dac_out = std::env::var("FC85_DAC_OUT").ok().map(|p| {
        std::io::BufWriter::new(std::fs::File::create(&p).unwrap_or_else(|e| panic!("{p}：{e}")))
    });
    let (mut beats, mut dac_crc, mut missed) = (0u64, 0xFFFF_FFFFu32, 0u64);
    let mut pic = Vec::new();
    for f in 0..frames {
        if let Some(w) = dac_out.as_mut() {
            // フレームの終わりを DAC_STEP_US まで過ぎるが、次の表示はまだ始まっていない
            loop {
                let done = m.run_us(DAC_STEP_US);
                let dac = &m.console.sys.ports.main_dac;
                missed += (dac.beats - beats).saturating_sub(1);
                while beats < dac.beats {
                    beats += 1;
                    dac_crc = crc_word(dac_crc, dac.latch);
                    if beats % DAC_BLOCK == 0 {
                        writeln!(w, "{dac_crc:08x}").expect("FC85_DAC_OUT");
                        dac_crc = 0xFFFF_FFFF;
                    }
                }
                if done > 0 {
                    break;
                }
            }
        } else {
            m.run_frames(1);
        }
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
    if missed > 0 {
        eprintln!("本体 DAC の拍が見る間隔より短く、{missed} 回を見落とした");
    }
}
