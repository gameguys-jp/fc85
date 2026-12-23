//! フレームごとの画面の CRC：FPGA 版（hardware/fpga、docs/impl/fpga.md）が USB シリアルに出す値と突き合わせる。
//! Boot ROM と文字 ROM（と、与えればカートリッジ。DOC 子基板は環境変数 FC85_DOC があれば挿す）で動かし、表示の範囲 256×192 の色（0RGB の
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
//!
//! DOC 子基板（FC85_DOC）があれば、FC85_DAC_OUT は本体 DAC の代わりに、時刻 0 からの DOC のサイクルごとの 2 語（SIG と、
//! CSTRB を bit 15・CA を bit 11–8 に置いた語）を 16,384 サイクルずつ同じ CRC にかけたもの。FPGA の common/doc_fpga.v の
//! chk_q と同じ（DR-264）。FC85_DOC_LOG があれば、サイクルごとに「SIG CSTRB CA」の行を書く（sim.py --doclog）。FPGA には
//! DOC のレジスタの崩れ（訪れないオシレータの保持時間。DR-074）を入れていないので、ここでも崩さない。FC85_DOC_DECAY が
//! あれば崩す。
//!
//! ベンド（`sim.py --script`。DR-271）：環境変数 FC85_BENDS のファイルの行「68000 のクロック 命令」を、その時刻の後の最初の
//! 命令の境で入れ、FC85_BENDS_OUT に「効いた時刻（1/15.12 GHz。基板の次のスロットの頭） 命令」を書く。FC85_DAC_OUT と使う。
//! FC85_CHARS があれば、文字 ROM をそのファイルにする。FC85_ADPCM_LOG があれば、MSM5205 の 12 bit の値が変わるたびに
//! 1 行を書く（sim.py --adplog）。FC85_LINE_OUT があれば、LINE OUT の音（48 kHz、16 bit、L・R の組）をそのまま書く。
use std::io::Write;

use fc85_api::{Area, Config, Machine};
use fc85_board::doc::{DocCycle, DocTrace};
use fc85_core::time::PERIOD_DOC_E;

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
/// DOC の検査値の 1 ブロックの DOC のサイクルの数。
const DOC_BLOCK: u64 = 0x4000;

fn main() {
    let frames: u64 = std::env::args()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(120);
    let boot = std::fs::read("firmware/boot/build/boot.bin").expect("firmware/boot/build/boot.bin");
    let chars = std::env::var("FC85_CHARS").unwrap_or("firmware/charrom/build/char.bin".into());
    let chars = std::fs::read(&chars).unwrap_or_else(|e| panic!("{chars}：{e}"));
    let cart = std::env::args()
        .nth(2)
        .map(|p| std::fs::read(&p).unwrap_or_else(|e| panic!("{p}：{e}")));
    let config = Config {
        boot: Some(boot),
        chars: Some(chars),
        cart,
        doc: std::env::var_os("FC85_DOC").is_some(),
        bends: vec![],
        line: true,
    };
    let doc = config.doc;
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
    let mut doc_log = std::env::var("FC85_DOC_LOG").ok().map(|p| {
        std::io::BufWriter::new(std::fs::File::create(&p).unwrap_or_else(|e| panic!("{p}：{e}")))
    });
    let (mut beats, mut dac_crc, mut missed) = (0u64, 0xFFFF_FFFFu32, 0u64);
    if doc && std::env::var_os("FC85_DOC_DECAY").is_none() {
        m.console.sys.ports.doc_board.doc.set_decay(false);
    }
    if doc && dac_out.is_some() {
        m.console.sys.ports.doc_board.trace = Some(DocTrace::default());
    }
    let mut bends: std::collections::VecDeque<(u64, String)> = std::env::var("FC85_BENDS")
        .map(|p| std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{p}：{e}")))
        .unwrap_or_default()
        .lines()
        .map(|l| {
            let (t, c) = l.split_once(' ').expect("FC85_BENDS の行");
            (t.parse().expect("FC85_BENDS の時刻"), c.to_string())
        })
        .collect();
    let mut bends_out = std::env::var("FC85_BENDS_OUT").ok().map(|p| {
        std::io::BufWriter::new(std::fs::File::create(&p).unwrap_or_else(|e| panic!("{p}：{e}")))
    });
    let mut adpcm_log = std::env::var("FC85_ADPCM_LOG").ok().map(|p| {
        std::io::BufWriter::new(std::fs::File::create(&p).unwrap_or_else(|e| panic!("{p}：{e}")))
    });
    let mut line_out = std::env::var("FC85_LINE_OUT").ok().map(|p| {
        std::io::BufWriter::new(std::fs::File::create(&p).unwrap_or_else(|e| panic!("{p}：{e}")))
    });
    let mut signal = 0i16;
    let mut pic = Vec::new();
    for f in 0..frames {
        if let Some(w) = dac_out.as_mut() {
            // フレームの終わりを DAC_STEP_US まで過ぎるが、次の表示はまだ始まっていない
            loop {
                while let Some((_, c)) = bends.pop_front_if(|(t, _)| *t <= m.console.cpu.clock) {
                    let at = m.console.sys.ports.now();
                    m.bend(&c).unwrap_or_else(|e| panic!("{c}：{e}"));
                    if let Some(o) = bends_out.as_mut() {
                        writeln!(o, "{at} {c}").expect("FC85_BENDS_OUT");
                    }
                }
                let done = m.run_us(DAC_STEP_US);
                if let Some(o) = adpcm_log.as_mut() {
                    let v = m.console.sys.ports.adpcm_port.msm.signal();
                    if v != signal {
                        writeln!(o, "{v}").expect("FC85_ADPCM_LOG");
                        signal = v;
                    }
                }
                if let Some(t) = m.console.sys.ports.doc_board.trace.as_mut() {
                    t.host.clear();
                    let mut cycles: Vec<DocCycle> = t.cycles.drain(..).collect();
                    // 組立ての中の CPU のリセットの間に済んだサイクル（走査の前）を補う
                    if beats == 0
                        && let Some(&first) = cycles.first()
                    {
                        for k in (0..first.fall / PERIOD_DOC_E).rev() {
                            let fall = k * PERIOD_DOC_E;
                            cycles.insert(0, DocCycle { fall, ..first });
                        }
                    }
                    for c in cycles {
                        beats += 1;
                        if let Some(l) = doc_log.as_mut() {
                            writeln!(l, "{} {} {:x}", c.sig, u8::from(c.strobe), c.channel)
                                .expect("FC85_DOC_LOG");
                        }
                        dac_crc = crc_word(dac_crc, c.sig as u16);
                        let pins = u16::from(c.strobe) << 15 | u16::from(c.channel & 15) << 8;
                        dac_crc = crc_word(dac_crc, pins);
                        if beats % DOC_BLOCK == 0 {
                            writeln!(w, "{dac_crc:08x}").expect("FC85_DAC_OUT");
                            dac_crc = 0xFFFF_FFFF;
                        }
                    }
                    if done > 0 {
                        break;
                    }
                    continue;
                }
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
        let sound = m.take_audio(false);
        if let Some(w) = line_out.as_mut() {
            for (l, r) in sound {
                w.write_all(&[l.to_le_bytes(), r.to_le_bytes()].concat())
                    .expect("FC85_LINE_OUT");
            }
        }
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
