//! 仕様書 §11 のベンド点「音で色を揺らす」（DR-227）と「音で絵を揺らす」（DR-228）の試験：色副搬送波の
//! 発振器を LINE OUT の L で動かすと、テレビの色の引込みの範囲の内では色相が音に合わせてずれ、大きく揺らすと
//! カラーキラーが色を消す。映像系のクロックを動かすと、機械のクロックが音に合わせて変わり、テレビの絵が
//! 横に揺れる。音がなければ絵は変わらない。

use fc85_board::console::System;
use fc85_board::tv::Tv;
use fc85_chips::hd68000::{Bus, BusReply, Size, fc};
use fc85_core::time::PERIOD_21M;

/// 試験の CPU（feedback_mix.rs と同じ）。
struct Cpu {
    sys: System,
    clock: u64,
}

impl Cpu {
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

    /// LINE OUT の L の、最後の `s` 秒の標本の最大の振幅（V）。
    fn peak_volts(&self, s: f64) -> f64 {
        let n = (s * 48_000.0) as usize;
        let v = &self.sys.line_out;
        let p = v[v.len().saturating_sub(n)..]
            .iter()
            .map(|x| i32::from(x.0).abs())
            .max()
            .unwrap_or(0);
        f64::from(p) / 32768.0 * 2.0
    }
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

/// 色のパレット（灰色は色相が動いても変わらないので、色の濃いものを並べる）。
const PALETTE: [u16; 16] = [
    0x000, 0xF00, 0x0F0, 0x00F, 0xFF0, 0x0FF, 0xF0F, 0xF80, 0x800, 0x080, 0x008, 0x880, 0x088,
    0x808, 0x8F0, 0x08F,
];

/// 色のパレットと縞の VRAM で案B を始めた、子基板のない機械（本体 DAC は DIRECT で中点）。音が落ち着くまで回す。
fn color_machine() -> Cpu {
    let mut c = Cpu {
        sys: System::new(),
        clock: 0,
    };
    for (i, &p) in PALETTE.iter().enumerate() {
        c.ww(0x27_0000 + 2 * i as u32, p);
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
    c.seconds(0.3);
    c
}

/// 本体 DAC の DIRECT で `hz` の矩形（±`step` の段）を `s` 秒出す。
fn square(c: &mut Cpu, hz: f64, step: u8, s: f64) {
    let half = (8.0e6 / hz / 2.0) as u64;
    let (hi, lo) = (0x80 + u16::from(step), 0x80 - u16::from(step));
    for k in 0..(s * 8.0e6 / half as f64) as u64 {
        let b = if k % 2 == 0 { hi } else { lo };
        c.sys.ports.main_dac.latch = (b << 8) | b;
        c.idle(half);
    }
}

fn picture(sys: &System) -> Vec<u32> {
    let mut out = Vec::new();
    Tv::default().picture(sys, &mut out);
    out
}

/// 色のある（R・G・B がそろっていない）画素の数。
fn colored(p: &[u32]) -> usize {
    p.iter()
        .filter(|&&x| {
            let (r, g, b) = ((x >> 16) & 0xFF, (x >> 8) & 0xFF, x & 0xFF);
            r != g || g != b
        })
        .count()
}

/// 違う画素の数。
fn changed(a: &[u32], b: &[u32]) -> usize {
    a.iter().zip(b).filter(|(x, y)| x != y).count()
}

#[test]
fn a_quiet_vco_leaves_the_picture_alone() {
    let mut c = color_machine();
    let plain = picture(&c.sys);
    c.bend("mode bend");
    c.bend("vco sc 600");
    c.seconds(0.05);
    assert!(c.sys.sc_vco().is_some());
    assert_eq!(changed(&picture(&c.sys), &plain), 0);
}

#[test]
fn a_small_swing_sways_the_hue_and_keeps_the_colour() {
    let mut c = color_machine();
    let plain = picture(&c.sys);
    let full = colored(&plain);
    c.bend("mode bend");
    c.bend("vco sc 600");
    // 30 Hz の矩形：1 フレームの上と下で電圧が違い、色相が段になって違う
    square(&mut c, 30.0, 16, 0.1);
    let v = c.peak_volts(0.05);
    assert!(v > 0.05 && v * 600.0 < 500.0, "{v}");
    let swayed = picture(&c.sys);
    assert!(
        changed(&swayed, &plain) > full / 2,
        "{}",
        changed(&swayed, &plain)
    );
    // 範囲の内なので、色は消えない
    assert!(
        colored(&swayed) * 10 > full * 9,
        "{} {full}",
        colored(&swayed)
    );
}

#[test]
fn a_wide_swing_turns_the_picture_grey() {
    let mut c = color_machine();
    c.bend("mode bend");
    c.bend("vco sc 100000");
    square(&mut c, 1000.0, 16, 0.1);
    assert_eq!(colored(&picture(&c.sys)), 0);
    // 外すと色が戻る
    c.bend("vco sc off");
    assert!(colored(&picture(&c.sys)) > 0);
}

#[test]
fn vco_stays_out_of_normal_mode() {
    let mut c = color_machine();
    c.bend("vco sc 100000");
    c.bend("vco video 100000");
    square(&mut c, 1000.0, 16, 0.05);
    assert!(c.sys.sc_vco().is_none());
    assert!(c.sys.video_vco().is_none());
    assert!(c.sys.analog.out_log.is_none());
    assert!(c.sys.ports.acrtc.video.line_t.is_none());
    assert_eq!(c.sys.ports.acrtc.video_period(), PERIOD_21M);
    assert!(colored(&picture(&c.sys)) > 0);
}

/// 画素の輝度（YIQ の Y。0〜255）。
fn luma(x: u32) -> f64 {
    let (r, g, b) = ((x >> 16) & 0xFF, (x >> 8) & 0xFF, x & 0xFF);
    0.299 * f64::from(r) + 0.587 * f64::from(g) + 0.114 * f64::from(b)
}

/// 行 y の絵 `a` が、もとの絵 `b` の同じ行を何ドット右にずらしたものに近いか（−20〜20。輝度で比べる）。
fn row_shift(a: &[u32], b: &[u32], y: usize) -> i64 {
    let w = 342;
    let row = |p: &[u32], x: i64| luma(p[y * w + x as usize]);
    (-20i64..=20)
        .min_by(|&s, &t| {
            let cost =
                |s: i64| -> f64 { (60..280).map(|x| (row(a, x) - row(b, x - s)).abs()).sum() };
            cost(s).total_cmp(&cost(t))
        })
        .unwrap()
}

#[test]
fn a_quiet_video_vco_leaves_the_picture_alone() {
    let mut c = color_machine();
    let plain = picture(&c.sys);
    c.bend("mode bend");
    c.bend("vco video 1000000");
    c.seconds(0.05);
    assert!(c.sys.video_vco().is_some());
    assert_eq!(c.sys.ports.acrtc.video_period(), PERIOD_21M);
    assert_eq!(changed(&picture(&c.sys), &plain), 0);
}

#[test]
fn the_video_clock_follows_the_sound() {
    let mut c = color_machine();
    c.bend("mode bend");
    c.bend("vco video 1000000");
    // 矩形の上と下で、映像系のクロックの周期が工場出荷の上と下に分かれる
    let mut periods = Vec::new();
    for k in 0..12 {
        let b: u16 = if k % 2 == 0 { 0x90 } else { 0x70 };
        c.sys.ports.main_dac.latch = (b << 8) | b;
        c.seconds(0.01);
        periods.push(c.sys.ports.acrtc.video_period());
    }
    assert!(periods.iter().any(|&p| p < PERIOD_21M), "{periods:?}");
    assert!(periods.iter().any(|&p| p > PERIOD_21M), "{periods:?}");
    // 外すと基板の周期に戻る
    c.bend("vco video off");
    assert_eq!(c.sys.ports.acrtc.video_period(), PERIOD_21M);
}

#[test]
fn a_wobbling_clock_shifts_the_lines_both_ways() {
    let mut c = color_machine();
    let plain = picture(&c.sys);
    c.bend("mode bend");
    c.bend("vco video 1000000");
    // 30 Hz の矩形：フレームの上と下でラインの長さが違い、テレビは片方で右、片方で左にずらして追う。
    // 色副搬送波も ÷6 で数十 kHz 動くので、色は消える
    square(&mut c, 30.0, 16, 0.1);
    let v = c.peak_volts(0.05);
    // 機械のラインは ±1e6×v÷1368 Hz。テレビの範囲（±500 Hz）の内
    assert!(v > 0.05 && v * 1.0e6 / 1368.0 < 450.0, "{v}");
    let wobbled = picture(&c.sys);
    assert_eq!(colored(&wobbled), 0);
    let shifts: Vec<i64> = (40..220)
        .step_by(4)
        .map(|y| row_shift(&wobbled, &plain, y))
        .collect();
    assert!(shifts.iter().any(|&s| s >= 2), "{shifts:?}");
    assert!(shifts.iter().any(|&s| s <= -2), "{shifts:?}");
}
