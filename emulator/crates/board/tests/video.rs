//! 映像の出力段（`video.rs`）と HD63484 の表示の試験。68000 のコアを使わず、試験がバスサイクルを直接出す。
//! 期待値は台帳 HD63484.md §3.4（案B）・§4.5（画素の順）・§4.8 と U85（台帳の出典）の手計算で取る。
//! 案B：表示は 64〜319 ドット、ラスタ 43〜234。背景は 60 から 4 ドットごとに読む（1 サイクルの前読み）。

use fc85_board::console::System;
use fc85_board::video::RASTER_W;
use fc85_chips::hd68000::{Bus, BusReply, Size, fc};
use fc85_core::time::{PERIOD_2CLK, PERIOD_16M, Time};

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
        match self
            .sys
            .write(self.clock, addr, fc::SUPERVISOR_DATA, Size::Word, v)
        {
            BusReply::Ok { waits, .. } => self.clock += 4 + u64::from(waits),
            r => panic!("{addr:#x}: {r:?}"),
        }
    }

    fn acrtc(&mut self, reg: u16, v: u16) {
        self.ww(0x20_0000, reg);
        self.ww(0x20_0002, v);
    }

    /// 案B（台帳 §3.4）。パレットは番号 i を $0100＋i（見分けられる色）、0 は $0F0F にする。
    fn case_b() -> Self {
        let mut c = Self::new();
        for i in 0..16u16 {
            c.ww(0x27_0000 + 2 * u32::from(i), pal(i));
        }
        for (r, v) in [
            (0x82, 0xAA0D),
            (0x84, 0x127F),
            (0x86, 0x0106),
            (0x88, 0x2703),
            (0x8A, 0x00C0),
            (0xC2, 0x0040),
            (0xCA, 0x0040),
            (0xCC, 0x0000),
            (0xCE, 0x0000),
            (0x02, 0x0200),
            (0x04, 0xC008),
        ] {
            c.acrtc(r, v);
        }
        c
    }

    fn idle(&mut self, n: u64) {
        self.clock += n;
        self.sys.sync(self.clock);
    }

    fn beam(&self) -> (u16, u16) {
        self.sys.ports.acrtc.acrtc.beam()
    }

    /// ラスタ `raster` のドット `dot` 以降（同じラスタ）まで進める。
    fn until(&mut self, raster: u16, dot: u16) {
        for _ in 0..200_000 {
            let (d, r) = self.beam();
            if r == raster && d >= dot {
                return;
            }
            self.idle(1);
        }
        panic!("ラスタ {raster} に来ない");
    }

    /// 次のフレームを全部描かせる。
    fn frame(&mut self) {
        self.until(0, 0);
        self.until(1, 0);
        self.until(0, 0);
    }

    fn px(&self, raster: usize, dot: usize) -> u16 {
        self.sys.ports.acrtc.video.frame[raster * RASTER_W + dot]
    }

    fn row(&self, raster: usize, dots: std::ops::Range<usize>) -> Vec<u16> {
        dots.map(|d| self.px(raster, d)).collect()
    }
}

fn pal(i: u16) -> u16 {
    if i == 0 { 0x0F0F } else { 0x100 + i }
}

#[test]
fn background_starts_at_disp1_after_the_prefetch() {
    let mut c = Cpu::case_b();
    c.sys.ports.acrtc.vram.0[0] = 0x4321;
    c.sys.ports.acrtc.vram.0[1] = 0x8765;
    c.frame();
    // 画素 0 は DISP1 の頭（64）。左端の画素が LSB の側（台帳 §4.5）
    assert_eq!(c.px(43, 63), 0, "DISP1 の外は黒");
    assert_eq!(c.row(43, 64..73), [1, 2, 3, 4, 5, 6, 7, 8, 0].map(pal));
    assert_eq!(c.px(43, 319), pal(0));
    assert_eq!(c.px(43, 320), 0);
}

#[test]
fn hsd_scrolls_the_picture_left_by_dots() {
    // SAR1 の SDA（rCC bit 11–8）＝1：属性の HSD でシフトレジスタを 1 ドット早く入れる [P]（U85 p.40–42、p.55）
    let mut c = Cpu::case_b();
    c.sys.ports.acrtc.vram.0[0] = 0x4321;
    c.sys.ports.acrtc.vram.0[1] = 0x8765;
    c.acrtc(0xCC, 0x0100);
    c.frame();
    assert_eq!(c.row(43, 64..72), [2, 3, 4, 5, 6, 7, 8, 0].map(pal));
    // SDA＝3：3 ドット
    c.acrtc(0xCC, 0x0300);
    c.frame();
    assert_eq!(c.row(43, 64..70), [4, 5, 6, 7, 8, 0].map(pal));
}

#[test]
fn horizontal_zoom_widens_each_pixel() {
    // ZFR（rEA）の HZF＝1：同じ番地を 2 表示サイクル出し、1 画素を 2 ドット（U85 p.110）
    let mut c = Cpu::case_b();
    c.sys.ports.acrtc.vram.0[0] = 0x4321;
    c.sys.ports.acrtc.vram.0[1] = 0x8765;
    c.acrtc(0xEA, 0x1000);
    c.frame();
    assert_eq!(
        c.row(43, 64..82),
        [1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 0, 0].map(pal)
    );
}

#[test]
fn window_shows_one_display_cycle_after_disp2() {
    // ウィンドウ：96〜159 ドット（DISP2）、ラスタ 53〜62、SAR3＝$3000（U85 p.83–84、p.89–90）。前読みがないので、
    // 語は 100〜163 に出る [V]。背景はラスタ 53 が基本画面の行 10
    let mut c = Cpu::case_b();
    for a in 0x3000..0x3100 {
        c.sys.ports.acrtc.vram.0[a] = 0xFFFF;
    }
    for a in 640..704 {
        c.sys.ports.acrtc.vram.0[a] = 0x1111;
    }
    for (r, v) in [
        (0x92, 0x221F),
        (0x94, 49),
        (0x96, 10),
        (0xDA, 0x10),
        (0xDE, 0x3000),
    ] {
        c.acrtc(r, v);
    }
    c.acrtc(0x06, 0x4300);
    c.frame();
    assert_eq!(c.row(53, 92..101), [1, 1, 1, 1, 1, 1, 1, 1, 15].map(pal));
    assert_eq!(c.row(53, 162..166), [15, 15, 1, 1].map(pal));
    assert_eq!(c.px(52, 120), pal(0));
    assert_eq!(c.px(63, 120), pal(0));
    // ブランク（SE3＝10）：穴は 0 の語
    c.acrtc(0x06, 0x4200);
    c.frame();
    assert_eq!(c.row(53, 96..101), [1, 1, 1, 1, 0].map(pal));
    assert_eq!(c.px(53, 163), pal(0));
    assert_eq!(c.px(53, 164), pal(1));
}

#[test]
fn blanked_split_is_black_and_the_base_moves_down() {
    // 上画面（SP0＝16）をブランク（SE0＝10）：DISP1 が出ないので黒。基本画面はラスタ 59 から（U85 p.75–78）
    let mut c = Cpu::case_b();
    c.sys.ports.acrtc.vram.0[0] = 0x4321;
    c.acrtc(0x8C, 16);
    c.acrtc(0x06, 0x6000);
    c.frame();
    assert!(c.row(50, 0..RASTER_W).iter().all(|&p| p == 0));
    assert_eq!(c.row(59, 64..68), [1, 2, 3, 4].map(pal));
}

#[test]
fn cursor_inverts_the_palette_index() {
    // グラフィックカーソル（CDR＝$8800：CM＝10、常に表示）。CXS 40、CXE 41 → 80〜83 ドット、
    // CYS＝CYE＝50 → ラスタ 53（U85 p.94、p.107–109）。番号を XOR $F [P]
    let mut c = Cpu::case_b();
    c.sys.ports.acrtc.vram.0[10 * 64 + 4] = 0x0003;
    for (r, v) in [(0x98, 0x2928), (0x9A, 50), (0x9C, 50), (0xE8, 0x8800)] {
        c.acrtc(r, v);
    }
    c.frame();
    assert_eq!(c.row(53, 78..86), [0, 0, 12, 15, 15, 15, 0, 0].map(pal));
    assert_eq!(c.px(54, 81), pal(0));
}

#[test]
fn blink1_drops_bit_3_of_the_index() {
    // BCR（r90）の BON1＝1、BOFF1＝0：BLINK1 は常に High（U85 p.92–93）。番号の bit 3 を 0 にする [P]
    let mut c = Cpu::case_b();
    c.sys.ports.acrtc.vram.0[0] = 0x00A9;
    c.acrtc(0x90, 0x1000);
    c.frame();
    assert_eq!(c.row(43, 64..66), [1, 2].map(pal));
    c.acrtc(0x90, 0x0000);
    c.frame();
    assert_eq!(c.row(43, 64..66), [9, 10].map(pal));
}

#[test]
fn palette_copy_moves_one_entry_per_slot() {
    // video.md §08（DR-161、DR-162）：HSYNC の始まり hs の後、縁 A＝hs/P16＋2 で写しの印を立て、A の後の最初の
    // q0 の縁 s から 16 スロット（4 µs）。スロット k の縁 s＋4k＋3 で表の k が新しくなる。2CLK ごとに、その
    // 立上りの縁までに新しくなった語の数を確かめる
    let mut c = Cpu::case_b();
    c.until(100, 200);
    for i in 0..16u16 {
        c.ww(0x27_0000 + 2 * u32::from(i), 0x200 + i);
    }
    let (_, r) = c.beam();
    let mut counts = Vec::new();
    for d in 0..30 {
        c.until(r + 1, d);
        let (dot, _) = c.beam();
        let v = &c.sys.ports.acrtc.video;
        let s = ((v.hsync_at / PERIOD_16M + 2) / 4 + 1) * 4;
        let m = (v.hsync_at + Time::from(dot) * PERIOD_2CLK) / PERIOD_16M;
        let done = if m < s + 3 {
            0
        } else {
            ((m - s - 3) / 4 + 1).min(16)
        };
        for i in 0..16u16 {
            let want = if u64::from(i) < done {
                0x200 + i
            } else {
                pal(i)
            };
            assert_eq!(v.front[usize::from(i)], want, "ドット {dot} の表の {i}");
        }
        counts.push(done);
    }
    assert_eq!(counts.first(), Some(&0));
    assert_eq!(counts.last(), Some(&16));
}

#[test]
fn direct_writes_flash_the_old_colour_then_black_then_the_new() {
    // DIRECT（DR-027、video.md §08）：VPC が S4 の縁 g（S0 の縁＋4）で受け、g＋1〜g＋4 は表の番地が CPU の
    // 番地に切り替わる。g＋1・g＋2 は古い色、g＋3 は表の WE で出力が浮いて黒、g＋4 は新しい色。ほかの画素は
    // 番号 0 のまま。DTACK は g＋7 の縁（3 待ち）
    let mut c = Cpu::case_b();
    c.frame();
    c.ww(0x27_0020, 1);
    c.until(100, 150);
    let at = c.clock;
    c.ww(0x27_000A, 0x0F00);
    assert_eq!(c.clock, at + 7);
    c.until(100, 250);
    let v = &c.sys.ports.acrtc.video;
    assert_eq!((v.back[5], v.front[5]), (0x0F00, 0x0F00));
    let g = 2 * at + 4;
    let hs: Time = v.hsync_at;
    let mut noisy = Vec::new();
    for d in 64..240 {
        let m = (hs + d as Time * PERIOD_2CLK) / PERIOD_16M;
        let want = match m.checked_sub(g) {
            Some(1 | 2) => pal(5),
            Some(3) => 0,
            Some(4) => 0x0F00,
            _ => pal(0),
        };
        if want != pal(0) {
            noisy.push(d);
        }
        assert_eq!(c.px(100, d), want, "ドット {d}");
    }
    assert!((1..=2).contains(&noisy.len()), "{noisy:?}");
}

#[test]
fn vblank_follows_the_previous_raster_and_hblank_follows_disp1() {
    // video.md §07（DR-161）：VBlank は前のラスタに DISP1 がなかったことで、HSYNC の始まりで変わる。案B の
    // DISP1 はラスタ 43〜234 なので、VBlank はラスタ 236 から 43 まで。HBlank は DISP1 が出ていないこと
    let mut c = Cpu::case_b();
    c.frame();
    let levels = |c: &Cpu| c.sys.ports.acrtc.video.blank_levels();
    c.until(234, 100);
    assert_eq!(levels(&c), (false, false));
    c.until(234, 330);
    assert_eq!(levels(&c), (false, true));
    c.until(235, 100);
    assert_eq!(levels(&c), (false, true));
    c.until(236, 5);
    assert_eq!(levels(&c), (true, true));
    c.until(240, 100);
    assert_eq!(levels(&c), (true, true), "VBlank のラスタは HBlank のまま");
    c.frame();
    c.until(43, 100);
    assert_eq!(levels(&c), (true, false));
    c.until(44, 5);
    assert_eq!(levels(&c), (false, true));
}

#[test]
fn line_cmp_picks_one_raster_by_the_low_8_bits() {
    // video.md §07：HBlank の立上り（DISP1 の終わり）で HBL の保留を立てる。LINE_CMP は 8 bit で、LINE の
    // 下位 8 bit と比べる。LINE はラインの 2CLK 1 からそのラスタ
    let mut c = Cpu::case_b();
    c.frame();
    c.ww(0x27_0026, 0x164);
    c.ww(0x27_0022, 0x0006);
    c.until(99, 330);
    assert_eq!(c.sys.ports.acrtc.video.pending, 0);
    c.until(100, 300);
    assert_eq!(c.sys.ports.acrtc.video.raster, 100);
    assert_eq!(c.sys.ports.acrtc.video.pending, 0);
    c.until(100, 330);
    assert_eq!(c.sys.ports.acrtc.video.pending, 0x0200);
}

#[test]
fn drawing_races_the_beam() {
    // ラスタ 60（基本画面の行 17）で画面全体（64 語×192 行）の CLR を始める。描画は表示サイクルの合間に進み
    // （表示のラスタで約 91 語＝1.4 行）、語はその時刻に VRAM に入る。このフレームでは、ビームが先に通った行は
    // 古いまま、CLR がビームを追い越した後（ラスタ 100 ごろ）の行は新しい
    let mut c = Cpu::case_b();
    c.until(60, 0);
    c.acrtc(0x00, 0x5800); // CLR
    c.ww(0x20_0002, 0xFFFF);
    c.ww(0x20_0002, 63);
    c.ww(0x20_0002, (-191i16) as u16);
    c.until(236, 0);
    assert_eq!(c.px(43, 100), pal(0), "行 0 はこのフレームでは古い");
    assert_eq!(c.px(80, 100), pal(0), "行 37 はビームが先");
    assert_eq!(c.px(200, 100), pal(15), "行 157 は追い越した後");
    c.frame();
    assert!((43..235).all(|r| c.px(r, 64) == pal(15) && c.px(r, 319) == pal(15)));
}
