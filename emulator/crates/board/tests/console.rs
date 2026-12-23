//! 本体のバス（段階 3）の試験。68000 のコアを使わず、試験がバスサイクルを直接出す。
//! 期待値は仕様書 §05・§09、DR-016、DR-024、DR-026、DR-027、DR-028、DR-052、DR-053 と、
//! 台帳 HD68000.md §2.5、host-acrtc-interface.md §5、HD63484.md §3.4・§4.5 からの手計算で取る。

use fc85_board::analog::SigWiring;
use fc85_board::console::{
    BERR_CYCLE_CLOCKS, BRIDGE_TIMEOUT_DATA, BRIDGE_TIMEOUT_WAITS, MIDI_OUT_KEEP, System,
    acrtc_timing,
};
use fc85_board::video::{RASTER_W, VIRQ_VBL, VIRQ_VBL_EN};
use fc85_chips::hd68000::{Bus, BusReply, IackReply, Size, fc};
use fc85_core::time::{PERIOD_2CLK, PERIOD_8M};

/// 試験の CPU：S0 の時刻を進めながらバスサイクルを出す。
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

    fn rd(&mut self, addr: u32, size: Size) -> BusReply {
        let r = self.sys.read(self.clock, addr, fc::SUPERVISOR_DATA, size);
        self.done(r)
    }

    fn wr(&mut self, addr: u32, size: Size, v: u16) -> BusReply {
        let r = self
            .sys
            .write(self.clock, addr, fc::SUPERVISOR_DATA, size, v);
        self.done(r)
    }

    fn rw(&mut self, addr: u32) -> u16 {
        match self.rd(addr, Size::Word) {
            BusReply::Ok { data, .. } => data,
            r => panic!("{addr:#x}: {r:?}"),
        }
    }

    fn ww(&mut self, addr: u32, v: u16) {
        match self.wr(addr, Size::Word, v) {
            BusReply::Ok { .. } => {}
            r => panic!("{addr:#x}: {r:?}"),
        }
    }

    /// ACRTC のレジスタに書く（AR、データ）。
    fn acrtc(&mut self, reg: u16, v: u16) {
        self.ww(0x20_0000, reg);
        self.ww(0x20_0002, v);
    }

    /// 台帳 HD63484.md §3.4 の案B（256×192、4bpp、262 ライン）。
    fn acrtc_case_b(&mut self) {
        for (r, v) in [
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
        ] {
            self.acrtc(r, v);
        }
    }

    /// `n` クロック何もしない。
    fn idle(&mut self, n: u64) {
        self.clock += n;
        self.sys.sync(self.clock);
    }
}

const BERR: BusReply = BusReply::BusError {
    clocks: BERR_CYCLE_CLOCKS,
};

/// 1 フレーム（262 ライン×342 ドット）の CPU クロック数（切上げ）。
fn frame_clocks() -> u64 {
    (262 * 342 * PERIOD_2CLK).div_ceil(PERIOD_8M)
}

#[test]
fn memories_decode_to_the_address_map() {
    let mut c = Cpu::new();
    c.sys.boot_rom[0..4].copy_from_slice(&[0x12, 0x34, 0x56, 0x78]);
    c.sys.ports.char_rom[1] = 0xA5;
    // Boot ROM：1 ウェイト（DR-026）。書込みは捨てて DTACK を返す
    assert_eq!(
        c.rd(0, Size::Word),
        BusReply::Ok {
            data: 0x1234,
            waits: 1
        }
    );
    assert_eq!(
        c.rd(3, Size::Byte),
        BusReply::Ok {
            data: 0x78,
            waits: 1
        }
    );
    assert!(matches!(c.wr(0, Size::Word, 0), BusReply::Ok { .. }));
    assert_eq!(c.sys.boot_rom[0], 0x12);
    // 文字 ROM：偶数番地の上位レーンに 32 KiB。1 ウェイト（DR-031）
    assert_eq!(
        c.rd(0x01_0002, Size::Byte),
        BusReply::Ok {
            data: 0xA5,
            waits: 1
        }
    );
    assert_eq!(
        c.rd(0x01_0002, Size::Word),
        BusReply::Ok {
            data: 0xA5FF,
            waits: 1
        }
    );
    assert_eq!(
        c.rd(0x01_0003, Size::Byte),
        BusReply::Ok {
            data: 0xFF,
            waits: 1
        }
    );
    // Main RAM：big-endian、バイトとワード
    c.ww(0x10_0000, 0xBEEF);
    assert!(matches!(
        c.wr(0x10_0003, Size::Byte, 0x42),
        BusReply::Ok { .. }
    ));
    assert_eq!(c.rw(0x10_0000), 0xBEEF);
    assert_eq!(c.rw(0x10_0002), 0x0042);
    assert_eq!(c.sys.main_ram[0..4], [0xBE, 0xEF, 0x00, 0x42]);
    // Staging RAM は Fabric の port 0 と同じ配列
    c.ww(0x12_0010, 0x1357);
    assert_eq!(c.sys.ports.staging[0x10..0x12], [0x13, 0x57]);
    // 割り当てのない番地、カートリッジがないときの窓、16 bit のレジスタのバイト幅はバスエラー
    for a in [
        0x02_0000, 0x13_0000, 0x29_0000, 0x40_0000, 0x50_0000, 0xFF_FFFE,
    ] {
        assert_eq!(c.rd(a, Size::Word), BERR, "{a:#x}");
    }
    for a in [
        0x20_0000, 0x22_0000, 0x23_0000, 0x24_0000, 0x25_0000, 0x26_0000, 0x27_0000,
    ] {
        assert_eq!(c.rd(a, Size::Byte), BERR, "{a:#x}");
    }
    assert_eq!(c.sys.log.bus_errors, 13);
    // カートリッジの有無は INPUT_IRQ_STATUS の bit 4（端子 /CART、読出し専用。DR-095）
    assert_eq!(c.rw(0x26_0018) & 0x10, 0);
    c.ww(0x26_0018, 0xFFFF);
    // カートリッジ：1 ウェイト
    c.sys.cart = Some(vec![0xCA, 0xFE, 0xBA, 0xBE]);
    assert_eq!(c.rw(0x26_0018), 0x10);
    c.ww(0x26_0018, 0x10);
    assert_eq!(c.rw(0x26_0018), 0x10, "bit 4 は書いても消えない");
    assert_eq!(
        c.rd(0x40_0002, Size::Word),
        BusReply::Ok {
            data: 0xBABE,
            waits: 1
        }
    );
    assert_eq!(
        c.rd(0x40_0004, Size::Word),
        BusReply::Ok {
            data: 0xFFFF,
            waits: 1
        }
    );
}

#[test]
fn staging_waits_follow_the_500ns_frame() {
    // DR-024：S0 の 4 クロックの枠の中の位置で、読出しは 0、0、2、1（平均 0.75）。書込みは X の頭で AS を
    // 見たときだけ受けるので 0、3、2、1（hostbus.md §08、DR-152）
    let mut c = Cpu::new();
    for write in [false, true] {
        for p in 0..4 {
            c.clock = c.clock.next_multiple_of(4) + 4 + p;
            let r = if write {
                c.wr(0x12_0000, Size::Word, 0x1234)
            } else {
                c.rd(0x12_0000, Size::Word)
            };
            let exp = if write { [0, 3, 2, 1] } else { [0, 0, 2, 1] };
            match r {
                BusReply::Ok { waits, .. } => {
                    assert_eq!(waits, exp[p as usize], "位相 {p} 書込み {write}")
                }
                r => panic!("{r:?}"),
            }
        }
    }
}

#[test]
fn staging_slot_is_the_x_the_circuit_uses() {
    // DR-157（staging.md §03）：CPU が RAM に触れる X のスロット（頭は縁 4x、x は奇数）。読出しは、68000 が
    // データを取る S7 の立下りに、ラッチがその X の値を出している（X の q3 から次の S の q2 の前まで）。
    // 書込みは、S2 の縁の後に AS が下がるので、S2 より後の最初の X の頭
    for at in 0..16u64 {
        let e0 = 2 * at;
        let x = System::staging_slot(at, false);
        assert_eq!(x % 2, 1, "at {at}");
        let s7 = e0 + 7 + 2 * u64::from(System::staging_waits(at, false));
        assert!((4 * x + 3..4 * x + 6).contains(&s7), "読出し at {at}");
        let x = System::staging_slot(at, true);
        assert_eq!(x % 2, 1, "at {at}");
        assert!(4 * x > e0 + 2 && 4 * x <= e0 + 2 + 8, "書込み at {at}");
        // DTACK を認識する立下り（S4 の後の w 番目の立下り）は、その X の中
        let f = e0 + 5 + 2 * u64::from(System::staging_waits(at, true));
        assert!((4 * x..4 * x + 4).contains(&f), "書込みの DTACK at {at}");
    }
}

#[test]
fn char_rom_arbiter_waits() {
    // DR-155、DR-156（staging.md §04）：取り合いがなければどの位相でも 1 ウェイト。Fabric が port 9 を R9 R9 W の
    // 繰返しで読むと最大 7、STOP で切れた読出し（R9 と空き）が 1 つ挟まると最大 11
    // （tools/staging/staging_logic.py の worst_wait と同じ並び）
    for at in 100..108 {
        assert_eq!(System::char_rom_waits(at, |_| false), 1, "at {at}");
    }
    let (mut dense, mut drop) = (0, 0);
    for cut in [None, Some(0), Some(1), Some(2), Some(3), Some(4), Some(5)] {
        let mut slots = Vec::new();
        for i in 0..16 {
            if Some(i) == cut {
                slots.extend([true, false]);
            } else {
                slots.extend([true, true, false]);
            }
        }
        for e0 in (8..4 * slots.len() as u64 - 160).step_by(2) {
            let w = System::char_rom_waits(e0 / 2, |k| slots.get(k as usize) == Some(&true));
            if cut.is_none() {
                dense = dense.max(w);
            } else {
                drop = drop.max(w);
            }
        }
    }
    assert_eq!((dense, drop), (7, 11));
    // 2 スロット目の後の q1 の縁で CPU に戻し、4 つ目の縁で閉じ、次の偶数の縁で DTACK：スロット 10・11 が
    // port 9 で、S0 がスロット 11 の q0（縁 44）なら、q1(12)＝縁 49 で戻して縁 53 で閉じ、縁 54 で DTACK
    assert_eq!(System::char_rom_waits(22, |k| k == 10 || k == 11), 3);
}

#[test]
fn char_rom_waits_follow_the_fabric() {
    // Fabric が文字 ROM から Temporal RAM へ続けて読む間、CPU の文字 ROM の読出しは、記録した port 9 の要求の
    // スロットから調停器の算法で決まる待ちになる（DR-156）
    let mut c = Cpu::new();
    c.sys.ports.char_rom[0] = 0x5A;
    let f = 0x25_0000;
    for (off, v) in [
        (0x00, 9),
        (0x02, 6),
        (0x06, 0),
        (0x0C, 4000),
        (0x0E, 1),
        (0x12, 0),
        (0x1A, 0),
    ] {
        c.ww(f + off, v);
    }
    c.idle(8);
    c.ww(f + 0x1C, 1);
    let mut hist = [0u32; 12];
    for i in 0..300u64 {
        let at = c.clock;
        let w = match c.rd(0x01_0000, Size::Byte) {
            BusReply::Ok { data, waits } => {
                assert_eq!(data, 0x5A);
                waits
            }
            r => panic!("{r:?}"),
        };
        assert_eq!(
            w,
            System::char_rom_waits(at, |k| c.sys.rq9_slot(k)),
            "at {at}"
        );
        hist[w as usize] += 1;
        c.clock += i % 3;
    }
    assert!(hist[1] > 0, "{hist:?}");
    assert!(hist[2..].iter().sum::<u32>() > 100, "{hist:?}");
    assert!(hist[8..].iter().all(|&n| n == 0), "{hist:?}");
}

#[test]
fn the_fabric_reads_the_capture_ram_through_port_8() {
    // 映像入力基板（DR-209）：port 8 は読む側の面を byte の番地で読み、SRC_STEP で歩進する
    let mut c = Cpu::new();
    c.sys.ports.modules |= 1 << 8;
    let bank = usize::from(c.sys.ports.capture.read_bank);
    for (i, b) in c.sys.ports.capture.banks[bank]
        .iter_mut()
        .enumerate()
        .take(64)
    {
        *b = i as u8;
    }
    let f = 0x25_0000;
    for (off, v) in [
        (0x00, 8),      // SRC：port 8
        (0x02, 0),      // DST：Staging RAM
        (0x06, 1),      // SRC_ADDR
        (0x0A, 0x100),  // DST_ADDR
        (0x0C, 16),     // COUNT
        (0x0E, 2),      // SRC_STEP
        (0x10, 1),      // DST_STEP
        (0x12, 0),      // FORMAT：8 bit
        (0x14, 0xFFFF), // MASK
        (0x1A, 0),      // TRIGGER：すぐ
    ] {
        c.ww(f + off, v);
    }
    c.idle(8);
    c.ww(f + 0x1C, 1);
    c.idle(2000);
    assert_eq!(c.rw(f + 0x1E) & 0x0A, 0x02, "DONE で ERROR なし");
    let got: Vec<u8> = c.sys.ports.staging[0x100..0x110].to_vec();
    let want: Vec<u8> = (0..16).map(|k| 1 + 2 * k).collect();
    assert_eq!(got, want);
}

#[test]
fn vpa_cycles_take_10_to_19_clocks() {
    // 台帳 HD68000.md §2.5：E の位相 10 通りで 10〜19 クロックが 1 回ずつ
    let mut totals: Vec<u32> = (0..10).map(|at| 4 + System::vpa_waits(at)).collect();
    totals.sort();
    assert_eq!(totals, (10..=19).collect::<Vec<_>>());
    // IACK もオートベクタの VPA サイクル
    let mut s = System::new();
    assert_eq!(
        s.iack(3, 6),
        IackReply::Autovector {
            waits: System::vpa_waits(3)
        }
    );
}

#[test]
fn acrtc_accesses_take_3_or_4_waits() {
    // host-acrtc-interface.md §5.2：S4 で CS を登録し DTACK を直結すると 2〜4 ウェイト（中央の遅れの条件で
    // 2：5%、3：67%、4：28%）。A 基板の ABR（DR-158）は S4 の縁で CQ を立て、CS をその半周期後の 74S74 から
    // 出す（S0＋3780＋774）。ACRTC の DTACK は ADC（PAL16L8A、中央 12.5 ns）を通る。T1 は S0＋5159 以後の
    // 最初の 2CLK の立上り（x＝T1−5159 は 0〜2815 で一様）で、DTACK を取り込めるのは T1＋2816＋1019 の後の
    // 最初の立下り：x ≤ 1400 なら S0＋10395（3 ウェイト）、それより後なら S0＋12285（4 ウェイト）
    let mut hist = [0u32; 8];
    for phase in 0..PERIOD_2CLK {
        let (_, w) = acrtc_timing(0, phase);
        hist[w as usize] += 1;
    }
    assert_eq!(hist, [0, 0, 0, 1401, 1415, 0, 0, 0]);
    // バスの上でも 3〜4
    let mut c = Cpu::new();
    for _ in 0..50 {
        match c.rd(0x20_0000, Size::Word) {
            BusReply::Ok { waits, .. } => assert!((3..=4).contains(&waits)),
            r => panic!("{r:?}"),
        }
        c.clock += 1;
    }
    // SR（上位バイトは 1）。初期は CED・WFR・WFE
    assert_eq!(c.rw(0x20_0000), 0xFF23);
}

/// ACRTC の書込み FIFO（AR＝0）にコマンドとパラメータを書く。満杯（SR の WFR＝0）なら待つ。
fn acrtc_fifo(c: &mut Cpu, words: &[u16]) {
    c.ww(0x20_0000, 0);
    for &w in words {
        while c.rw(0x20_0000) & 0x02 == 0 {
            c.idle(4);
        }
        c.ww(0x20_0002, w);
    }
}

#[test]
fn acrtc_accesses_and_port1_dma_wait_for_each_other() {
    // ブリッジの調停（ABR、DR-158。video.md §04）：Fabric の DMA の語が ACRTC の R/W と RS を使っている間、
    // 68000 の ACRTC のアクセスは CQ を立てられず、切替（FS）とその 1 縁遅れ（FSD）が戻るまで待つ（S4 から
    // 最大 16 縁＝8 クロック）。CQ の間は DMA の DACK が出ない。どちらの値も崩れない
    let mut c = Cpu::new();
    // ACRTC：DMA を許し（サイクルスチール）、画面 0 の MW を 0x40、STR＝1（acrtc_port.rs の Rig と同じ）
    c.acrtc(0x02, 0x2A00);
    c.acrtc(0xC2, 0x40);
    c.acrtc(0x04, 0xC000);
    // RWP＝0x1000、DWT で 256 語×1 行
    acrtc_fifo(&mut c, &[0x080C, 0x0001, 0x080D, 0x0000, 0x2800, 255, 0]);
    for i in 0..256 {
        c.sys.ports.temporal.mem[i] = i as u8;
    }
    // Fabric のチャネル 0：Temporal RAM（port 7）から port 1 へ 256 語、8 bit をゼロ拡張
    let f = 0x25_0000;
    for (off, v) in [
        (0x00, 7),
        (0x02, 1),
        (0x06, 0),
        (0x0A, 0),
        (0x0C, 256),
        (0x0E, 1),
        (0x10, 1),
        (0x12, 2),
        (0x1A, 0),
    ] {
        c.ww(f + off, v);
    }
    c.sys.slot_trace = Some(Vec::new());
    c.ww(f + 0x1C, 1);
    let mut hist = [0u32; 16];
    for i in 0..400u64 {
        match c.rd(0x20_0000, Size::Word) {
            BusReply::Ok { data, waits } => {
                assert_eq!(data >> 8, 0xFF, "SR の上位バイト");
                hist[waits as usize] += 1;
            }
            r => panic!("{r:?}"),
        }
        c.clock += i % 5;
    }
    // 待たされなければ 3〜4 ウェイト。DMA の語を待つと、上限の 4＋8＝12 まで延びる
    assert!(hist[..3].iter().all(|&n| n == 0), "{hist:?}");
    assert!(hist[13..].iter().all(|&n| n == 0), "{hist:?}");
    assert!(hist[3] + hist[4] > 50, "{hist:?}");
    assert!(hist[5..].iter().sum::<u32>() > 100, "{hist:?}");
    assert!(hist[12] > 0, "{hist:?}");
    for _ in 0..100_000 {
        if c.sys.fabric.status(0) & 0x01 == 0 {
            break;
        }
        c.idle(8);
    }
    assert_eq!(c.sys.fabric.status(0), 0x02, "DONE");
    for _ in 0..1000 {
        if c.sys.ports.acrtc.acrtc.idle() {
            break;
        }
        c.idle(8);
    }
    assert!((0..256).all(|i| c.sys.ports.acrtc.vram.0[0x1000 + i] == i as u16));
    // port 1 のアクセスの長さ（スロット）：待たされなければ 4〜5（acrtc_port.rs）。CQ を待つ語は延びるが、
    // エミュレータの CQ は S4 から次の S0 まで（待ち 4 で 12 縁＝3 スロット）なので、8 スロットを超えない
    let mut lens = [0u32; 16];
    let mut n = 0;
    for r in c.sys.slot_trace.as_ref().unwrap() {
        if r.access.is_some_and(|a| a.port == 1) {
            n += 1;
            if r.access_done {
                lens[n] += 1;
                n = 0;
            }
        }
    }
    assert_eq!(lens.iter().sum::<u32>(), 256);
    assert!(lens[..4].iter().all(|&n| n == 0), "{lens:?}");
    assert!(lens[9..].iter().all(|&n| n == 0), "{lens:?}");
    assert!(lens[6..].iter().sum::<u32>() > 0, "{lens:?}");
}

#[test]
fn byte_writes_reach_the_acrtc_as_words_and_end_in_a_bus_error() {
    // ADC は書込みを幅によらず選ぶ（S4 の縁では UDS・LDS が見えない）。68000 はバイトの書込みで同じバイトを
    // 両方のレーンに出すので、ACRTC は語として受ける。DTACK と BRG は語のときだけなので、バスエラー
    // （67 クロック）で終わる（video.md §04、DR-158）。0x08 は FIFO に 0x0808（WPR、XMIN）として入る
    let mut c = Cpu::new();
    // CCR と OMR（STR＝1）を書いて、コマンドを実行させる（acrtc_port.rs の Rig と同じ）
    c.acrtc(0x02, 0x2A00);
    c.acrtc(0x04, 0xC000);
    c.ww(0x20_0000, 0);
    assert_eq!(c.wr(0x20_0002, Size::Byte, 0x08), BERR);
    c.ww(0x20_0002, 0x0123);
    c.idle(200);
    assert_eq!(c.sys.ports.acrtc.acrtc.param(8), 0x0123);
    // バイトの読出しは選ばれず、ACRTC に届かない
    assert_eq!(c.rd(0x20_0003, Size::Byte), BERR);
    assert_eq!(c.sys.log.bus_errors, 2);
}

#[test]
fn the_display_shows_vram_through_the_palette() {
    let mut c = Cpu::new();
    // 語 0 の画素は LSB の側から 1、2、3、4（台帳 §4.5）
    c.sys.ports.acrtc.vram.0[0] = 0x4321;
    for (i, rgb) in [(0, 0x000), (1, 0xF00), (2, 0x0F0), (3, 0x00F), (4, 0xFFF)] {
        c.ww(0x27_0000 + 2 * i, rgb);
    }
    c.acrtc_case_b();
    c.idle(2 * frame_clocks());
    let v = &c.sys.ports.acrtc.video;
    assert!(v.frames >= 1);
    // 表示の始まり：HSW 13＋HDS 19＝32 メモリサイクル＝64 ドット、VSW 3＋VDS 40＝43 ライン（台帳 §3.4）
    let f = c.sys.ports.acrtc.acrtc.frame();
    assert_eq!((f.h_start, f.h_end, f.v_start, f.v_end), (64, 320, 43, 235));
    let row = 43 * RASTER_W;
    assert_eq!(v.frame[row + 63], 0, "表示の左はブランキング");
    assert_eq!(v.frame[row + 64..row + 68], [0xF00, 0x0F0, 0x00F, 0xFFF]);
    assert_eq!(v.frame[row + 68], 0x000);
    assert_eq!(v.frame[42 * RASTER_W + 64], 0, "表示の上はブランキング");
}

#[test]
fn vblank_raises_level_6_and_the_cpu_clears_it() {
    let mut c = Cpu::new();
    c.acrtc_case_b();
    c.ww(0x27_0022, VIRQ_VBL_EN);
    c.idle(frame_clocks());
    assert_eq!(c.sys.ipl(c.clock), 6);
    assert_ne!(c.rw(0x27_0022) & VIRQ_VBL, 0);
    c.ww(0x27_0022, VIRQ_VBL | VIRQ_VBL_EN);
    assert_eq!(c.sys.ipl(c.clock), 0);
    // 次の VBlank で、また立つ
    c.idle(frame_clocks());
    assert_eq!(c.sys.ipl(c.clock), 6);
    // LINE は今のラスタ
    let line = c.rw(0x27_0024);
    assert!(line < 262);
}

#[test]
fn line_reads_see_the_value_near_the_end_of_the_cycle() {
    // video.md §08（DR-260）：LINE は 74LS244 で素通しなので、68000 が S6 の終わり（S0＋437.5 ns）に取る値になる。
    // カウンタから CPU までの 83 ns を引いて、S0＋354 ns までに変わった値が見える。LINE はラスタの 2CLK 1（HSYNC の
    // 始まりの 1 つ後）で変わる。3 ラスタ（1 ラスタは約 508 クロック）の間、1 クロックずつずらして読む
    let mut c = Cpu::new();
    c.acrtc_case_b();
    c.idle(20_000);
    let (mut old_seen, mut new_seen) = (0, 0);
    for k in 0..1_600 {
        let mut s = c.sys.clone();
        let at = c.clock + k;
        let r = s.read(at, 0x27_0024, fc::SUPERVISOR_DATA, Size::Word);
        let BusReply::Ok { data, waits } = r else {
            panic!("{r:?}")
        };
        assert_eq!(waits, 0);
        // 読んだ後の基板は S4 まで進んでいる。その後の様子を、変わる 2CLK が必ず過ぎる所まで進めて見る
        let seen_until = at * PERIOD_8M + 5355;
        s.sync(at + 8);
        let v = &s.ports.acrtc.video;
        let changed = v.hsync_at + PERIOD_2CLK;
        let want = if changed > s.now() || changed <= seen_until {
            v.raster
        } else {
            v.raster - 1
        };
        assert_eq!(
            data,
            want,
            "S0 から {} 単位",
            changed as i64 - (at * PERIOD_8M) as i64
        );
        if changed > seen_until && changed <= s.now() {
            old_seen += 1;
        } else if changed > at * PERIOD_8M && changed <= seen_until {
            new_seen += 1;
        }
    }
    assert!(
        old_seen >= 3 && new_seen >= 3,
        "前 {old_seen}、後 {new_seen}"
    );
}

#[test]
fn palette_writes_wait_for_the_copy_in_hsync() {
    // video.md §08（DR-161、DR-162）：VPC は S4 の縁 g で受け、DTACK は g＋3 の縁（1 待ち）。HSYNC の写しの印
    // （縁 A）から写しの終わり（s＋64）までは受けず、s＋66 で受ける。続けて書くと、印の後の書込みは
    // (s＋66−S0)/2−1＝33〜35 待ち。DIRECT は表にも書くので DTACK が 4 縁遅い（3 待ち、35〜37 待ち）
    let mut c = Cpu::new();
    c.acrtc_case_b();
    c.idle(1000);
    for (direct, fast, slow) in [(0, 1, 33..=35), (1, 3, 35..=37)] {
        c.ww(0x27_0020, direct);
        let lines = c.sys.ports.acrtc.video.lines;
        let mut seen = std::collections::BTreeSet::new();
        for _ in 0..600 {
            if let BusReply::Ok { waits, .. } = c.wr(0x27_0002, Size::Word, 0x123) {
                seen.insert(waits);
            }
        }
        assert!(c.sys.ports.acrtc.video.lines - lines >= 3);
        assert_eq!(seen.first(), Some(&fast), "{seen:?}");
        assert!(seen.len() > 1, "{seen:?}");
        assert!(
            seen.iter().all(|&w| w == fast || slow.contains(&w)),
            "{seen:?}"
        );
    }
}

#[test]
fn palette_byte_writes_land_as_words_and_write_only_registers_do_not_answer_reads() {
    // video.md §08：VPC は DS を見ずに受けるので、バイトの書込みは両方のレーンの同じバイトが語として裏に入る。
    // VDC は DTACK を語のときだけ出すので、バスエラーで終わる。パレット、PAL_CTRL、LINE_CMP の読出しにも
    // DTACK を出さない。LINE への書込みは DTACK だけ。ほかの書込みは UDS・LDS を待つので 1 待ち、読出しは 0 待ち
    let mut c = Cpu::new();
    c.acrtc_case_b();
    c.idle(1000);
    assert_eq!(c.wr(0x27_0005, Size::Byte, 0x0A), BERR);
    c.idle(10);
    assert_eq!(c.sys.ports.acrtc.video.back[2], 0x0A0A);
    for a in [0x27_0004, 0x27_0020, 0x27_0026, 0x27_0028] {
        assert_eq!(c.rd(a, Size::Word), BERR, "{a:#x}");
    }
    assert_eq!(c.rd(0x27_0023, Size::Byte), BERR);
    for a in [0x27_0020, 0x27_0022, 0x27_0024, 0x27_0026] {
        assert!(
            matches!(c.wr(a, Size::Word, 0), BusReply::Ok { waits: 1, .. }),
            "{a:#x}"
        );
    }
    assert!(matches!(
        c.rd(0x27_0024, Size::Word),
        BusReply::Ok { waits: 0, .. }
    ));
    assert_eq!(c.sys.log.bus_errors, 6);
}

#[test]
fn main_ram_waits_for_the_refresh() {
    // DR-026、DR-152：HSYNC ごとの 5 行のリフレッシュの一続き。CPU が続けて読むと、要求はその次の CPU の
    // RAS より先になり、そのアクセスは 13 クロック待つ（hostbus.md §07）。待つのは 1 ラインに 1 回
    let mut c = Cpu::new();
    c.acrtc_case_b();
    c.idle(1000);
    let lines = c.sys.ports.acrtc.video.lines;
    let mut waits_seen = Vec::new();
    for _ in 0..2000 {
        if let BusReply::Ok { waits, .. } = c.rd(0x10_0000, Size::Word)
            && waits > 0
        {
            waits_seen.push(waits);
        }
    }
    let lines = c.sys.ports.acrtc.video.lines - lines;
    assert!(lines >= 10, "{lines}");
    assert!(waits_seen.iter().all(|&w| w == 13), "{waits_seen:?}");
    assert!(
        (lines - 1..=lines + 1).contains(&(waits_seen.len() as u64)),
        "{} {lines}",
        waits_seen.len()
    );
}

#[test]
fn the_acia_receives_midi_and_raises_level_5() {
    // DR-028：0x03（マスタリセット）、0x95（÷16、8N1、受信割込み）
    let mut c = Cpu::new();
    assert!(matches!(
        c.wr(0x26_0014, Size::Byte, 0x03),
        BusReply::Ok { .. }
    ));
    assert!(matches!(
        c.wr(0x26_0014, Size::Byte, 0x95),
        BusReply::Ok { .. }
    ));
    c.sys.acia.receive(0x90);
    // 1 byte は 320 µs＝2560 クロック
    c.idle(2500);
    assert_eq!(c.sys.ipl(c.clock), 0);
    c.idle(100);
    assert_eq!(c.sys.ipl(c.clock), 5);
    // INPUT_IRQ_STATUS の MIDI ビットは IRQ̄ の写し
    assert_eq!(c.rw(0x26_0018) & 4, 4);
    match c.rd(0x26_0014, Size::Byte) {
        BusReply::Ok { data, waits } => {
            assert_eq!(data & 0x81, 0x81);
            assert!((6..=15).contains(&waits));
        }
        r => panic!("{r:?}"),
    }
    assert_eq!(c.rd(0x26_0016, Size::Byte).data(), Some(0x90));
    assert_eq!(c.sys.ipl(c.clock), 0);
    // 送信
    assert!(matches!(
        c.wr(0x26_0016, Size::Byte, 0xF8),
        BusReply::Ok { .. }
    ));
    c.idle(2600);
    assert_eq!(c.sys.midi_out.pop_front().map(|(_, b)| b), Some(0xF8));
    // 下位レーンの ACIA はない
    assert_eq!(c.rd(0x26_0015, Size::Byte), BERR);
}

#[test]
fn input_window_follows_the_circuit() {
    // input.md §04・§05（DR-164）：語の読出しは 0 待ち、語の書込みは WQ の DTACK で 1 待ち。バイトはバスエラー
    let mut c = Cpu::new();
    for a in [0x26_0000, 0x26_0004, 0x26_0018, 0x26_001A] {
        assert!(
            matches!(c.rd(a, Size::Word), BusReply::Ok { waits: 0, .. }),
            "{a:#x}"
        );
        assert!(
            matches!(c.wr(a, Size::Word, 0), BusReply::Ok { waits: 1, .. }),
            "{a:#x}"
        );
        assert_eq!(c.wr(a, Size::Byte, 0), BERR, "{a:#x}");
        assert_eq!(c.rd(a + 1, Size::Byte), BERR, "{a:#x}");
    }
    for a in [0x26_001C, 0x26_001E, 0x26_0020] {
        assert_eq!(c.rd(a, Size::Word), BERR, "{a:#x}");
        assert_eq!(c.wr(a, Size::Word, 0), BERR, "{a:#x}");
    }
    // 映像の窓の書込みも同じ WQ で 1 待ち
    for a in [0x27_0020, 0x27_0022, 0x27_0024, 0x27_0026] {
        assert!(
            matches!(c.wr(a, Size::Word, 0), BusReply::Ok { waits: 1, .. }),
            "{a:#x}"
        );
    }
    // ACIA：DEC は書込みに幅を見ずに VPA を返し、68000 は奇数番地のバイトも D15–D8 に出す。読出しは UDS だけ
    assert!(matches!(
        c.wr(0x26_0015, Size::Byte, 0x03),
        BusReply::Ok { .. }
    ));
    assert!(matches!(
        c.wr(0x26_0015, Size::Byte, 0x15),
        BusReply::Ok { .. }
    ));
    assert!(matches!(
        c.wr(0x26_0017, Size::Byte, 0xF8),
        BusReply::Ok { .. }
    ));
    c.idle(2600);
    assert_eq!(c.sys.midi_out.pop_front().map(|(_, b)| b), Some(0xF8));
    assert_eq!(c.rd(0x26_0017, Size::Byte), BERR);
    // RESET（RSTN）は IRQ の PAL の保留も許可も 0 にする
    c.ww(0x26_001A, 0x000B);
    c.sys.set_ports(0x1234, 0x5678);
    assert_eq!(c.rw(0x26_0018) & 0x0B, 0x03);
    c.sys.peripheral_reset();
    assert_eq!(c.rw(0x26_0018) & 0x0B, 0);
    assert_eq!(c.rw(0x26_001A), 0);
}

#[test]
fn host_midi_arrives_at_its_time_and_sent_bytes_carry_theirs() {
    // DR-126：ホストの MIDI IN は時刻を付けて線に置き、ACIA は 1 byte ずつ 320 µs（2560 クロック）で受ける。
    // 送り終えた byte には時刻が付く
    let mut c = Cpu::new();
    c.wr(0x26_0014, Size::Byte, 0x03);
    c.wr(0x26_0014, Size::Byte, 0x95);
    let t0 = c.clock;
    c.sys.midi_receive(t0 + 8000, &[0x90, 60]);
    // 前より早い時刻は前の byte の時刻にそろえる（線の順は変えない）
    c.sys.midi_receive(t0, &[100]);
    // ACIA は 500 kHz（CPU の 16 クロック）の刻みで進むので、線に来るのは刻みにそろえて最大 15 クロック遅い
    c.idle(8000 + 2560 - 40);
    assert_eq!(c.sys.ipl(c.clock), 0);
    c.idle(40 + 16);
    assert_eq!(c.sys.ipl(c.clock), 5);
    assert_eq!(c.rd(0x26_0016, Size::Byte).data(), Some(0x90));
    // 続く byte は間をあけずに線に来ている
    let t1 = c.clock;
    while c.sys.ipl(c.clock) != 5 {
        c.idle(16);
    }
    assert!(c.clock - t0 <= 8000 + 2 * 2560 + 16, "{}", c.clock - t0);
    assert!(c.clock > t1);
    assert_eq!(c.rd(0x26_0016, Size::Byte).data(), Some(60));
    while c.sys.ipl(c.clock) != 5 {
        c.idle(16);
    }
    assert_eq!(c.rd(0x26_0016, Size::Byte).data(), Some(100));
    assert_eq!(c.sys.midi_line_pending(), 0);
    // 送信：書いてから 2560 クロックで送り終え、その時刻が付く
    c.wr(0x26_0016, Size::Byte, 0xF8);
    let ts = c.clock;
    c.wr(0x26_0016, Size::Byte, 0xFA);
    c.idle(3 * 2560);
    let out: Vec<_> = c.sys.midi_out.drain(..).collect();
    assert_eq!(
        out.iter().map(|&(_, b)| b).collect::<Vec<_>>(),
        [0xF8, 0xFA]
    );
    let d0 = out[0].0 - ts;
    assert!((2560 - 16..=2560 + 16).contains(&d0), "{d0}");
    assert_eq!(out[1].0 - out[0].0, 2560);
}

#[test]
fn unread_midi_out_is_capped() {
    // 取り出されない MIDI OUT は MIDI_OUT_KEEP までで、古いものを捨てて数える（DR-126）
    let mut c = Cpu::new();
    c.wr(0x26_0014, Size::Byte, 0x03);
    c.wr(0x26_0014, Size::Byte, 0x95);
    for i in 0..MIDI_OUT_KEEP + 3 {
        c.wr(0x26_0016, Size::Byte, (i & 0x7F) as u16);
        c.idle(2560);
    }
    c.idle(2560);
    assert_eq!(c.sys.midi_out.len(), MIDI_OUT_KEEP);
    assert_eq!(c.sys.midi_out_dropped, 3);
    assert_eq!(c.sys.midi_out.front().map(|&(_, b)| b), Some(3));
}

trait Data {
    fn data(&self) -> Option<u16>;
}

impl Data for BusReply {
    fn data(&self) -> Option<u16> {
        match self {
            BusReply::Ok { data, .. } => Some(*data),
            _ => None,
        }
    }
}

#[test]
fn input_changes_raise_level_1() {
    let mut c = Cpu::new();
    c.ww(0x26_001A, 1);
    c.sys.set_ports(0x0010, 0);
    assert_eq!(c.rw(0x26_0000), 0x0010);
    assert_eq!(c.sys.ipl(c.clock), 1);
    c.ww(0x26_0018, 1);
    assert_eq!(c.sys.ipl(c.clock), 0);
    // PORT_B は許可していない
    c.sys.set_ports(0x0010, 1);
    assert_eq!(c.sys.ipl(c.clock), 0);
    assert_eq!(c.rw(0x26_0018), 2);
}

/// 映像の割込みは、S0 の 2 クロック前より前に立ったものだけが見える（DR-235）。68000 がほかの窓に触れて、基板が
/// その先まで進んでいても同じ（DR-275）。
#[test]
fn a_video_interrupt_is_not_seen_before_it_rises() {
    let mut c = Cpu::new();
    c.acrtc_case_b();
    c.ww(0x27_0022, VIRQ_VBL_EN);
    let s = c.sys;
    let mut probe = s.clone();
    let mut at = c.clock;
    while !probe.ports.acrtc.video.irq() {
        at += 2;
        assert!(at < c.clock + frame_clocks(), "割込みが来ない");
        probe.sync(at);
    }
    let rise = probe.ports.acrtc.irq_rise_at();
    // 取り込む時刻（S0 の 2 クロック前）が rise より後になる最初の S0
    let first = rise / PERIOD_8M + 3;
    for ahead in [first - 8, first, first + 6] {
        for (s0, level) in [(first - 2, 0), (first - 1, 0), (first, 6), (first + 1, 6)] {
            let mut c = s.clone();
            c.sync(ahead);
            assert_eq!(c.ipl(s0), level, "基板 {ahead}、S0 {s0}（最初は {first}）");
        }
    }
}

/// ACIA の割込みも、取り込む時刻より後の周期で立ったものは見えない（DR-275）。
#[test]
fn a_midi_interrupt_is_not_seen_before_it_rises() {
    let mut c = Cpu::new();
    for v in [0x03, 0x95] {
        assert!(matches!(
            c.wr(0x26_0014, Size::Byte, v),
            BusReply::Ok { .. }
        ));
    }
    c.sys.acia.receive(0x90);
    let s = c.sys;
    let mut probe = s.clone();
    let mut rise = c.clock;
    while !probe.acia.irq() {
        rise += 2;
        assert!(rise < c.clock + 3000, "割込みが来ない");
        probe.sync(rise);
    }
    assert_eq!(rise % 16, 0, "ACIA の周期の終わり");
    for ahead in [rise - 2, rise, rise + 2] {
        for (s0, level) in [(rise, 0), (rise + 1, 0), (rise + 2, 5), (rise + 3, 5)] {
            let mut c = s.clone();
            c.sync(s0 - 4);
            c.sync(ahead);
            assert_eq!(c.ipl(s0), level, "基板 {ahead}、S0 {s0}（割込みは {rise}）");
        }
    }
}

#[test]
fn levels_are_prioritized_by_the_74ls148() {
    let mut c = Cpu::new();
    c.ww(0x26_001A, 1);
    c.sys.set_ports(1, 0);
    c.acrtc_case_b();
    c.ww(0x27_0022, VIRQ_VBL_EN);
    c.idle(frame_clocks());
    assert_eq!(c.sys.irq_levels(), (1 << 6) | (1 << 1));
    assert_eq!(c.sys.ipl(c.clock), 6);
}

#[test]
fn dsp_bridge_registers() {
    // DR-053：CTRL（RESET、BIOSEL、IRQ_EN）、STATUS、MAILBOX、RESPONSE。PRGBUS の間だけプログラム窓
    let mut c = Cpu::new();
    assert_eq!(c.rw(0x22_0000), 1);
    c.idle(100);
    assert_eq!(c.rw(0x22_0002) & 1, 1, "RESET の 8 周期後に PRGBUS");
    c.ww(0x28_0010, 0x7F00);
    assert_eq!(c.rw(0x28_0010), 0x7F00);
    c.ww(0x22_0000, 0x0008 | (2 << 1));
    c.idle(100);
    assert_eq!(c.rd(0x28_0010, Size::Word), BERR);
    assert_eq!(c.rw(0x22_0000), 0x000C);
    c.ww(0x22_0004, 0x1234);
    assert_eq!(c.rw(0x22_0002) & 0x08, 0x08, "COMMAND");
    assert_eq!(c.rd(0x22_0008, Size::Word), BERR);
}

#[test]
fn adpcm_and_dac_registers() {
    let mut c = Cpu::new();
    // 電源投入時の CTRL は RESET＝1、S1＝1（8 kHz）
    assert_eq!(c.rw(0x23_0000), 0x0003);
    c.ww(0x23_0000, 0x0022);
    assert_eq!(c.rw(0x23_0000), 0x0022);
    // FIFO が空なので、半分空きの割込み（レベル 3）
    assert_eq!(c.sys.ipl(c.clock), 3);
    assert_eq!(c.rw(0x23_0002) & 0x200, 0x200);
    // 本体 DAC の DIRECT
    c.ww(0x23_0010, 1);
    c.ww(0x23_0014, 0x80FF);
    assert_eq!(c.sys.ports.main_dac.latch, 0x80FF);
    // DOC の子基板があると本体 DAC の窓はない
    c.sys.ports.doc = true;
    let now = c.sys.now();
    c.sys.ports.doc_board.set_phase(now, 0);
    assert_eq!(c.rd(0x23_0010, Size::Word), BERR);
}

/// ADPCM の STATUS の bit 10 は V̄C̄K̄ のピンのレベル（DR-096、OI-064）。V̄C̄K̄ の立下りを見てから 16 µs
/// （取込みは立下りの 6/384 kHz＝15.6 µs 後。台帳 MSM5205.md §3.2）より後、立上りの前に RESET を外すと、
/// 最初の取込みは FIFO の最初のニブルになる。立上りの直後に外すと、RESET の間に置かれなかった D3〜D0 の
/// 古いニブルが先に 1 つ復号される（OI-064 の不具合）。
#[test]
fn adpcm_status_shows_vck_so_software_can_release_reset_after_the_capture() {
    fn first_captures(after_fall: bool) -> (Vec<u8>, Vec<u64>) {
        let mut c = Cpu::new();
        for b in [0x53u16, 0x9A] {
            c.sys.ports.adpcm.shift_in(b);
        }
        let vck = |c: &mut Cpu| c.rw(0x23_0002) & 0x400 != 0;
        // after_fall なら H → L（立下り）、でなければ L → H（立上り）を待つ
        let (mut prev, mut edges) = (vck(&mut c), Vec::new());
        loop {
            let now = vck(&mut c);
            if now != prev {
                edges.push(c.clock);
                if now != after_fall && edges.len() >= 3 {
                    break;
                }
            }
            prev = now;
        }
        if after_fall {
            c.idle(160); // 20 µs
        }
        c.ww(0x23_0000, 0x0002); // RESET＝0、S1＝1（8 kHz）
        let n0 = c.sys.ports.adpcm_port.captures;
        let mut got = Vec::new();
        while got.len() < 3 {
            c.idle(40);
            let p = &c.sys.ports.adpcm_port;
            if p.captures > n0 + got.len() as u64 {
                got.push(p.last_nibble);
            }
        }
        (got, edges)
    }
    let (good, edges) = first_captures(true);
    assert_eq!(good, vec![5, 3, 9]);
    // V̄C̄K̄ は 8 kHz（68000 の 1,000 クロック）で、半周期ごとに反転する（デューティ 50%。台帳 §5 [V]）
    for w in edges.windows(2) {
        assert!((480..=520).contains(&(w[1] - w[0])), "{edges:?}");
    }
    let (bad, _) = first_captures(false);
    assert_ne!(bad[0], 5);
    assert_eq!(bad[1..], [5, 3]);
}

#[test]
fn temporal_pointers() {
    let mut c = Cpu::new();
    c.ww(0x24_0000, 0x0100);
    c.ww(0x24_0002, 0x0040);
    assert_eq!(c.rw(0x24_0006), 0x00C0);
    c.ww(0x24_0004, 1);
    assert_eq!((c.rw(0x24_0000), c.rw(0x24_0002)), (0, 0));
    assert_eq!(c.rd(0x24_0020, Size::Word), BERR, "映像入力基板がない");
    c.sys.ports.modules |= 1 << 8;
    assert_eq!(c.rw(0x24_0024), 32, "HPOS の電源投入の値（DR-209）");
    assert_eq!(c.rd(0x24_002A, Size::Word), BERR, "表にない番地");
}

#[test]
fn temporal_ring_flags_hold_and_repeat() {
    // 仕様書 §07「未書込読出し、同番地競合、オーバーラン…フィールド保持、繰返し」（DR-067）
    let mut c = Cpu::new();
    let fresh = c.sys.ports.temporal.mem.clone();
    assert!(
        fresh.iter().any(|&b| b != 0),
        "電源投入時の中身は 0 ではない [P]"
    );
    // 書いていない番地を読むと、電源投入時の中身
    c.ww(0x24_0002, 0x1234);
    assert_eq!(c.sys.ports.temporal.read(), fresh[0x1234]);

    // 3 byte 書いて 3 byte 読む。読む側が追いつくと UNDERRUN（bit 9）、ポインタが等しい間は bit 4
    c.ww(0x24_0004, 1);
    assert_eq!(c.rw(0x24_0004), 0x0010);
    for v in [1, 2, 3] {
        c.sys.ports.temporal.write(v);
    }
    assert_eq!(c.rw(0x24_0004), 0x0000);
    let got: Vec<u8> = (0..3).map(|_| c.sys.ports.temporal.read()).collect();
    assert_eq!(got, [1, 2, 3]);
    assert_eq!(c.rw(0x24_0004), 0x0210);
    // 読み続けると前の周の値（ここでは電源投入時の中身）
    assert_eq!(c.sys.ports.temporal.read(), fresh[3]);
    c.ww(0x24_0004, 0x0200);
    assert_eq!(c.rw(0x24_0004), 0x0000, "W1C");

    // HOLD（bit 3）：/WE を止めてもポインタは進む
    c.ww(0x24_0004, 8);
    c.sys.ports.temporal.write(0x55);
    assert_eq!(c.sys.ports.temporal.mem[3], fresh[3]);
    // 読み過ぎて 4 番地にある RPTR に追いつくので、OVERRUN も立つ
    assert_eq!((c.rw(0x24_0000), c.rw(0x24_0004)), (4, 0x0118));

    // 書く側が読む側に追いつくと OVERRUN（bit 8）。64 KiB で回る
    c.ww(0x24_0004, 0x0100);
    c.ww(0x24_0000, 0xFFFF);
    c.ww(0x24_0002, 0);
    assert_eq!(c.rw(0x24_0004), 0x0000);
    c.sys.ports.temporal.write(0xAA);
    assert_eq!(c.rw(0x24_0004), 0x0110);
    assert_eq!(c.sys.ports.temporal.mem[0xFFFF], 0xAA);

    // 繰返し（bit 2）：VBlank の始まりで読出しのポインタだけを 0 に。bit 1 は両方
    c.acrtc_case_b();
    c.ww(0x24_0004, 4 | 0x100);
    c.ww(0x24_0000, 0x0100);
    c.ww(0x24_0002, 0x0080);
    c.idle(frame_clocks());
    assert_eq!((c.rw(0x24_0000), c.rw(0x24_0002)), (0x0100, 0));
    c.ww(0x24_0004, 2);
    c.ww(0x24_0002, 0x0080);
    c.idle(frame_clocks());
    assert_eq!((c.rw(0x24_0000), c.rw(0x24_0002)), (0, 0));
}

#[test]
fn bports_windows_wait_by_the_phase_of_s0() {
    // DR-169：ADPCM と Temporal の窓の DTACK（BWQ。bports.md §03）は、窓の正しい語のアクセスを q0 の縁で認めて
    // 出す。S0 が q2（奇数のクロック）なら 1 ウェイト、q0（偶数）なら 2
    let mut c = Cpu::new();
    for (addr, write) in [
        (0x24_0000, false),
        (0x24_0006, true),
        (0x23_0002, false),
        (0x23_0000, true),
    ] {
        for odd in [false, true] {
            if (c.clock % 2 == 1) != odd {
                c.idle(1);
            }
            let r = if write {
                c.wr(addr, Size::Word, 0)
            } else {
                c.rd(addr, Size::Word)
            };
            let want = if odd { 1 } else { 2 };
            assert!(
                matches!(r, BusReply::Ok { waits, .. } if waits == want),
                "{addr:#x} 奇数 {odd}：{r:?}"
            );
        }
    }
    // バイトと外れた番地は DTACK を返さない（時間切れでバスエラー）
    assert_eq!(c.rd(0x24_0000, Size::Byte), BERR);
    assert_eq!(c.rd(0x24_0008, Size::Word), BERR);
    assert_eq!(c.wr(0x23_0004, Size::Word, 0), BERR);
}

#[test]
fn temporal_read_right_after_port_reset_sees_the_clear() {
    // DR-169：PORT_RESET の書込みの次のバスサイクルで W を読むと、もう 0（回路では PRST が q1(K+1) までに W を
    // 消し、q0(K+2) の SCLK で 74LS374 が取る。エミュレータは K+1 の頭で効く PORT_RESET を先に見る）
    for odd in [false, true] {
        let mut c = Cpu::new();
        c.ww(0x24_0000, 0x0123);
        c.ww(0x24_0002, 0x0045);
        if (c.clock % 2 == 1) != odd {
            c.idle(1);
        }
        c.ww(0x25_0100, 1 << 6);
        assert_eq!(c.rw(0x24_0000), 0, "奇数 {odd}");
        assert_eq!(c.rw(0x24_0002), 0x0045);
    }
}

#[test]
fn doc_bus_timeout_counts_from_as() {
    // DR-052：DOC の CLK を 1 MHz に下げると、ブリッジは S0 から 65.5 クロックまでに DTACK を返せない。
    // この窓の時間切れはバスエラーではなく DTACK で終わり、読出しは $FFFF（DR-079）
    let mut c = Cpu::new();
    c.sys.ports.doc = true;
    let now = c.sys.now();
    c.sys.ports.doc_board.set_phase(now, 0);
    assert!(matches!(c.rd(0x21_00E0, Size::Byte), BusReply::Ok { .. }));
    c.sys.ports.doc_board.set_clock_period(8 * PERIOD_8M);
    c.idle(200);
    let bus_errors = c.sys.log.bus_errors;
    let mut timeouts = 0;
    for _ in 0..8 {
        let timeout = BusReply::Ok {
            data: BRIDGE_TIMEOUT_DATA,
            waits: BRIDGE_TIMEOUT_WAITS,
        };
        if c.rd(0x21_00E0, Size::Byte) == timeout {
            timeouts += 1;
        }
        c.idle(150);
    }
    assert_eq!(timeouts, 8);
    assert_eq!(c.sys.log.bridge_timeouts, 8);
    assert_eq!(c.sys.log.bus_errors, bus_errors);
}

#[test]
fn audio_in_reaches_the_mixer_and_the_doc_ad() {
    // DOC のレジスタ n は 0x210000＋2n（上位のレーン）。0xE2 が A/D
    const DOC_ADC: u32 = 0x21_0000 + 2 * 0xE2;
    // DR-129：Audio IN の ±32768 が RCA の ±1 V。ミキサには利得 1（反転）で入り、DOC の A/D には (L＋R)/2 を
    // 1.25 V の中央に寄せて入る（0〜2.5 V を 256 に分ける）。0xE2 は前の変換の結果を返して次を始める
    let mut c = Cpu::new();
    c.sys.ports.doc = true;
    let now = c.sys.now();
    c.sys.ports.doc_board.set_phase(now, 0);
    // 何もつないでいなければ、A/D の入力は中央（128）
    c.rd(DOC_ADC, Size::Byte);
    c.idle(400);
    assert_eq!(c.rd(DOC_ADC, Size::Byte).data(), Some(128));
    // 1 kHz、±0.5 V を L だけに。A/D には ±0.25 V（1.0〜1.5 V で 102〜153）
    let tone: Vec<(i16, i16)> = fc85_board::wav::tone(1000.0, 0.5, 200)
        .into_iter()
        .map(|(l, _)| (l, 0))
        .collect();
    c.sys.audio_in(&tone);
    assert_eq!(c.sys.audio_in_pending(), 9600);
    let (mut lo, mut hi) = (255, 0);
    for _ in 0..2000 {
        c.idle(400);
        let v = c.rd(DOC_ADC, Size::Byte).data().unwrap();
        lo = lo.min(v);
        hi = hi.max(v);
    }
    assert!((101..=104).contains(&lo), "{lo}");
    assert!((151..=154).contains(&hi), "{hi}");
    // LINE OUT：L は ±0.5 V の反転（出力の分圧で 0.99 倍。±8111）、R は 0
    let out = &c.sys.line_out[c.sys.line_out.len() - 2400..];
    let peak = |ch: usize| {
        out.iter()
            .map(|s| i32::from(if ch == 0 { s.0 } else { s.1 }).abs())
            .max()
            .unwrap()
    };
    assert!((7900..=8300).contains(&peak(0)), "{}", peak(0));
    assert!(peak(1) < 50, "{}", peak(1));
    // 入力を捨てると無音に戻り、A/D は中央に寄る
    c.sys.audio_in_clear();
    c.idle(80_000);
    c.rd(DOC_ADC, Size::Byte);
    c.idle(400);
    let v = c.rd(DOC_ADC, Size::Byte).data().unwrap();
    assert!((127..=128).contains(&v), "{v}");
}

#[test]
fn audio_in_keeps_at_most_one_second() {
    let mut s = System::new();
    s.audio_in(&vec![(1, 1); 30_000]);
    s.audio_in(&vec![(2, 2); 30_000]);
    assert_eq!(s.audio_in_pending(), fc85_board::console::LINE_IN_KEEP);
    assert_eq!(s.line_in_dropped, 12_000);
}

#[test]
fn snapshot_round_trip() {
    let mut c = Cpu::new();
    c.acrtc_case_b();
    c.ww(0x27_0022, VIRQ_VBL_EN);
    c.idle(5000);
    let json = serde_json::to_string(&c.sys).unwrap();
    let mut back: System = serde_json::from_str(&json).unwrap();
    let a = c.clock + 20_000;
    c.sys.sync(a);
    back.sync(a);
    assert_eq!(c.sys.ipl_level(), back.ipl_level());
    assert_eq!(
        c.sys.ports.acrtc.video.raster,
        back.ports.acrtc.video.raster
    );
    assert_eq!(c.sys.fabric, back.fabric);
}

#[test]
fn bent_char_rom_lines_are_seen_from_the_cpu_and_port_9_alike() {
    // 仕様書 §11 のベンド点「文字ROMの線」（DR-063）：ROM の A0 は 68000 の A1
    let mut c = Cpu::new();
    c.sys.ports.char_rom[0] = 0x81;
    c.sys.ports.char_rom[1] = 0x42;
    c.sys.ports.char_lines.parse("A0=0, D7=1").unwrap();
    // 0x010002 は ROM の 1 番地だが、A0 を GND に固定したので 0 番地を読む。D7 は +5 V
    assert_eq!(
        c.rd(0x01_0002, Size::Byte),
        BusReply::Ok {
            data: 0x81,
            waits: 1
        }
    );
    c.sys.ports.char_lines.parse("normal, D0=D1").unwrap();
    assert_eq!(
        c.rd(0x01_0002, Size::Byte),
        BusReply::Ok {
            data: 0x43,
            waits: 1
        }
    );
}

#[test]
fn bend_points_are_wired_in_only_in_bend_mode() {
    // DR-065：設定は通常モードでも残すが、回路に入れるのは Bend モードのときだけ
    let mut c = Cpu::new();
    c.sys.ports.char_rom[0] = 0x81;
    c.sys.ports.char_rom[1] = 0x42;
    c.sys.ports.dsp_in.shift_in(0x1234);
    c.sys.bend("char A0=0").unwrap();
    c.sys.bend("fifo dsp_in empty=1").unwrap();
    c.sys.bend("sig one").unwrap();
    // 通常モード：工場出荷のまま
    assert!(!c.sys.ports.dsp_in.is_empty());
    assert_eq!(c.sys.ports.doc_board.sig_wiring, SigWiring::Both);
    assert_eq!(
        c.rd(0x01_0002, Size::Byte),
        BusReply::Ok {
            data: 0x42,
            waits: 1
        }
    );
    // Bend モード：A0 を GND に固定して 0 番地を読み、EMPTY を +5 V にして空に見せる
    c.sys.bend("mode bend").unwrap();
    assert!(c.sys.ports.dsp_in.is_empty());
    assert_eq!(c.sys.ports.dsp_in.len(), 1);
    // DOC の SIG± は SIG+ だけの配線（DR-011）
    assert_eq!(c.sys.ports.doc_board.sig_wiring, SigWiring::One);
    assert_eq!(
        c.rd(0x01_0002, Size::Byte),
        BusReply::Ok {
            data: 0x81,
            waits: 1
        }
    );
    // 通常モードに戻すと外れ、設定は残る
    c.sys.bend("mode toggle").unwrap();
    assert!(!c.sys.ports.dsp_in.is_empty());
    assert_eq!(c.sys.ports.doc_board.sig_wiring, SigWiring::Both);
    assert!(!c.sys.bends.is_factory());
    c.sys.bend("factory").unwrap();
    assert!(c.sys.bends.is_factory());
}

#[test]
fn fifo_test_pins_change_only_the_lines_seen_outside() {
    // FULL を +5 V に固定すると IR が 0 に見え、Fabric は port 3 に書けずに待つ。中は空のまま
    let mut c = Cpu::new();
    c.sys.bend("fifo dsp_in full=1").unwrap();
    c.sys.bend("mode bend").unwrap();
    assert!(!c.sys.ports.dsp_in.ir());
    assert_eq!(c.sys.ports.dsp_in.len(), 0);
    // EMPTY を GND に固定すると、空でも OR が 1 に見え、読むと前の値が出る（67401、付録 A.1）
    c.sys.bend("fifo dsp_out empty=0").unwrap();
    assert!(c.sys.ports.dsp_out.or());
    assert_eq!(c.sys.ports.dsp_out.shift_out(), 0);
    assert_eq!(c.sys.ports.dsp_out.empty_reads, 1);
}
