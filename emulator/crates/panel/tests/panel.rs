//! 板のベンド点（DR-271、DR-272）：register の値、断るもの、絵に掛けるもの。

use fc85_board::video::{RASTER_H, RASTER_W};
use fc85panel::{LINE_BYTES, PIC_H, Panel, REGS};

/// `hardware/fpga/sim/bend_cases.txt`：命令の列（; 区切り）と register の値。Python の側（hardware/fpga/bendregs.py。模擬が
/// 使う）も同じファイルで確かめる（test_build.py）。
#[test]
fn registers() {
    let text = include_str!("../../../../hardware/fpga/sim/bend_cases.txt");
    let mut n = 0;
    for line in text
        .lines()
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
    {
        let (commands, want) = line.split_once('|').expect("命令 | 値");
        let mut p = Panel::new();
        for c in commands.split(';') {
            p.command(c.trim(), 0.0).unwrap();
        }
        let want: Vec<u32> = want
            .split_whitespace()
            .map(|v| u32::from_str_radix(v, 16).unwrap())
            .collect();
        assert_eq!(p.regs().to_vec(), want, "{commands}");
        assert_eq!(want.len(), REGS);
        n += 1;
    }
    assert!(n > 20);
}

#[test]
fn refused() {
    let mut p = Panel::new();
    p.command("mode bend", 0.0).unwrap();
    let before = p.regs();
    for c in [
        "clock dsp 10000000",
        "clock audio 12000000",
        "dram temp 60",
        "acrtcbus D0=1",
        "dac D0=1",
        "fifo adpcm full=1",
        "fifo dsp_in full=1",
        "vmix 0.5",
        "nonsense",
        "clock doc -3",
    ] {
        assert!(p.command(c, 0.0).is_err(), "{c}");
        assert_eq!(p.regs(), before, "{c}");
    }
    // 頭打ちは答えに書く
    let s = p.command("clock doc 16000000", 0.0).unwrap();
    assert!(s.contains("12000000 Hz で頭打ち"), "{s}");
    assert_eq!(p.regs()[0], 5040);
}

#[test]
fn json() {
    let mut p = Panel::new();
    let a = p
        .call(
            r#"{"id":3,"method":"bend","params":{"cmd":"mode bend"}}"#,
            0.0,
        )
        .unwrap();
    assert!(
        a.contains(r#""id":3"#) && a.contains(r#""mode":"bend""#),
        "{a}"
    );
    let a = p
        .call(
            r#"{"id":4,"method":"bend","params":{"cmd":"dram temp 5"}}"#,
            0.0,
        )
        .unwrap();
    assert!(a.contains("-32000"), "{a}");
    assert!(p.call(r#"{"id":5,"method":"fpga"}"#, 0.0).is_none());
    assert!(p.call("not json", 0.0).is_none());
}

/// 縦じまの絵：画素 x の番号は x & 15、パレット i の色は i×0x111。
fn stripes() -> Vec<u8> {
    let mut raw = vec![0u8; LINE_BYTES * PIC_H];
    for l in raw.chunks_exact_mut(LINE_BYTES) {
        for (k, b) in l[..128].iter_mut().enumerate() {
            let x = (2 * k) as u8;
            *b = (x & 15) | ((x + 1) & 15) << 4;
        }
        for i in 0..16u16 {
            l[128 + 2 * usize::from(i)..][..2].copy_from_slice(&(i * 0x111).to_le_bytes());
        }
    }
    raw
}

const RATE: f64 = 48_000.0;
const AT: usize = 43 * RASTER_W + 64;

#[test]
fn picture_lines_wait_for_their_time() {
    let raw = stripes();
    let mut p = Panel::new();
    assert!(p.plain(0.0));
    p.command("mode bend", 10.0).unwrap();
    p.command("rgb R3=1", 1000.0).unwrap();
    p.command("vdata D0=D1,D1=D0", 2000.0).unwrap();
    p.command("factory", 3000.0).unwrap();
    assert!(p.plain(999.0));
    assert!(!p.plain(1000.0));
    let pic = p.picture(&raw, 1000.0, RATE, &[]);
    assert_eq!(pic.len(), RASTER_W * RASTER_H);
    assert_eq!(pic[0], 0);
    // R3 が 1：赤の上の bit が立つ
    assert_eq!(pic[AT..AT + 4], [0x880000, 0x991111, 0xAA2222, 0xBB3333]);
    // 語の D0・D1 は左の画素の番号の下の 2 bit
    let pic = p.picture(&raw, 2000.0, RATE, &[]);
    assert_eq!(pic[AT..AT + 4], [0x880000, 0x991111, 0xAA2222, 0xBB3333]);
    assert_eq!(
        pic[AT + 4..AT + 8],
        [0xCC4444, 0xDD5555, 0xEE6666, 0xFF7777]
    );
    let mut other = raw.clone();
    for l in other.chunks_exact_mut(LINE_BYTES) {
        l[0] = 0x21; // 左の画素が 1 → 2
    }
    assert_eq!(p.picture(&other, 2000.0, RATE, &[])[AT], 0xAA2222);
    assert!(p.plain(3000.0));
}

/// テレビに入る信号：`clock video` を引込みの内で変えると横にずれ、外では絵が崩れる。元に戻すとそのままの絵。
#[test]
fn television() {
    let raw = stripes();
    let mut p = Panel::new();
    p.command("mode bend", 0.0).unwrap();
    p.command("rgb R0=R1,R1=R0", 0.0).unwrap();
    let still = p.picture(&raw, 1.0, RATE, &[]).to_vec();
    p.command("rgb normal", 2.0).unwrap();
    p.command("clock video 21000000", 2.0).unwrap();
    let moved = p.picture(&raw, 4800.0, RATE, &[]).to_vec();
    assert_ne!(still[AT..AT + 256], moved[AT..AT + 256]);
    assert!(moved.iter().any(|v| *v != 0));
    p.command("clock video 30000000", 5000.0).unwrap();
    let a = p.picture(&raw, 6000.0, RATE, &[]).to_vec();
    let b = p.picture(&raw, 6400.0, RATE, &[]).to_vec();
    assert_ne!(a, b);
    p.command("clock video off", 7000.0).unwrap();
    p.command("csync vsync=1", 7000.0).unwrap();
    assert!(!p.plain(7000.0));
    p.command("csync normal", 8000.0).unwrap();
    p.command("clock sc off", 8000.0).unwrap();
    assert!(p.plain(8000.0));
}

/// 絵を取りに来なくても、待つ設定は増え続けない（上限を越えた分は、古いものから効く）。
#[test]
fn nobody_looks() {
    let mut p = Panel::new();
    p.command("mode bend", 0.0).unwrap();
    for k in 0..5000 {
        p.command(&format!("clock doc {}", 1_000_000 + k), f64::from(k))
            .unwrap();
    }
    p.command("rgb R3=1", 6000.0).unwrap();
    assert!(p.plain(5999.0));
    assert!(!p.plain(6000.0));
}

/// `amix`：音が、混ぜた色の、ラインごとの明るさの帯になる。音がなければ元の絵のまま。
#[test]
fn sound_in_the_picture() {
    let raw = stripes();
    let mut p = Panel::new();
    p.command("mode bend", 0.0).unwrap();
    p.command("amix r=0.5", 0.0).unwrap();
    assert!(!p.plain(1.0));
    let quiet = p.picture(&raw, 1.0, RATE, &[0; 1024]).to_vec();
    let none = p.picture(&raw, 1.0, RATE, &[]).to_vec();
    assert_eq!(quiet, none);
    assert_eq!(quiet[AT..AT + 3], [0x000000, 0x111111, 0x222222]);
    // 300 Hz、±0.5 V
    let tone: Vec<i16> = (0..1024)
        .map(|k| (8192.0 * (f64::from(k) * 300.0 * std::f64::consts::TAU / RATE).sin()) as i16)
        .collect();
    let loud = p.picture(&raw, 1.0, RATE, &tone).to_vec();
    let at = |y: usize, x: usize| (43 + y) * RASTER_W + 64 + x;
    let mut turns = 0;
    let mut last = 0;
    for y in 0..PIC_H {
        // 中ほどの明るさの画素（番号 8）
        let (q, l) = (quiet[at(y, 136)], loud[at(y, 136)]);
        assert_eq!(q & 0xFFFF, l & 0xFFFF, "ライン {y} の緑と青");
        let d = (l >> 16) as i32 - (q >> 16) as i32;
        assert!(d.abs() < 100);
        if d.signum() != 0 && d.signum() != last {
            turns += 1;
            last = d.signum();
        }
    }
    // 192 ライン（12.2 ms）に 300 Hz の 3.7 周期：ラインの頭からの差の符号が 7〜8 回変わる
    assert!((6..=9).contains(&turns), "{turns}");
    // 音が短くても落ちない（記録のない所は端の値）
    p.picture(&raw, 1.0, RATE, &tone[..5]);
}

/// LINE OUT の段：低い音は大きさが変わらず、15.9 kHz の LPF で高い音が下がる。帰還をつなぐと、音がなくても吠え、外すと止まる。
#[test]
fn line_out() {
    let tone = |hz: f64| -> Vec<[i16; 2]> {
        (0..9600)
            .map(|k| {
                let v = 8000.0 * (f64::from(k) * hz * std::f64::consts::TAU / RATE).sin();
                [v as i16, (v / 2.0) as i16]
            })
            .collect()
    };
    let rms = |s: &[[i16; 2]], c: usize| {
        let s = &s[4800..];
        (s.iter().map(|v| f64::from(v[c]).powi(2)).sum::<f64>() / s.len() as f64).sqrt()
    };
    for (hz, low, high) in [
        (200.0, 0.93, 1.03),
        (1000.0, 0.93, 1.03),
        (15000.0, 0.3, 0.75),
    ] {
        let a = tone(hz);
        let mut b = a.clone();
        let mut p = Panel::new();
        for (k, s) in b.chunks_mut(97).enumerate() {
            p.sound(97.0 * k as f64, s);
        }
        for c in 0..2 {
            let g = rms(&b, c) / rms(&a, c);
            assert!((low..high).contains(&g), "{hz} Hz: {g}");
        }
    }
    let mut p = Panel::new();
    p.command("mode bend", 0.0).unwrap();
    p.command("fb doc 4000 0.0000001", 0.0).unwrap();
    let mut s = vec![[0i16; 2]; 9600];
    p.sound(0.0, &mut s);
    assert!(rms(&s, 0) > 3000.0, "{}", rms(&s, 0));
    p.command("fb off", 9600.0).unwrap();
    let mut s = vec![[0i16; 2]; 48000];
    p.sound(9600.0, &mut s);
    assert!(s[47000..].iter().all(|v| v[0].abs() < 40), "{:?}", s[47000]);
}
