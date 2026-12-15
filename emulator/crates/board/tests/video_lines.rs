//! 仕様書 §11 のベンド点「表示のデータ線」「RGB の線」「ACRTC のデータ線」（DR-223）の試験：線の固定・入替え・
//! 浮かせが表示の画素と ACRTC の読み書きに効き、VRAM と通常モードの画面は変わらない。

use fc85_board::console::System;
use fc85_board::video::RASTER_W;
use fc85_chips::hd68000::{Bus, BusReply, Size, fc};
use fc85_core::time::{PERIOD_2CLK, PERIOD_8M};

/// 試験の CPU：S0 の時刻を進めながらバスサイクルを出す（video_clock.rs と同じ）。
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

    fn done(&mut self, r: BusReply) -> BusReply {
        self.clock += match r {
            BusReply::Ok { waits, .. } => 4 + u64::from(waits),
            BusReply::BusError { clocks } => u64::from(clocks),
        };
        r
    }

    fn rw(&mut self, addr: u32) -> u16 {
        let r = self
            .sys
            .read(self.clock, addr, fc::SUPERVISOR_DATA, Size::Word);
        match self.done(r) {
            BusReply::Ok { data, .. } => data,
            r => panic!("{addr:#x}: {r:?}"),
        }
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self
            .sys
            .write(self.clock, addr, fc::SUPERVISOR_DATA, Size::Word, v);
        match self.done(r) {
            BusReply::Ok { .. } => {}
            r => panic!("{addr:#x}: {r:?}"),
        }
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

    fn frame(&self) -> Vec<u16> {
        self.sys.ports.acrtc.video.frame.clone()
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

/// 16 色がどれも違うパレット。
const PALETTE: [u16; 16] = [
    0x000, 0xF00, 0x0F0, 0x00F, 0xFF0, 0x0FF, 0xF0F, 0xFFF, 0x800, 0x080, 0x008, 0x888, 0xF80,
    0x8F0, 0x08F, 0x444,
];

fn index_of(c: u16) -> usize {
    PALETTE
        .iter()
        .position(|&p| p == c)
        .expect("パレットにない色")
}

/// パレットと VRAM を埋めて案B を始める（`acrtcbus` を先に入れる試験のため、ACRTC の設定の前に `before` を呼ぶ）。
fn colorful_with(before: impl FnOnce(&mut Cpu)) -> Cpu {
    let mut c = Cpu::new();
    for (i, rgb) in PALETTE.into_iter().enumerate() {
        c.ww(0x27_0000 + 2 * i as u32, rgb);
    }
    for (w, v) in c.sys.ports.acrtc.vram.0.iter_mut().enumerate() {
        *v = (w as u16).wrapping_mul(0x1357);
    }
    before(&mut c);
    for (r, v) in CASE_B {
        c.acrtc(r, v);
    }
    c.frames(2);
    c
}

fn colorful() -> Cpu {
    colorful_with(|_| {})
}

/// 表示の区間（ライン 43〜234、ドット 64〜319）の画素の添字。
fn shown() -> impl Iterator<Item = usize> {
    (43..235).flat_map(|y| (64..320).map(move |x| y * RASTER_W + x))
}

fn in_display(i: usize) -> bool {
    let (y, x) = (i / RASTER_W, i % RASTER_W);
    (43..235).contains(&y) && (64..320).contains(&x)
}

#[test]
fn display_data_lines_change_the_picture_but_not_vram() {
    let mut c = colorful();
    let before = c.frame();
    let vram = c.sys.ports.acrtc.vram.0.clone();
    // 各画素の bit 0（語の D0・D4・D8・D12）を GND に。通常モードでは回路に入らない
    c.bend("vdata D0=0,D4=0,D8=0,D12=0");
    c.frames(2);
    assert_eq!(c.frame(), before);
    c.bend("mode bend");
    c.frames(2);
    let after = c.frame();
    let mut changed = 0;
    for i in shown() {
        assert_eq!(after[i], PALETTE[index_of(before[i]) & !1], "画素 {i}");
        changed += u32::from(after[i] != before[i]);
    }
    assert!(changed > 256 * 192 / 4, "{changed}");
    // 表示の外とVRAM は変わらない
    assert!(
        (0..after.len())
            .filter(|&i| !in_display(i))
            .all(|i| after[i] == before[i])
    );
    assert!(c.sys.ports.acrtc.vram.0 == vram);
    // 戻すと元の絵
    c.bend("mode normal");
    c.frames(2);
    assert_eq!(c.frame(), before);
}

#[test]
fn swapped_display_lines_move_bits_between_neighbouring_pixels() {
    let mut c = colorful();
    let before = c.frame();
    // 語の D3 と D4 を入れ替える：画素 0 の bit 3 と画素 1 の bit 0 が入れ替わる
    c.bend("mode bend");
    c.bend("vdata D3=D4,D4=D3");
    c.frames(2);
    let after = c.frame();
    // 画素は語の下位 4 bit から（ドット 64 が語の bit 3–0）
    for y in 43..235 {
        for x in (64..320).step_by(4) {
            let i = y * RASTER_W + x;
            let (p0, p1) = (index_of(before[i]), index_of(before[i + 1]));
            let q0 = (p0 & 7) | ((p1 & 1) << 3);
            let q1 = (p1 & !1) | (p0 >> 3);
            assert_eq!(
                (after[i], after[i + 1]),
                (PALETTE[q0], PALETTE[q1]),
                "ライン {y} ドット {x}"
            );
        }
    }
}

#[test]
fn a_floating_display_line_sprinkles_the_picture() {
    let mut c = colorful();
    let before = c.frame();
    c.bend("mode bend");
    c.bend("vdata D0=Z");
    c.frames(1);
    let f1 = c.frame();
    c.frames(1);
    let f2 = c.frame();
    let (mut moved, mut kept) = (0, 0);
    for i in shown().filter(|&i| i % 4 == 0) {
        let k = index_of(before[i]) & !1;
        assert!(f1[i] == PALETTE[k] || f1[i] == PALETTE[k | 1]);
        moved += u32::from(f1[i] != f2[i]);
        kept += u32::from(f1[i] == before[i]);
    }
    // 浮かせた線は読むたびに 0 か 1：フレームごとに変わり、元の色も残る
    assert!(moved > 1000 && kept > 1000, "{moved} {kept}");
}

#[test]
fn rgb_lines_swap_red_and_blue_inside_the_display_only() {
    let mut c = colorful();
    let before = c.frame();
    c.bend("mode bend");
    c.bend("rgb R0=B0,R1=B1,R2=B2,R3=B3,B0=R0,B1=R1,B2=R2,B3=R3");
    c.frames(2);
    let after = c.frame();
    let swap = |v: u16| ((v >> 8) & 0xF) | (v & 0x0F0) | ((v & 0xF) << 8);
    for i in 0..after.len() {
        if in_display(i) {
            assert_eq!(after[i], swap(before[i]), "画素 {i}");
        } else {
            assert_eq!(after[i], before[i], "画素 {i}");
        }
    }
    // 線を +5 V に固定すると、表示の区間の色の段が上がる（黒も）
    c.bend("rgb normal");
    c.bend("rgb G3=1");
    c.frames(2);
    let f = c.frame();
    assert!(shown().all(|i| f[i] == before[i] | 0x080));
    // 浮かせ：表の代わりに画素ごとに決める
    c.bend("rgb normal");
    c.bend("rgb R3=Z");
    c.frames(1);
    let f = c.frame();
    assert!(shown().all(|i| f[i] & 0x7FF == before[i] & 0x7FF));
    let hi = shown().filter(|&i| f[i] & 0x800 != 0).count();
    assert!(hi > 5000 && hi < 256 * 192 - 5000, "{hi}");
}

#[test]
fn acrtc_data_lines_bend_register_reads_and_writes() {
    let mut c = colorful();
    let sr = c.rw(0x20_0000);
    c.bend("mode bend");
    c.bend("acrtcbus D15=1,D0=D1");
    let bent = c.rw(0x20_0000);
    let want = (sr | 0x8000) & !1 | ((sr >> 1) & 1);
    assert_eq!(bent, want, "{sr:#06x}");
    c.bend("acrtcbus normal");
    assert_eq!(c.rw(0x20_0000), sr);
    // 設定の前に線を固定すると、レジスタの番号と値が化け、絵が変わる
    let reference = colorful().frame();
    let mut d = colorful_with(|d| {
        d.bend("mode bend");
        d.bend("acrtcbus D1=0,D9=1");
    });
    d.frames(1);
    assert_ne!(d.frame(), reference);
}
