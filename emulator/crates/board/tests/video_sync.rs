//! 仕様書 §11 のベンド点「同期の入力」「色副搬送波」（DR-224）の試験：VSY の HSYNC・VSYNC の入力を固定すると
//! テレビの同期の一方だけが外れ、色副搬送波を外の発振器にすると、同期はそのままで色だけが動く。
//! 期待値はテレビの模型（tv.rs、DR-078）の式からの手計算。

use fc85_board::console::System;
use fc85_board::tv::{Chroma, Hsync, Tv};
use fc85_chips::hd68000::{Bus, BusReply, Size, fc};
use fc85_core::time::{PERIOD_2CLK, PERIOD_8M};

/// 試験の CPU（video_lines.rs と同じ）。
struct Cpu {
    sys: System,
    clock: u64,
}

impl Cpu {
    fn new() -> Self {
        Self {
            sys: System::new(),
            clock: 0,
        }
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self
            .sys
            .write(self.clock, addr, fc::SUPERVISOR_DATA, Size::Word, v);
        self.clock += match r {
            BusReply::Ok { waits, .. } => 4 + u64::from(waits),
            r => panic!("{addr:#x}: {r:?}"),
        };
    }

    fn acrtc(&mut self, reg: u16, v: u16) {
        self.ww(0x20_0000, reg);
        self.ww(0x20_0002, v);
    }

    fn idle(&mut self, n: u64) {
        self.clock += n;
        self.sys.sync(self.clock);
    }

    fn bend(&mut self, cmd: &str) {
        self.sys.bend(cmd).unwrap();
    }

    fn frames(&mut self, n: u64) {
        self.idle(n * (262 * 342 * PERIOD_2CLK).div_ceil(PERIOD_8M));
    }

    fn status(&self) -> fc85_board::tv::Status {
        Tv::default().status(&self.sys)
    }
}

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

fn colorful() -> Cpu {
    let mut c = Cpu::new();
    for (i, rgb) in [
        0x000, 0xF00, 0x0F0, 0x00F, 0xFF0, 0x0FF, 0xF0F, 0xFFF, 0x800, 0x080, 0x008, 0x888, 0xF80,
        0x8F0, 0x08F, 0x444,
    ]
    .into_iter()
    .enumerate()
    {
        c.ww(0x27_0000 + 2 * i as u32, rgb);
    }
    for (w, v) in c.sys.ports.acrtc.vram.0.iter_mut().enumerate() {
        *v = (w as u16).wrapping_mul(0x1357);
    }
    for (r, v) in CASE_B {
        c.acrtc(r, v);
    }
    c.frames(2);
    c
}

fn gray(p: u32) -> bool {
    (p >> 16) & 0xFF == p & 0xFF && (p >> 8) & 0xFF == p & 0xFF
}

#[test]
fn a_tied_vsync_input_rolls_the_picture_in_colour() {
    let mut c = colorful();
    // 通常モードでは回路に入らない
    c.bend("csync vsync=1");
    assert!(c.status().normal());
    // VSY の VSYNC を +5 V に：CSYNC は HSYNC だけ、BFP は毎ライン。水平と色は同期し、垂直は 55 Hz で自走する
    c.bend("mode bend");
    c.idle(2000);
    let st = c.status();
    assert_eq!(st.h, Hsync::Locked { shift: 0 });
    assert!(!st.v_locked);
    assert_eq!(st.chroma, Chroma::Locked { hue: 0.0 });
    // 絵は色を保ったまま縦にずれる
    let mut pic = Vec::new();
    Tv::default().picture(&c.sys, &mut pic);
    assert!(pic.iter().filter(|&&p| !gray(p)).count() > 10_000);
    // 浮かせ（z）は TTL の入力なので H と同じ
    c.bend("csync vsync=z");
    assert_eq!(c.status(), st);
    c.bend("csync normal");
    assert!(c.status().normal());
}

#[test]
fn a_tied_hsync_input_tears_the_picture_but_keeps_it_upright() {
    let mut c = colorful();
    c.bend("mode bend");
    // VSY の HSYNC を +5 V に：CSYNC は VSYNC だけ。水平は自走し、K が数え終わったまま BFP が出ないので
    // 色は消える。垂直は同期する（59.92 Hz）
    c.bend("csync hsync=1");
    c.idle(2000);
    let st = c.status();
    assert_eq!(st.h, Hsync::Free);
    assert!(st.v_locked);
    assert_eq!(st.chroma, Chroma::Killed);
    let mut pic = Vec::new();
    Tv::default().picture(&c.sys, &mut pic);
    assert!(pic.iter().all(|&p| gray(p)));
    // GND に固定すると、CSYNC はもう一方の反転か、ずっと H で、同期として分けられない
    for cmd in ["csync hsync=0", "csync normal vsync=0"] {
        c.bend("csync normal");
        c.bend(cmd);
        c.idle(2000);
        let st = c.status();
        assert_eq!((st.h, st.v_locked), (Hsync::None, false), "{cmd}");
        assert_eq!(st.chroma, Chroma::Killed, "{cmd}");
    }
}

#[test]
fn an_external_subcarrier_moves_the_colour_but_not_the_sync() {
    let mut c = colorful();
    c.bend("mode bend");
    // ÷6 の工場出荷の値 3579545.4545 Hz（15.12e9÷(6×704)）：何も変わらない
    c.bend("clock sc 3579545.4545");
    c.idle(2000);
    assert!(c.status().normal(), "{:?}", c.status());
    // +200 Hz：色相は asin(200÷500)＝23.58°。同期はそのまま
    c.bend("clock sc 3579745.4545");
    let st = c.status();
    assert_eq!(st.h, Hsync::Locked { shift: 0 });
    assert!(st.v_locked);
    match st.chroma {
        Chroma::Locked { hue } => assert!((hue.to_degrees() - 23.58).abs() < 0.01, "{hue}"),
        x => panic!("{x:?}"),
    }
    // +554.55 Hz：外れて、唸りは √(554.55²−500²)＝239.83 Hz。色相が縦に回る
    c.bend("clock sc 3580100");
    match c.status().chroma {
        Chroma::Beat { hz } => assert!((hz - 239.83).abs() < 0.01, "{hz}"),
        x => panic!("{x:?}"),
    }
    // 止めた発振器（0）：バーストがなく色を消す
    c.bend("clock sc 0");
    assert_eq!(c.status().chroma, Chroma::Killed);
    // 映像のクロックを +2.4 %（22 MHz、ライン 16081.87 Hz は +382 Hz で水平は引き込む）にしても、
    // 副搬送波が水晶どおりなら色は崩れない。÷6 のままなら 3.67 MHz で色が消える
    c.bend("clock video 22e6");
    c.bend("clock sc 3579545.4545");
    c.idle(2000);
    let st = c.status();
    assert!(matches!(st.h, Hsync::Locked { .. }));
    assert_eq!(st.chroma, Chroma::Locked { hue: 0.0 });
    let mut pic = Vec::new();
    Tv::default().picture(&c.sys, &mut pic);
    assert!(pic.iter().filter(|&&p| !gray(p)).count() > 10_000);
    c.bend("clock sc off");
    assert_eq!(c.status().chroma, Chroma::Killed);
    // 通常モードは ÷6
    c.bend("clock video off");
    c.bend("clock sc 3580100");
    c.bend("mode normal");
    c.idle(2000);
    assert!(c.status().normal());
}
