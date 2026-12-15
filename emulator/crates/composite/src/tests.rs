use super::*;
use fc85_chips::hd68000::{Bus, BusReply, Size, fc};
use fc85_core::time::{PERIOD_2CLK, PERIOD_8M};

/// DAC のコードは CompositeSim の CSRT_PIX_CODE16（r が下位、B＝4）。
#[test]
fn code_puts_red_low() {
    assert_eq!(code(0x0F00), 0x000F);
    assert_eq!(code(0x00F0), 0x00F0);
    assert_eq!(code(0x000F), 0x0F00);
    assert_eq!(code(0x0123), 0x0321);
    // 上の 4 bit（パレットにない）は捨てる
    assert_eq!(code(0xF000), 0);
}

#[test]
fn codes_are_little_endian() {
    let mut out = Vec::new();
    codes(&[0x0123, 0x0F00], &mut out);
    assert_eq!(out, [0x21, 0x03, 0x0F, 0x00]);
}

#[test]
fn xrgb_swaps_red_and_blue() {
    assert_eq!(xrgb(0xFF11_2233), 0x0033_2211);
}

/// 台帳 HD63484.md §3.4 の案B（board の試験 video_clock.rs と同じ値）。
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

/// ACRTC のレジスタを書いて、1 ライン進めた本体。
fn system_with(regs: &[(u16, u16)]) -> System {
    let mut sys = System::new();
    let mut clock = 0u64;
    for &(reg, v) in regs {
        for (addr, data) in [(0x20_0000, reg), (0x20_0002, v)] {
            match sys.write(clock, addr, fc::SUPERVISOR_DATA, Size::Word, data) {
                BusReply::Ok { waits, .. } => clock += 4 + u64::from(waits),
                r => panic!("{addr:#x}: {r:?}"),
            }
        }
    }
    // 1 ライン（342 ドット×2CLK の周期）を CPU のクロックで
    clock += (342 * PERIOD_2CLK).div_ceil(PERIOD_8M);
    sys.sync(clock);
    sys
}

#[test]
fn applies_to_the_factory_clock_and_case_b() {
    let sys = system_with(&CASE_B);
    assert!(applies(&sys, &Tv::default()));
}

/// 起動した直後（BIOS が案B を書く前）は、ACRTC が表示していないので鎖を使わない。
#[test]
fn does_not_apply_before_the_display_runs() {
    assert!(!applies(&System::new(), &Tv::default()));
}

/// HSYNC の幅だけを変えても、バンドルの同期と合わないので鎖を使わない。
#[test]
fn does_not_apply_to_another_hsync_width() {
    let mut regs = CASE_B;
    regs[0].1 = 0xAA0C;
    let sys = system_with(&regs);
    assert!(Tv::default().status(&sys).normal());
    assert!(!applies(&sys, &Tv::default()));
}

/// 映像のクロックを替えると、テレビの模型（DR-078）に戻す。
#[test]
fn does_not_apply_to_a_bent_video_clock() {
    let mut sys = system_with(&CASE_B);
    sys.bend("mode bend").unwrap();
    sys.bend("clock video 21.4757e6").unwrap();
    let t = sys.now() + 2000;
    sys.sync(t);
    assert!(!applies(&sys, &Tv::default()));
}

/// 色副搬送波を音で動かすと（DR-227）、中心が公称のままでもテレビの模型に戻す。
#[test]
fn does_not_apply_to_a_subcarrier_moved_by_the_sound() {
    let mut sys = system_with(&CASE_B);
    sys.bend("mode bend").unwrap();
    sys.bend("vco sc 300").unwrap();
    assert!(Tv::default().status(&sys).normal());
    assert!(!applies(&sys, &Tv::default()));
    // 映像のクロックを動かしても（DR-228）。外の色副搬送波を公称にしても
    sys.bend("vco sc off").unwrap();
    sys.bend("clock sc 3579545.4545").unwrap();
    sys.bend("vco video 1000").unwrap();
    assert!(!applies(&sys, &Tv::default()));
}
