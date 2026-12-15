//! 仕様書 §11 のベンド点「本体 DAC の線」「MSM5205 の線」「DOC のチャネルの線」（DR-225）の試験：線の固定・
//! 入替え・浮かせが DAC の受ける値、MSM5205 のニブルと RESET、S/H のチャネルに効き、元の回路（ラッチ、アダプタ、
//! DOC のレジスタ）は変わらない。

use fc85_board::adpcm::AdpcmPort;
use fc85_board::bend::{ADPCM_PINS, BusLines};
use fc85_board::console::System;
use fc85_board::fifo::Fifo;
use fc85_core::time::{PERIOD_384K, Time};

fn run_slots(s: &mut System, n: usize) {
    for _ in 0..n {
        s.step_slot();
    }
}

/// 本体 DAC の DIRECT で `latch` を出し、少し進めた後のデジタルの出力の最後の標本。
fn dac_sample(s: &mut System) -> (i16, i16) {
    run_slots(s, 2000);
    *s.audio_out.last().expect("標本")
}

#[test]
fn dac_lines_change_what_the_dac_hears_but_not_the_latch() {
    let mut s = System::new();
    s.ports.main_dac.direct = true;
    s.ports.main_dac.latch = 0xC020;
    // L＝$C0（＋64）、R＝$20（−96）。デジタルの出力は (値−128)×128（ADPCM は RESET の間 0）
    assert_eq!(dac_sample(&mut s), (64 * 128, -96 * 128));
    // 通常モードでは回路に入らない
    s.bend("dac L7=0,R6=1").unwrap();
    assert_eq!(dac_sample(&mut s), (64 * 128, -96 * 128));
    // L7 を GND：$40（−64）。R6 を +5 V：$60（−32）
    s.bend("mode bend").unwrap();
    assert_eq!(dac_sample(&mut s), (-64 * 128, -32 * 128));
    assert_eq!(s.ports.main_dac.latch, 0xC020);
    // L と R の上位 4 本を入れ替える：下位はどちらも 0 なので、L＝$20、R＝$C0
    s.bend("dac normal").unwrap();
    s.bend("dac L4=R4,L5=R5,L6=R6,L7=R7,R4=L4,R5=L5,R6=L6,R7=L7")
        .unwrap();
    assert_eq!(dac_sample(&mut s), ((0x20 - 128) * 128, (0xC0 - 128) * 128));
    // 浮かせ：R0 は標本ごとに 0 か 1
    s.bend("dac normal").unwrap();
    s.bend("dac R0=Z").unwrap();
    let n0 = s.audio_out.len();
    run_slots(&mut s, 20_000);
    let r: Vec<i16> = s.audio_out[n0..].iter().map(|x| x.1).collect();
    assert!(r.iter().all(|&v| v == -96 * 128 || v == -95 * 128), "{r:?}");
    assert!(r.contains(&(-96 * 128)) && r.contains(&(-95 * 128)));
    s.bend("factory").unwrap();
    assert_eq!(dac_sample(&mut s), (64 * 128, -96 * 128));
}

/// FIFO を `byte` で満たし、RESET を解いて `clocks` 発振のあいだ進めたアダプタ。取り込んだニブルと、
/// DAC の符号の列を返す。
fn run_adpcm(lines: Option<&str>, byte: u8, clocks: u64) -> (AdpcmPort, Fifo, Vec<u8>, Vec<i16>) {
    let mut a = AdpcmPort::new();
    let mut fifo = Fifo::new(8);
    for _ in 0..60 {
        fifo.shift_in(u16::from(byte));
    }
    if let Some(spec) = lines {
        let mut l = BusLines::default();
        l.parse(spec, &ADPCM_PINS).unwrap();
        a.set_lines(l.active());
    }
    let mut c = a.ctrl();
    c.reset = false;
    a.set_ctrl(c);
    let (mut nibbles, mut codes) = (Vec::new(), Vec::new());
    let mut captures = a.captures;
    for k in 0..clocks {
        let t: Time = k * PERIOD_384K;
        a.run(t + 1, &mut fifo);
        if a.captures != captures {
            captures = a.captures;
            nibbles.push(a.last_nibble);
            codes.push(a.msm.dac_code());
        }
    }
    (a, fifo, nibbles, codes)
}

#[test]
fn msm5205_data_lines_bend_the_nibbles() {
    // $99：ニブルは 9（符号つきの +1 の逆、1001）。D3 を GND にすると 1 になる。最初の取込みは、アダプタが
    // ニブルを置く前の電源投入の値（0）
    let (_, _, n, codes) = run_adpcm(None, 0x99, 48 * 40);
    assert!(n.len() > 30 && n[1..].iter().all(|&x| x == 9), "{n:?}");
    let (_, _, nb, bent) = run_adpcm(Some("D3=0"), 0x99, 48 * 40);
    assert!(nb[1..].iter().all(|&x| x == 1), "{nb:?}");
    // 9（下げる）と 1（上げる）で、復号した値は逆に動く
    assert!(
        codes.last() < Some(&0) && bent.last() > Some(&0),
        "{codes:?} {bent:?}"
    );
    // 入替え：D0 と D3（$33 の 3 は 0011 → 1010＝10）
    let (_, _, ns, _) = run_adpcm(Some("D0=D3,D3=D0"), 0x33, 48 * 20);
    assert!(ns[1..].iter().all(|&x| x == 10), "{ns:?}");
}

#[test]
fn msm5205_reset_pin_holds_or_follows_a_data_line() {
    // RESET を +5 V：アダプタは FIFO から取り続けるが、MSM5205 は復号しない（符号は 0 のまま）
    let (_, fifo, n, codes) = run_adpcm(Some("RESET=1"), 0x77, 48 * 40);
    assert!(n.len() > 30);
    assert!(codes.iter().all(|&c| c == 0), "{codes:?}");
    assert!(fifo.count() < 60 - 15, "{}", fifo.count());
    // RESET を D0 の線に：ニブル 7（bit 0 が 1）は毎回 RESET、6（bit 0 が 0）は復号する
    let (_, _, _, held) = run_adpcm(Some("RESET=D0"), 0x77, 48 * 20);
    assert!(held.iter().all(|&c| c == 0), "{held:?}");
    let (_, _, _, moved) = run_adpcm(Some("RESET=D0"), 0x66, 48 * 20);
    assert!(moved.iter().any(|&c| c != 0), "{moved:?}");
    // 浮かせ：ときどき RESET が入り、符号が 0 に戻る（途切れ）
    let (_, _, _, free) = run_adpcm(None, 0x77, 48 * 200);
    let (_, _, _, cut) = run_adpcm(Some("RESET=Z"), 0x77, 48 * 200);
    let zeros = |v: &[i16]| v.iter().filter(|&&c| c == 0).count();
    assert!(
        zeros(&cut) > zeros(&free) + 20,
        "{} {}",
        zeros(&cut),
        zeros(&free)
    );
    // 戻すと、アダプタが置いたニブルと CTRL の RESET がそのまま入る
    let (mut a, _, _, _) = run_adpcm(Some("D0=1,RESET=1"), 0x66, 48 * 4);
    a.set_lines(None);
    assert_eq!(a.msm.data(), 6);
}

/// オシレータ 0 だけが鳴る DOC 子基板（`analog.rs` の試験と同じ設定）。CA は `control` の上位 4 bit。
fn doc_system(control: u8) -> System {
    let mut s = System::new();
    s.ports.doc = true;
    s.ports.doc_board.wave[0x3000..0x3100].fill(0xC0);
    let doc = &mut s.ports.doc_board.doc;
    for n in 1..32 {
        doc.write(0xA0 + n, 0xF1);
        doc.write(0x40 + n, 0);
    }
    for (reg, v) in [
        (0x00, 0x00),
        (0x20, 0x00),
        (0x40, 255),
        (0x80, 0x30),
        (0xC0, 0x00),
        (0xA0, control),
        (0xE1, 0x00),
    ] {
        doc.write(reg, v);
    }
    s
}

#[test]
fn doc_channel_lines_move_the_voice_to_another_sample_hold() {
    // CA＝2（L の側）。CA1 を GND、CA0 を +5 V にすると、マルチプレクサは 1（R の側）を選ぶ
    let mut s = doc_system(0x20);
    run_slots(&mut s, 400);
    let sh = *s.ports.doc_board.sample_holds();
    assert!(sh[2] > 0 && sh[1] == 0, "{sh:?}");
    let mut s = doc_system(0x20);
    s.bend("mode bend").unwrap();
    s.bend("docca CA1=0,CA0=1").unwrap();
    run_slots(&mut s, 400);
    let sh = *s.ports.doc_board.sample_holds();
    assert!(sh[1] > 0 && sh[2] == 0, "{sh:?}");
    // DOC のレジスタの CA は変わらない
    assert_eq!(s.ports.doc_board.doc.read(0xA0) & 0xF0, 0x20);
    // CA0 を浮かせると、2 と 3 の両方に散る
    let mut s = doc_system(0x20);
    s.bend("mode bend").unwrap();
    s.bend("docca CA0=Z").unwrap();
    run_slots(&mut s, 2000);
    let sh = *s.ports.doc_board.sample_holds();
    assert!(sh[2] > 0 && sh[3] > 0, "{sh:?}");
}

#[test]
fn floating_audio_lines_resume_after_a_snapshot() {
    // 浮かせた線（DAC の R0、DOC の CA0、MSM5205 の RESET）は、途中で保存して戻すと同じ列で続く
    let mut s = doc_system(0x20);
    s.ports.main_dac.direct = true;
    s.ports.main_dac.latch = 0xC020;
    for cmd in ["dac R0=Z", "docca CA0=Z", "adpcm RESET=Z", "mode bend"] {
        s.bend(cmd).unwrap();
    }
    run_slots(&mut s, 3000);
    let json = serde_json::to_string(&s).unwrap();
    let mut back: System = serde_json::from_str(&json).unwrap();
    let (n0, m0) = (s.audio_out.len(), back.audio_out.len());
    run_slots(&mut s, 5000);
    run_slots(&mut back, 5000);
    assert!(s.audio_out.len() - n0 > 50);
    assert_eq!(s.audio_out[n0..], back.audio_out[m0..]);
    assert_eq!(s.ports.main_dac, back.ports.main_dac);
    assert_eq!(s.ports.adpcm_port, back.ports.adpcm_port);
    assert_eq!(s.ports.doc_board, back.ports.doc_board);
}
