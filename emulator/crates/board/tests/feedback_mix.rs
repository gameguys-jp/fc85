//! 仕様書 §11 のベンド点「帰還」「音を映像に」「映像を音に」（DR-226）の試験：ミキサの出力を段の入力に戻すと
//! 発振し、LINE OUT を RGB の入力に混ぜると画素がラインごとのクランプからの変化だけ動き、VIDEO OUT を AUDIO IN に
//! 挿すと LINE OUT に水平の周波数の唸りが出る。

use fc85_board::console::System;
use fc85_board::tv::Tv;
use fc85_chips::hd68000::{Bus, BusReply, Size, fc};
use fc85_core::time::{PERIOD_2CLK, UNITS_PER_SECOND};

/// 試験の CPU：S0 の時刻を進めながらバスサイクルを出す（video_lines.rs と同じ）。
struct Cpu {
    sys: System,
    clock: u64,
}

impl Cpu {
    fn new(sys: System) -> Self {
        Self { sys, clock: 0 }
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self
            .sys
            .write(self.clock, addr, fc::SUPERVISOR_DATA, Size::Word, v);
        match r {
            BusReply::Ok { waits, .. } => self.clock += 4 + u64::from(waits),
            r => panic!("{addr:#x}: {r:?}"),
        }
    }

    fn idle(&mut self, n: u64) {
        self.clock += n;
        self.sys.sync(self.clock);
    }

    fn seconds(&mut self, s: f64) {
        self.idle((s * 8.0e6) as u64);
    }

    fn bend(&mut self, cmd: &str) {
        self.sys.bend(cmd).unwrap();
    }

    /// LINE OUT の L の、最後の `s` 秒の標本。
    fn tail(&self, s: f64) -> Vec<i16> {
        let n = (s * 48_000.0) as usize;
        let v = &self.sys.line_out;
        v[v.len().saturating_sub(n)..].iter().map(|x| x.0).collect()
    }
}

fn peak(v: &[i16]) -> i32 {
    v.iter().map(|&x| i32::from(x).abs()).max().unwrap_or(0)
}

/// 0 を横切る回数から求めた周波数（Hz、48 kHz の標本）。
fn crossing_hz(v: &[i16]) -> f64 {
    let n = v.windows(2).filter(|w| (w[0] < 0) != (w[1] < 0)).count();
    n as f64 / 2.0 / (v.len() as f64 / 48_000.0)
}

/// 周波数 f の振幅（ゲルツェルの方法。48 kHz の標本）。
fn tone(v: &[i16], f: f64) -> f64 {
    let w = 2.0 * std::f64::consts::PI * f / 48_000.0;
    let (mut s1, mut s2) = (0.0, 0.0);
    for &x in v {
        let s0 = f64::from(x) + 2.0 * w.cos() * s1 - s2;
        s2 = s1;
        s1 = s0;
    }
    (s1 * s1 + s2 * s2 - 2.0 * w.cos() * s1 * s2).sqrt() / v.len() as f64
}

/// DOC 子基板を挿し、どのオシレータも音量 0 で止めた機械。
fn silent_doc() -> System {
    let mut s = System::new();
    s.ports.doc = true;
    let doc = &mut s.ports.doc_board.doc;
    for n in 0..32 {
        doc.write(0xA0 + n, 0x01);
        doc.write(0x40 + n, 0);
    }
    s
}

#[test]
fn feedback_into_the_doc_summer_howls() {
    let mut c = Cpu::new(silent_doc());
    c.seconds(0.05);
    assert!(peak(&c.tail(0.02)) < 50);
    // 通常モードでは回路に入らない
    c.bend("fb doc 4700");
    c.seconds(0.05);
    assert!(peak(&c.tail(0.02)) < 50);
    // 4.7 kΩ：輪の利得は 10 kΩ/4.7 kΩ＝2.1。0.1 µF と 4.7 kΩ の HPF は 339 Hz
    c.bend("mode bend");
    c.seconds(0.1);
    let v = c.tail(0.05);
    let hz = crossing_hz(&v);
    assert!(peak(&v) > 10_000, "{}", peak(&v));
    assert!((100.0..20_000.0).contains(&hz), "{hz}");
    // 外すと止む
    c.bend("fb off");
    c.seconds(0.3);
    assert!(peak(&c.tail(0.05)) < 100, "{}", peak(&c.tail(0.05)));
}

#[test]
fn a_weak_feedback_dies_away() {
    // 100 kΩ：輪の利得は 0.1 で、つないだときの種は消える
    let mut c = Cpu::new(silent_doc());
    c.bend("mode bend");
    c.bend("fb doc 100000");
    c.seconds(0.2);
    assert!(peak(&c.tail(0.05)) < 50, "{}", peak(&c.tail(0.05)));
}

#[test]
fn feedback_into_the_dac_filter_needs_the_dac_path() {
    // 子基板なし：MFB の節に 1 kΩ（輪の利得は 3.6 kΩ/1 kΩ×0.5＝1.8）
    let mut c = Cpu::new(System::new());
    c.sys.ports.main_dac.direct = true;
    c.sys.ports.main_dac.latch = 0x8080;
    c.bend("mode bend");
    c.bend("fb dac 1000");
    c.seconds(0.1);
    let v = c.tail(0.05);
    assert!(peak(&v) > 10_000, "{}", peak(&v));
    // 子基板があれば 4066 が本体 DAC の道を切り、輪にならない
    let mut c = Cpu::new(silent_doc());
    c.bend("mode bend");
    c.bend("fb dac 1000");
    c.seconds(0.1);
    assert!(peak(&c.tail(0.05)) < 50);
}

/// 台帳 HD63484.md §3.4 の案B（256×192、4bpp、262 ライン）。
const CASE_B: [(u16, u16); 10] = [
    (0x82, 0xAA0D),
    (0x84, 0x127F),
    (0x86, 0x0106),
    (0x88, 0x2703),
    (0x8A, 0x00C0),
    (0xCA, 0x0040),
    (0xCC, 0x0000),
    (0xCE, 0x0000),
    (0x02, 0x2200),
    (0x04, 0xC008),
];

/// 灰色の段のパレットと縞の VRAM で案B を始めた、子基板のない機械（本体 DAC は DIRECT）。
fn picture_machine() -> Cpu {
    let mut c = Cpu::new(System::new());
    for i in 0..16u16 {
        c.ww(0x27_0000 + 2 * u32::from(i), i * 0x111);
    }
    for (w, v) in c.sys.ports.acrtc.vram.0.iter_mut().enumerate() {
        *v = (w as u16).wrapping_mul(0x1357);
    }
    for (r, v) in CASE_B {
        c.ww(0x20_0000, r);
        c.ww(0x20_0002, v);
    }
    c.sys.ports.main_dac.direct = true;
    c.sys.ports.main_dac.latch = 0x8080;
    c
}

/// 本体 DAC の DIRECT で `hz` の矩形（±64 の段）を `s` 秒出す。
fn square(c: &mut Cpu, hz: f64, s: f64) {
    let half = (8.0e6 / hz / 2.0) as u64;
    for k in 0..(s * 8.0e6 / half as f64) as u64 {
        c.sys.ports.main_dac.latch = if k % 2 == 0 { 0xC0C0 } else { 0x4040 };
        c.idle(half);
    }
}

fn picture(sys: &System) -> Vec<u32> {
    let mut out = Vec::new();
    Tv::default().picture(sys, &mut out);
    out
}

/// R・G・B のどれかが違う画素の数（チャネルごと）。
fn changed(a: &[u32], b: &[u32]) -> [usize; 3] {
    let mut n = [0; 3];
    for (&x, &y) in a.iter().zip(b) {
        for (k, s) in [16, 8, 0].into_iter().enumerate() {
            if (x >> s) & 0xFF != (y >> s) & 0xFF {
                n[k] += 1;
            }
        }
    }
    n
}

/// `amix r=1` で `hz` の矩形を鳴らし、混ぜた絵と混ぜない絵の違う画素の数。
fn mixed_pixels(hz: f64) -> [usize; 3] {
    let mut c = picture_machine();
    c.bend("mode bend");
    c.bend("amix r=1");
    square(&mut c, hz, 0.1);
    let mixed = picture(&c.sys);
    c.bend("amix off");
    let plain = picture(&c.sys);
    changed(&mixed, &plain)
}

#[test]
fn audio_into_red_draws_bands_that_follow_the_sound() {
    // 4 kHz：1 ラインに約 1/4 周期で、クランプからの変化がどのラインにも出る。G と B は変わらない
    let hi = mixed_pixels(4000.0);
    assert!(hi[0] > 20_000, "{hi:?}");
    assert_eq!(hi[1..], [0, 0]);
    // 30 Hz：ラインの中ではほとんど変わらず（クランプが消す）、変わるのは矩形の縁のあるラインだけ
    let lo = mixed_pixels(30.0);
    assert!(lo[0] * 10 < hi[0], "{lo:?} {hi:?}");
}

#[test]
fn amix_stays_out_of_normal_mode() {
    let mut c = picture_machine();
    c.bend("amix r=1,g=1,b=1");
    square(&mut c, 4000.0, 0.05);
    assert!(c.sys.rgb_mix().is_none());
    assert!(c.sys.analog.out_log.is_none());
    assert!(c.sys.ports.acrtc.video.line_t.is_none());
}

#[test]
fn video_into_audio_in_buzzes_at_the_line_rate() {
    let line_hz = UNITS_PER_SECOND as f64 / (342 * PERIOD_2CLK) as f64;
    let mut c = picture_machine();
    c.seconds(0.05);
    let quiet = tone(&c.tail(0.03), line_hz);
    c.bend("mode bend");
    c.bend("vmix on");
    c.seconds(0.1);
    let v = c.tail(0.05);
    let buzz = tone(&v, line_hz);
    // 水平の周波数の唸り（同期の −40 IRE と画素の輝度）。挿さないときの 100 倍より大きい
    assert!(buzz > 100.0 * quiet.max(1.0), "{buzz} {quiet}");
    assert!(buzz > tone(&v, 0.7 * line_hz) * 5.0);
    // AUDIO IN の段が動き、DOC の A/D の入力の線にも入る
    assert!(c.sys.analog.line.used);
    // 抜くと止む（結合容量が落ち着くまで待つ）
    c.bend("vmix off");
    c.seconds(0.5);
    assert!(tone(&c.tail(0.03), line_hz) < 10.0);
}

#[test]
fn the_cable_attenuator_scales_the_buzz() {
    let line_hz = UNITS_PER_SECOND as f64 / (342 * PERIOD_2CLK) as f64;
    let run = |cmd: &str| {
        let mut c = picture_machine();
        c.bend("mode bend");
        c.bend(cmd);
        c.seconds(0.08);
        tone(&c.tail(0.04), line_hz)
    };
    let full = run("vmix on");
    let half = run("vmix 0.5");
    assert!((half / full - 0.5).abs() < 0.02, "{half} {full}");
}

#[test]
fn feedback_and_cable_resume_after_a_snapshot() {
    let mut c = Cpu::new(silent_doc());
    c.bend("mode bend");
    c.bend("fb doc 6800");
    c.bend("vmix on");
    c.seconds(0.03);
    let json = serde_json::to_string(&c.sys).unwrap();
    let back: System = serde_json::from_str(&json).unwrap();
    let mut d = Cpu {
        sys: back,
        clock: c.clock,
    };
    let (n0, m0) = (c.sys.line_out.len(), d.sys.line_out.len());
    c.seconds(0.02);
    d.seconds(0.02);
    assert!(c.sys.line_out.len() - n0 > 500);
    assert_eq!(c.sys.line_out[n0..], d.sys.line_out[m0..]);
    assert_eq!(c.sys.analog, d.sys.analog);
}
