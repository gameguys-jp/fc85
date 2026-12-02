//! A 基板の映像の部（VRAM の側、出力の段、映像の窓）の HDL の模型（tests/video_hdl）に渡す記録（DR-167）。
//!
//! 環境変数 FC85_VIDEO_TRACE にフォルダを与えると、筋書きごとに `<名前>.vid`・`<名前>.cpu`・`<名前>.vram0.hex`・
//! `<名前>.vram.hex` を書く（`py tests/video_hdl/run.py` が使う。FC85_VIDEO_QUICK を付けると短くする）。与えなければ、
//! 短く回して記録の作り方（メモリサイクルの組み方、描画のサイクルがあること）だけを確かめる。Boot ROM とサンプルの
//! ROM がなければ（firmware/boot/build、sdk/samples/game/build）、その筋書きを飛ばす。
//!
//! 出力段（`Video`）が 2CLK ごとに記録を取る（`Video::probe`。取る間は `run_plain` を使わない）。ACRTC のメモリ
//! サイクルは 2CLK の 2 つ（表示が動いていれば、偶数のドットが前半）。描画のサイクルは、エミュレータでは空いた
//! 2CLK が 2 つ続くところで行うので前半と後半がずれうるが、表示・リフレッシュ・属性のサイクルはどれも 2CLK の組
//! （偶数、奇数）を使うので、ずれたサイクルは、済んだ 2CLK を前半とする組（空いている）に置く。
//!
//! `<名前>.vid`（1 行に 1 つ、空白で区切る。数は 16 進、時刻だけ 10 進）：
//! - `V 1`：形式の版。`T <時刻>`：最初の行の頭の 2CLK の立上り（core の時刻。16 MHz の縁 n は n×945）。行ごとに、
//!   `M` は 2CLK を 2 つ、`S` は 1 つ進める（工場出荷の映像のクロック。2CLK は 2816）。
//! - `M <ピン> <種類> <番地> <データ> <色0> <色1> <状態0> <状態1>`：メモリサイクル。ピンは bit 0 HSYNC が Low、
//!   1 VSYNC が Low、2 DISP1、3 DISP2、4 CUD1、5 CUD2（前半と後半で同じ）、6 表示が動いている（どちらかで）。
//!   表示が止まっている間（STR＝0）は、HSYNC と VSYNC を Low とし [P]、メモリサイクルの位相を動き始めに
//!   合わせる（実の ACRTC は MCYC を止めない）。種類は 0 何も
//!   しない（AS なし）、1 表示の読出し、2 横のズームの繰り返し（AS なし）、3 表示の穴（AS なし）、4 リフレッシュ
//!   （番地は行）、5 属性（番地は 20 bit）、6 描画の読出し、7 描画の書込み（データは書く値）。番地は語番地（20 bit）。
//!   色は 2CLK ごとに画面に書いた色（$0RGB。表示が止まっていれば 0）。状態は 2CLK の後の LINE（bit 8–0）、
//!   VBlank（9）、HBlank（10）、VBL の保留（11）、HBL の保留（12）。
//! - `N <数>`：前の `M` の行を数だけ繰り返す（種類が 0 か 3 の行だけ）。
//! - `S <ピン> <色> <状態>`：組にならない 2CLK（記録の初めの後半か、表示が止まったところでメモリサイクルの
//!   位相が替わった）。記録はメモリサイクルの切れ目で終える。
//!
//! `<名前>.cpu`：映像の窓（270000–27FFFF）の 68000 のバスサイクルと RESET 命令。
//! - `V 1`。`C <at> <番地> <DS> <RW> <種類> <n> <データ>`：hostbus_trace.rs の `C` の行から FC を除いたもの
//!   （S0 は縁 2at。種類 D は n ウェイトの DTACK、B はバスエラーで n はサイクルのクロック数）。`R <at>`：RESET 命令。
//!
//! `<名前>.vram0.hex`・`<名前>.vram.hex`：初めと終わりの VRAM（64K 語、1 行に 1 語。`$readmemh`）。
//!
//! ブリッジ（video.md §04。DR-168）の記録。ブリッジ（`AcrtcBridge::probe`。取る間は `quiet` の道を使わない）が
//! 出来事を取る。時刻はどれも core の時刻（10 進）、値は 16 進。
//! - `<名前>.acpu`：ACRTC の窓（200000–200FFF）の 68000 のバスサイクル。形は `.cpu` の `C` の行と同じ。
//! - `<名前>.brg`：`V 1` の後に、起きた順（`E` のほかは時刻の順）に
//!   - `Q <縁> <T1>`：ABR が CQ を立てた（T1 は ACRTC が CS を認識する 2CLK の立上り。2CLK が止まっていれば −1）。
//!   - `E <縁> <受けたか>`：CQ を戻す縁（AS の戻りを見る S0 の縁）と、ACRTC が T1 でアクセスを受けるか。
//!   - `K <立上り> <RS> <書込みか> <値>`：ACRTC が T1 でレジスタを読み書きした（値は書いた語か読んだ語）。
//!   - `D <縁> <出す>`：ABR の DACK（FO）が変わった。
//!   - `S <q0 の縁> <書込みか> <語>`：P1A が DACKN を出した（port 1 のアクセスの始まり。書込みは ACRTC へ）。
//!   - `Y <縁> <語> <DONE>`：P1A が同期化した DTACK を見て DACKN を戻した縁（d）と、取った語と DONE。
//!   - `X <q0 の縁>`：Fabric の打切りで P1A が DACKN を戻した。
//!   - `A <立上り> <DREQ> <DTACK> <DONE> <語>`：ACRTC の DMA のピンが変わった 2CLK の立上りと、その後の値（どれも
//!     1 が出ている）、DMA の読出しの語。
//!   - `R <q2 の縁> <RDY1>`：RDY1（中ほどで取る、同期化した DREQ）が変わった。
//!   - `Z <時刻>`：記録の終わり（基板を進めた時刻）。最後の行。

use fc85_board::acrtc::{BridgeEvent, BridgeProbe};
use fc85_board::console::{BOOT_ROM_BYTES, Console, System};
use fc85_board::video::ProbeRec;
use fc85_chips::hd68000::{Bus, BusReply, IackReply, RunState, Size};
use fc85_core::time::{PERIOD_2CLK, Time};
use std::fmt::Write as _;

fn rom(rel: &str) -> Option<Vec<u8>> {
    let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../..")
        .join(rel);
    std::fs::read(p).ok()
}

/// 1 フレームの CPU クロック（約）。
const FRAME: u64 = 133_600;

/// 記録を出力段から取り出す間隔（記録の数）。
const DRAIN: usize = 1 << 18;

/// 映像の窓（仕様書 §05。74LS138 の出力 7）。
fn video_window(addr: u32) -> bool {
    addr & 0xFF_0000 == 0x27_0000
}

/// ACRTC の窓（74LS138 の出力 0、A12＝0。hostbus.md §04）。
fn acrtc_window(addr: u32) -> bool {
    addr & 0xFF_F000 == 0x20_0000
}

fn lanes(addr: u32, size: Size) -> u8 {
    match size {
        Size::Word => 3,
        Size::Byte if addr & 1 == 0 => 2,
        Size::Byte => 1,
    }
}

/// 映像の窓と ACRTC の窓のバスサイクルの記録。
#[derive(Default)]
struct CpuLog {
    out: String,
    /// 数：パレットの語の書込み、バスエラー、読出し（DTACK）、レジスタの書込み（DTACK）、RESET 命令。
    counts: [u64; 5],
    /// ACRTC の窓（`.acpu`）。
    aout: String,
    /// 数：語の読出し、語の書込み、バイトの書込み（バスエラー）、ほかのバスエラー、5 ウェイト以上（DMA を待った）。
    acounts: [u64; 5],
}

impl CpuLog {
    fn cycle(&mut self, at: u64, addr: u32, size: Size, w: Option<u16>, r: BusReply) {
        let addr = addr & 0xFF_FFFF;
        let acrtc = acrtc_window(addr);
        if !video_window(addr) && !acrtc {
            return;
        }
        let ds = lanes(addr, size);
        // 書込みの D：68000 はバイトを両方のレーンに出す（バスエラーで終わるバイトのパレットの書込みも、VPC は
        // 語として受ける）
        let wbus = w.map(|v| {
            if size == Size::Byte {
                (v & 0xFF) * 0x101
            } else {
                v
            }
        });
        let (kind, n, data) = match r {
            BusReply::Ok { data, waits } => {
                let bus = match wbus {
                    Some(v) => v,
                    None if ds == 2 => (data & 0xFF) << 8,
                    None if ds == 1 => data & 0xFF,
                    None => data,
                };
                ('D', waits, bus)
            }
            BusReply::BusError { clocks } => ('B', clocks, wbus.unwrap_or(0)),
        };
        if acrtc {
            let k = match (kind, w.is_some(), size) {
                ('D', false, _) => 0,
                ('D', true, _) => 1,
                ('B', true, Size::Byte) => 2,
                _ => 3,
            };
            self.acounts[k] += 1;
            if kind == 'D' && n >= 5 {
                self.acounts[4] += 1;
            }
            writeln!(
                self.aout,
                "C {at} {addr:06X} {ds} {} {kind} {n} {data:04X}",
                u8::from(w.is_none())
            )
            .unwrap();
            return;
        }
        let k = match (kind, w.is_some(), addr & 0x3F < 0x20) {
            ('B', _, _) => 1,
            (_, false, _) => 2,
            (_, true, true) => 0,
            _ => 3,
        };
        self.counts[k] += 1;
        writeln!(
            self.out,
            "C {at} {addr:06X} {ds} {} {kind} {n} {data:04X}",
            u8::from(w.is_none())
        )
        .unwrap();
    }

    fn reset(&mut self, at: u64) {
        writeln!(self.out, "R {at}").unwrap();
        self.counts[4] += 1;
    }
}

/// 出力段の記録を `.vid` の行にする。
#[derive(Default)]
struct Vid {
    out: String,
    /// まだ組にしていない前半の 2CLK。
    front: Option<ProbeRec>,
    last_front: bool,
    /// 表示が止まっている間の 2CLK（動き始めたところで、前半と後半を決める）。
    stopped: Vec<ProbeRec>,
    next_t: Option<Time>,
    /// 繰り返せる前の `M` の行と、その繰り返しの数。
    prev: String,
    run: u64,
    /// 数：種類ごとのメモリサイクル、組にならない 2CLK、0 でない色の 2CLK、横のズームでずらした描画のサイクル。
    kinds: [u64; 8],
    singles: u64,
    lit: u64,
    shifted: u64,
    /// ピン（DISP2、CUD）が出たメモリサイクル。
    disp2: u64,
    cud: u64,
}

fn pins(r: &ProbeRec) -> u8 {
    u8::from(r.hsync)
        | u8::from(r.vsync) << 1
        | u8::from(r.out.disp1) << 2
        | u8::from(r.out.disp2) << 3
        | u8::from(r.out.cud1) << 4
        | u8::from(r.out.cud2) << 5
        | u8::from(r.running) << 6
}

fn state(r: &ProbeRec) -> u16 {
    (r.line & 0x1FF)
        | u16::from(r.vblank) << 9
        | u16::from(r.hblank) << 10
        | u16::from(r.pending & 0x100 != 0) << 11
        | u16::from(r.pending & 0x200 != 0) << 12
}

impl Vid {
    fn feed(&mut self, recs: Vec<ProbeRec>) {
        for r in recs {
            self.push(r);
        }
    }

    fn push(&mut self, r: ProbeRec) {
        match self.next_t {
            None => writeln!(self.out, "V 1\nT {}", r.t).unwrap(),
            Some(t) => assert_eq!(r.t, t, "2CLK が飛んだか、映像のクロックが替わった"),
        }
        self.next_t = Some(r.t + PERIOD_2CLK);
        if r.out.disp1 || r.out.disp2 {
            self.lit += u64::from(r.color != 0);
        }
        // 前半：表示が動いていれば偶数のドット
        if r.running {
            self.flush_stopped(Some(r.dot & 1 == 1));
            self.place(r, r.dot & 1 == 0);
        } else {
            self.stopped.push(r);
        }
    }

    /// 表示が止まっている間の 2CLK を組む。実の ACRTC はメモリサイクルを止めない（MCYC は 2CLK の 2 周期ごと）ので、
    /// 位相は動き始めの 2CLK に合わせる（`last_front`：最後の 2CLK を前半にするか。なければ前から交互）。エミュレータ
    /// が止まっている間に回すリフレッシュ（2CLK の 1 つおき）は、組の後半に来れば前半に移す（どの 2CLK に置くかは
    /// エミュレータの中の事情）。
    fn flush_stopped(&mut self, last_front: Option<bool>) {
        let recs = std::mem::take(&mut self.stopped);
        let n = recs.len();
        if n == 0 {
            return;
        }
        let first = match last_front {
            Some(lf) => lf == (n - 1).is_multiple_of(2),
            None => !self.last_front,
        };
        for (i, r) in recs.into_iter().enumerate() {
            self.place(r, first ^ (i % 2 == 1));
        }
    }

    fn place(&mut self, r: ProbeRec, front: bool) {
        self.last_front = front;
        if front {
            if let Some(f) = self.front.take() {
                self.single(&f);
            }
            self.front = Some(r);
        } else if let Some(f) = self.front.take() {
            self.pair(&f, &r);
        } else {
            self.single(&r);
        }
    }

    fn flush_run(&mut self) {
        if self.run > 0 {
            writeln!(self.out, "N {}", self.run).unwrap();
            self.run = 0;
        }
    }

    fn single(&mut self, r: &ProbeRec) {
        assert!(
            r.mem.is_none(),
            "組にならない 2CLK で描画のサイクルが済んだ：{r:?}"
        );
        self.flush_run();
        self.prev.clear();
        self.singles += 1;
        writeln!(
            self.out,
            "S {:02X} {:03X} {:04X}",
            pins(r),
            r.color,
            state(r)
        )
        .unwrap();
    }

    fn pair(&mut self, f: &ProbeRec, b: &ProbeRec) {
        // ピン（bit 6 の「動いている」はピンではないので、前半か後半のどちらかが動いていれば立てる）
        if (pins(f) ^ pins(b)) & 0x3F != 0 {
            // 表示の止まりだけ（動いている間のピンは偶数のドットでしか変わらない）
            assert!(
                !(f.running && b.running),
                "メモリサイクルの後半でピンが変わった：{f:?} {b:?}"
            );
            self.single(f);
            self.single(b);
            return;
        }
        // 止まっている間のリフレッシュが後半に来れば、前半に移す
        let moved;
        let (f, b) = if !f.running && f.out.refresh.is_none() && b.out.refresh.is_some() {
            let mut f2 = *f;
            let mut b2 = *b;
            f2.out.refresh = b2.out.refresh.take();
            moved = (f2, b2);
            (&moved.0, &moved.1)
        } else {
            (f, b)
        };
        assert!(
            b.out.fetch.is_none() && b.out.repeat.is_none() && b.out.refresh.is_none(),
            "後半で表示かリフレッシュのサイクルが始まった：{b:?}"
        );
        assert!(f.out.attr.is_none(), "属性が前半に出た：{f:?}");
        let mem = match (f.mem, b.mem) {
            (Some(_), Some(_)) => panic!("1 つの組で描画のサイクルが 2 つ済んだ：{f:?} {b:?}"),
            (m, None) | (None, m) => m,
        };
        if f.mem.is_some() {
            self.shifted += 1;
        }
        let (kind, addr, data) = if let Some((a, d, w)) = mem {
            assert!(
                f.out.fetch.is_none() && f.out.repeat.is_none() && f.out.refresh.is_none(),
                "描画のサイクルが表示かリフレッシュのサイクルと重なった：{f:?} {b:?}"
            );
            if w { (7, a, d) } else { (6, a, 0) }
        } else if let Some(a) = f.out.fetch {
            (1, a, 0)
        } else if let Some(a) = f.out.repeat {
            (2, a, 0)
        } else if f.out.hole {
            (3, 0, 0)
        } else if let Some(row) = f.out.refresh {
            (4, u32::from(row), 0)
        } else if let Some(a) = b.out.attr {
            (5, a, 0)
        } else {
            (0, 0, 0)
        };
        self.kinds[kind] += 1;
        let p = pins(f) | pins(b);
        self.disp2 += u64::from(p & 0x08 != 0);
        self.cud += u64::from(p & 0x30 != 0);
        let line = format!(
            "M {p:02X} {kind} {:05X} {data:04X} {:03X} {:03X} {:04X} {:04X}",
            addr & 0xF_FFFF,
            f.color,
            b.color,
            state(f),
            state(b)
        );
        if (kind == 0 || kind == 3) && line == self.prev {
            self.run += 1;
            return;
        }
        self.flush_run();
        writeln!(self.out, "{line}").unwrap();
        if kind == 0 || kind == 3 {
            self.prev = line;
        } else {
            self.prev.clear();
        }
    }

    /// 終わり：後半の来ない前半の 2CLK は書かない（記録がメモリサイクルの切れ目で終わるように）。
    fn finish(&mut self) {
        self.flush_stopped(None);
        self.front = None;
        self.flush_run();
    }
}

/// ブリッジの記録を `.brg` の行にする（DR-168）。
#[derive(Default)]
struct Brg {
    out: String,
    /// 数：CQ、T1 の読み書き、DMA の書込み、DMA の読出し、答え、打切り、RDY1 の変化、DONE の付いた答え。
    counts: [u64; 8],
}

impl Brg {
    fn feed(&mut self, events: Vec<BridgeEvent>) {
        let b = u8::from;
        for ev in events {
            match ev {
                BridgeEvent::Cq { t, t1 } => {
                    let t1 = t1.map_or(-1, |x| x as i64);
                    writeln!(self.out, "Q {t} {t1}").unwrap();
                    self.counts[0] += 1;
                }
                BridgeEvent::Release { end, take } => {
                    writeln!(self.out, "E {end} {}", b(take)).unwrap();
                }
                BridgeEvent::Take {
                    e,
                    rs,
                    write,
                    value,
                } => {
                    writeln!(self.out, "K {e} {} {} {value:04X}", b(rs), b(write)).unwrap();
                    self.counts[1] += 1;
                }
                BridgeEvent::Dack { t, on } => writeln!(self.out, "D {t} {}", b(on)).unwrap(),
                BridgeEvent::Start { t, write, data } => {
                    writeln!(self.out, "S {t} {} {data:04X}", b(write)).unwrap();
                    self.counts[if write { 2 } else { 3 }] += 1;
                }
                BridgeEvent::Reply { t, data, done } => {
                    writeln!(self.out, "Y {t} {data:04X} {}", b(done)).unwrap();
                    self.counts[4] += 1;
                    if done {
                        self.counts[7] += 1;
                    }
                }
                BridgeEvent::Abort { t } => {
                    writeln!(self.out, "X {t}").unwrap();
                    self.counts[5] += 1;
                }
                BridgeEvent::Pins {
                    e,
                    dreq,
                    dtack,
                    done,
                    data,
                } => writeln!(
                    self.out,
                    "A {e} {} {} {} {data:04X}",
                    b(dreq),
                    b(dtack),
                    b(done)
                )
                .unwrap(),
                BridgeEvent::Rdy { t, on } => {
                    writeln!(self.out, "R {t} {}", b(on)).unwrap();
                    self.counts[6] += 1;
                }
            }
        }
    }
}

fn probe_on(sys: &mut System) {
    sys.ports.acrtc.video.probe = Some(Box::default());
    sys.ports.acrtc.probe = Some(Box::<BridgeProbe>::default());
}

/// 出力段とブリッジの記録を取り出す（`all` でなければ、たまっていれば）。
fn drain(sys: &mut System, vid: &mut Vid, brg: &mut Brg, all: bool) {
    if let Some(p) = sys.ports.acrtc.video.probe.as_mut()
        && (all || p.recs.len() >= DRAIN)
    {
        let recs = std::mem::take(&mut p.recs);
        vid.feed(recs);
    }
    if let Some(p) = sys.ports.acrtc.probe.as_mut()
        && (all || p.events.len() >= DRAIN)
    {
        let events = std::mem::take(&mut p.events);
        brg.feed(events);
    }
}

/// 68000 と基板の間に入って、映像の窓のバスサイクルを記録する。
struct Rec<'a> {
    sys: &'a mut System,
    log: &'a mut CpuLog,
}

impl Bus for Rec<'_> {
    fn read(&mut self, at: u64, addr: u32, fc: u8, size: Size) -> BusReply {
        let r = self.sys.read(at, addr, fc, size);
        self.log.cycle(at, addr, size, None, r);
        r
    }

    fn write(&mut self, at: u64, addr: u32, fc: u8, size: Size, value: u16) -> BusReply {
        let r = self.sys.write(at, addr, fc, size, value);
        self.log.cycle(at, addr, size, Some(value), r);
        r
    }

    fn iack(&mut self, at: u64, level: u8) -> IackReply {
        self.sys.iack(at, level)
    }

    fn ipl(&mut self, at: u64) -> u8 {
        self.sys.ipl(at)
    }

    fn reset_out(&mut self, at: u64) {
        self.sys.reset_out(at);
        self.log.reset(at);
    }
}

fn boot(cart: Option<&str>) -> Option<Console> {
    let b = rom("firmware/boot/build/boot.bin")?;
    let mut c = Console::new();
    let n = b.len().min(BOOT_ROM_BYTES);
    c.sys.boot_rom[..n].copy_from_slice(&b[..n]);
    if let Some(ch) = rom("firmware/charrom/build/char.bin") {
        let n = ch.len().min(c.sys.ports.char_rom.len());
        c.sys.ports.char_rom[..n].copy_from_slice(&ch[..n]);
    }
    if let Some(p) = cart {
        c.sys.cart = Some(rom(p)?);
    }
    probe_on(&mut c.sys);
    Some(c)
}

/// 電源投入から CPU クロック `until` まで、68000 を動かす。
fn run_cpu(c: &mut Console, log: &mut CpuLog, vid: &mut Vid, brg: &mut Brg, until: u64) {
    if c.cpu.clock == 0 {
        let mut r = Rec {
            sys: &mut c.sys,
            log,
        };
        c.cpu.reset(&mut r);
    }
    while c.cpu.clock < until {
        let mut r = Rec {
            sys: &mut c.sys,
            log,
        };
        for _ in 0..256 {
            c.cpu.step(&mut r);
        }
        assert_ne!(c.cpu.state, RunState::Halted, "68000 が止まった");
        drain(&mut c.sys, vid, brg, false);
    }
    c.sys.sync(c.cpu.clock);
}

/// 決まった乱数（xorshift）。
struct Rng(u64);

impl Rng {
    fn next(&mut self, n: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % n
    }
}

/// CPU の代わりに、バスサイクルを直接出す。
struct Drv<'a> {
    sys: &'a mut System,
    log: &'a mut CpuLog,
    vid: &'a mut Vid,
    brg: &'a mut Brg,
    rng: Rng,
    at: u64,
}

impl Drv<'_> {
    fn cycle(&mut self, addr: u32, size: Size, w: Option<u16>) -> BusReply {
        let r = match w {
            Some(v) => self.sys.write(self.at, addr, 5, size, v),
            None => self.sys.read(self.at, addr, 5, size),
        };
        self.log.cycle(self.at, addr, size, w, r);
        let len = match r {
            BusReply::Ok { waits, .. } => 4 + waits,
            BusReply::BusError { clocks } => clocks,
        };
        self.at += u64::from(len) + self.rng.next(3);
        drain(self.sys, self.vid, self.brg, false);
        r
    }

    fn ww(&mut self, addr: u32, v: u16) {
        let r = self.cycle(addr, Size::Word, Some(v));
        assert!(matches!(r, BusReply::Ok { .. }), "{addr:#x}: {r:?}");
    }

    fn acrtc(&mut self, reg: u16, v: u16) {
        self.ww(0x20_0000, reg);
        self.ww(0x20_0002, v);
    }

    fn idle(&mut self, n: u64) {
        self.at += n;
        self.sys.sync(self.at);
        drain(self.sys, self.vid, self.brg, false);
    }

    /// SR（ACRTC の状態）を読む。
    fn sr(&mut self) -> u16 {
        match self.cycle(0x20_0000, Size::Word, None) {
            BusReply::Ok { data, .. } => data,
            r => panic!("SR: {r:?}"),
        }
    }

    /// ACRTC の書込み FIFO にコマンドとパラメータを書く（SR の WFR を見て待つ）。
    fn acrtc_fifo(&mut self, words: &[u16]) {
        self.ww(0x20_0000, 0);
        for &w in words {
            while self.sr() & 0x02 == 0 {}
            self.ww(0x20_0002, w);
        }
    }

    /// Fabric のチャネル 0 も ACRTC のコマンドも済んでいるか。
    fn dma_idle(&mut self) -> bool {
        self.sys.sync(self.at);
        self.sys.fabric.status(0) & 0x01 == 0 && self.sys.ports.acrtc.acrtc.idle()
    }

    /// 描画のコマンドを実行していないか。
    fn acrtc_idle(&mut self) -> bool {
        self.sys.sync(self.at);
        self.sys.ports.acrtc.acrtc.display_only()
    }

    /// VIDEO_IRQ・LINE_CMP の書込みを、HBlank か VBlank の立上り（DISP1 の終わりかラインの頭）から離す。
    /// エミュレータは書込みを S0 の時刻に効かせ、回路は S4 の後の縁で取るので、その間に立上りがあると保留が
    /// 違ってくる（DR-167）。
    fn away_from_blank_edges(&mut self) {
        for _ in 0..8 {
            self.sys.sync(self.at);
            match self.sys.ports.acrtc.acrtc.ticks_to_blank_edge() {
                Some(k) if k <= 8 => self.idle(16),
                _ => return,
            }
        }
    }
}

/// 案B（台帳 §3.4）の画面。tests/video.rs の `case_b` と同じ。
const CASE_B: [(u16, u16); 12] = [
    (0x82, 0xAA0D),
    (0x84, 0x127F),
    (0x86, 0x0106),
    (0x88, 0x2703),
    (0x8A, 0x00C0),
    (0xC2, 0x0040),
    (0xCA, 0x0040),
    (0xCC, 0x0000),
    (0xCE, 0x0000),
    (0x06, 0x4000),
    (0x02, 0x0200),
    (0x04, 0xC008),
];

/// OMR（r04）の組合せ：STR は立てたまま、アクセスの方式（単一・インタリーブ、単一の ACP）、DSK、CSK を選ぶ。
fn omr(rng: &mut Rng) -> u16 {
    let acm = [0x0008, 0x0000, 0x2000][rng.next(3) as usize];
    let dsk = (rng.next(4) as u16) << 8;
    let csk = (rng.next(4) as u16) << 10;
    0xC000 | acm | dsk | csk
}

/// 表示の設定を乱数で変える（横のズーム、HSD、カーソル、点滅、OMR、ウィンドウ）。
fn vary_display(d: &mut Drv) {
    match d.rng.next(7) {
        0 => {
            let hzf = d.rng.next(4) as u16;
            d.acrtc(0xEA, hzf << 12);
        }
        1 => {
            let sda = d.rng.next(4) as u16;
            d.acrtc(0xCC, sda << 8);
        }
        2 => {
            // カーソル：グラフィック（CM＝10）か十字（11。CUD2 は CSK が 0 でないとき）
            let cxs = 24 + d.rng.next(100) as u16;
            let cxe = cxs + d.rng.next(20) as u16;
            let cys = d.rng.next(190) as u16;
            let cye = cys + d.rng.next(30) as u16;
            let cm = [0x8800, 0xC800, 0x0000][d.rng.next(3) as usize];
            for (r, v) in [
                (0x98, (cxe << 8) | cxs),
                (0x9A, cys),
                (0x9C, cye),
                (0xE8, cm),
            ] {
                d.acrtc(r, v);
            }
        }
        3 => {
            let bcr = [0x1000, 0x0000, 0x2121][d.rng.next(3) as usize];
            d.acrtc(0x90, bcr);
        }
        4 | 5 => {
            let v = omr(&mut d.rng);
            d.acrtc(0x04, v);
        }
        _ => {
            let dcr = [0x4300, 0x4300, 0x4200, 0x4000][d.rng.next(4) as usize];
            window(d, dcr);
        }
    }
}

/// ウィンドウ（DCR が 0x4300 なら表示、0x4200 ならブランクの穴、0x4000 なら背景だけ）。
fn window(d: &mut Drv, dcr: u16) {
    let hws = 20 + d.rng.next(40) as u16;
    let hww = 4 + d.rng.next(40) as u16;
    let vws = 40 + d.rng.next(120) as u16;
    let vww = 10 + d.rng.next(60) as u16;
    let sar = 0x3000 + 0x10 * d.rng.next(64) as u16;
    for (r, v) in [
        (0x92, (hws << 8) | hww),
        (0x94, vws),
        (0x96, vww),
        (0xDA, 0x10),
        (0xDE, sar),
    ] {
        d.acrtc(r, v);
    }
    d.acrtc(0x06, dcr);
}

/// 描画のコマンド：CLR（書込みだけ）か SCLR（読んで論理演算して書く）を、RWP と大きさを乱数で選んで出す。
fn draw(d: &mut Drv) {
    let rwp = d.rng.next(0x3000) as u32;
    d.acrtc(0x00, 0x080C);
    d.ww(0x20_0002, ((rwp >> 12) & 0xFF) as u16);
    d.acrtc(0x00, 0x080D);
    d.ww(0x20_0002, ((rwp & 0xFFF) << 4) as u16);
    let cmd = if d.rng.next(2) == 0 {
        0x5800
    } else {
        0x5C00 | (1 + d.rng.next(3) as u16)
    };
    let w = d.rng.next(16) as i16;
    let h = d.rng.next(24) as i16;
    d.acrtc(0x00, cmd);
    let v = d.rng.next(0x1_0000) as u16;
    d.ww(0x20_0002, v);
    d.ww(0x20_0002, w as u16);
    d.ww(0x20_0002, (-h) as u16);
}

/// 映像の窓のアクセスを乱数で 1 つ出す。
fn window_access(d: &mut Drv) {
    let x = d.rng.next(100);
    let base = 0x27_0000;
    match x {
        0..=34 => {
            let n = d.rng.next(16) as u32;
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(base + 2 * n, Size::Word, Some(v));
        }
        35..=36 => {
            let a = base + d.rng.next(0x20) as u32;
            let v = d.rng.next(0x100) as u16;
            d.cycle(a, Size::Byte, Some(v));
        }
        37..=41 => {
            let v = u16::from(d.rng.next(3) == 0);
            d.cycle(base + 0x20, Size::Word, Some(v));
        }
        42..=51 => {
            d.away_from_blank_edges();
            let v = d.rng.next(8) as u16 | ((d.rng.next(4) as u16) << 8);
            d.cycle(base + 0x22, Size::Word, Some(v));
        }
        52..=55 => {
            d.away_from_blank_edges();
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(base + 0x26, Size::Word, Some(v));
        }
        56..=73 => {
            d.cycle(base + 0x22, Size::Word, None);
        }
        74..=85 => {
            d.cycle(base + 0x24, Size::Word, None);
        }
        86..=87 => {
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(base + 0x24, Size::Word, Some(v));
        }
        88..=93 => {
            // 書込み専用のレジスタとパレットの読出し、窓の外れた番地、バイトの読出し：バスエラー
            let off = [0x20, 0x26, 0x00, 0x1E, 0x28, 0x3E][d.rng.next(6) as usize];
            d.cycle(base + off, Size::Word, None);
        }
        94..=95 => {
            let off = 0x22 + 2 * d.rng.next(2) as u32 + d.rng.next(2) as u32;
            d.cycle(base + off, Size::Byte, None);
        }
        _ => {
            // 窓の中の高い番地（Z2 で外れる）
            let off = 0x80 << d.rng.next(5);
            d.cycle(base + off, Size::Word, Some(0));
        }
    }
}

/// ブリッジの筋書きで 68000 が書き換えてよい ACRTC のレジスタ（点滅とカーソル。DMA にも描画にも関わらない）。
const SAFE_REGS: [u16; 4] = [0x90, 0x98, 0x9A, 0x9C];

/// ACRTC の窓のアクセスを乱数で 1 つ出す（DR-168）。データの口は、AR を害のないレジスタにしてから使う。バイトの
/// 書込みは DMA の間には出さない（CQ が 67 クロック立ったままで、port 1 のアクセスが時間切れになる。video.md §04）。
fn acrtc_access(d: &mut Drv) {
    let base = 0x20_0000;
    let reg = SAFE_REGS[d.rng.next(4) as usize];
    let mut x = d.rng.next(100);
    if (70..80).contains(&x) && !d.dma_idle() {
        x = 0;
    }
    match x {
        0..=39 => {
            d.cycle(base, Size::Word, None);
        }
        40..=54 => {
            d.ww(base, reg);
            d.cycle(base + 2, Size::Word, None);
        }
        55..=69 => {
            d.ww(base, reg);
            let v = d.rng.next(0x1_0000) as u16;
            d.cycle(base + 2, Size::Word, Some(v));
        }
        70..=79 => {
            // バイトの書込み（同じバイトを並べた語が届き、バスエラー）：AR に、続けてデータに
            let lane = d.rng.next(2) as u32;
            d.cycle(base + lane, Size::Byte, Some(reg));
            let v = d.rng.next(0x100) as u16;
            let lane = d.rng.next(2) as u32;
            d.cycle(base + 2 + lane, Size::Byte, Some(v));
        }
        80..=87 => {
            // バイトの読出し：選ばれずバスエラー
            let off = d.rng.next(4) as u32;
            d.cycle(base + off, Size::Byte, None);
        }
        _ => {
            // 窓の中の外れた番地（Z1・Z2 で外れる）
            let off = 4 << d.rng.next(10);
            let w = (d.rng.next(2) == 0).then_some(0x1234);
            d.cycle(base + off, Size::Word, w);
        }
    }
}

/// Fabric のチャネル 0 を設定して始める（acrtc_port.rs の `channel_format` と同じ順）。
#[allow(clippy::too_many_arguments)]
fn channel(
    d: &mut Drv,
    src: u16,
    dst: u16,
    src_addr: u16,
    dst_addr: u16,
    count: u16,
    step: u16,
    format: u16,
) {
    let f = 0x25_0000;
    for (off, v) in [
        (0x00, src),
        (0x02, dst),
        (0x06, src_addr),
        (0x0A, dst_addr),
        (0x0C, count),
        (0x0E, step),
        (0x10, step),
        (0x12, format),
        (0x1A, 0),
        (0x1C, 1),
    ] {
        d.ww(f + off, v);
    }
}

/// port 1 の DMA を 1 つ始める（DR-168）：Temporal RAM（8 bit をゼロ拡張）か Staging RAM から DWT で VRAM へ、か、
/// DRD で VRAM から Staging RAM へ。語の数と RWP は乱数。
fn start_dma(d: &mut Drv) {
    let n = 1 + d.rng.next(48) as u16;
    let rwp = d.rng.next(0x3000) as u32;
    d.acrtc_fifo(&[
        0x080C,
        (rwp >> 12) as u16,
        0x080D,
        ((rwp & 0xFFF) << 4) as u16,
    ]);
    let addr = 2 * d.rng.next(0x700) as u16;
    match d.rng.next(3) {
        0 => {
            d.acrtc_fifo(&[0x2800, n - 1, 0]);
            channel(d, 7, 1, addr / 2, 0, n, 1, 2);
        }
        1 => {
            d.acrtc_fifo(&[0x2800, n - 1, 0]);
            channel(d, 0, 1, addr, 0, n, 2, 1);
        }
        _ => {
            d.acrtc_fifo(&[0x2400, n - 1, 0]);
            channel(d, 1, 0, 0, 0x1000 + addr, n, 2, 1);
        }
    }
}

/// ブリッジの筋書き（DR-168）：案B の画面を動かし、DMA を許して（CCR の DDM・DRC）、port 1 の DMA を続けながら、
/// 68000 が ACRTC の窓を乱数で叩く。
fn random_bridge(name: &'static str, seed: u64, len: u64) -> Scenario {
    let mut rng = Rng(seed);
    let mut sys = System::new();
    for w in sys.ports.acrtc.vram.0.iter_mut() {
        *w = rng.next(0x1_0000) as u16;
    }
    for b in sys.ports.temporal.mem.iter_mut() {
        *b = rng.next(0x100) as u8;
    }
    for b in sys.ports.staging.iter_mut() {
        *b = rng.next(0x100) as u8;
    }
    let vram0 = sys.ports.acrtc.vram.0.to_vec();
    probe_on(&mut sys);
    let (mut log, mut vid, mut brg) = (CpuLog::default(), Vid::default(), Brg::default());
    {
        let mut d = Drv {
            sys: &mut sys,
            log: &mut log,
            vid: &mut vid,
            brg: &mut brg,
            rng,
            at: 8,
        };
        for (r, v) in CASE_B {
            d.acrtc(r, v);
        }
        d.acrtc(0x02, 0x2A00);
        let end = d.at + len;
        while d.at < end {
            if d.dma_idle() {
                // DMA の合間に、バイトの書込みを含むアクセスを出す
                for _ in 0..d.rng.next(4) {
                    acrtc_access(&mut d);
                }
                start_dma(&mut d);
            }
            match d.rng.next(100) {
                0..=59 => acrtc_access(&mut d),
                60..=84 => {
                    let n = 1 + d.rng.next(20);
                    d.idle(n);
                }
                _ => {
                    let n = 1 + d.rng.next(300);
                    d.idle(n);
                }
            }
        }
        let at = d.at;
        d.sys.sync(at);
    }
    finish(name, sys, log, vid, brg, vram0)
}

/// 筋書きの終わり：記録を取り出して閉じる。
fn finish(
    name: &'static str,
    mut sys: System,
    log: CpuLog,
    mut vid: Vid,
    mut brg: Brg,
    vram0: Vec<u16>,
) -> Scenario {
    drain(&mut sys, &mut vid, &mut brg, true);
    vid.finish();
    writeln!(brg.out, "Z {}", sys.ports.now()).unwrap();
    let vram = sys.ports.acrtc.vram.0.to_vec();
    Scenario {
        name,
        log,
        vid,
        brg,
        vram0,
        vram,
    }
}

/// 乱数の画面：VRAM を乱数で埋め、案B の画面を動かして、描画・表示の設定・映像の窓のアクセスを混ぜる。
fn random_display(name: &'static str, seed: u64, len: u64) -> Scenario {
    let mut sys = System::new();
    let mut rng = Rng(seed);
    for w in sys.ports.acrtc.vram.0.iter_mut() {
        *w = rng.next(0x1_0000) as u16;
    }
    let vram0 = sys.ports.acrtc.vram.0.to_vec();
    probe_on(&mut sys);
    let (mut log, mut vid, mut brg) = (CpuLog::default(), Vid::default(), Brg::default());
    {
        let mut d = Drv {
            sys: &mut sys,
            log: &mut log,
            vid: &mut vid,
            brg: &mut brg,
            rng,
            at: 8,
        };
        for i in 0..16 {
            let v = d.rng.next(0x1000) as u16;
            d.ww(0x27_0000 + 2 * i, v);
        }
        for (r, v) in CASE_B {
            d.acrtc(r, v);
        }
        window(&mut d, 0x4300);
        let end = d.at + len;
        while d.at < end {
            match d.rng.next(100) {
                0..=58 => window_access(&mut d),
                59..=62 => {
                    if d.acrtc_idle() {
                        draw(&mut d);
                    }
                }
                63..=64 => vary_display(&mut d),
                65..=84 => {
                    let n = 1 + d.rng.next(40);
                    d.idle(n);
                }
                _ => {
                    let n = 1 + d.rng.next(600);
                    d.idle(n);
                }
            }
        }
        let at = d.at;
        d.sys.sync(at);
    }
    finish(name, sys, log, vid, brg, vram0)
}

fn hex16(words: &[u16]) -> String {
    let mut s = String::with_capacity(words.len() * 5);
    for w in words {
        writeln!(s, "{w:04X}").unwrap();
    }
    s
}

/// 1 つの筋書きの記録。
struct Scenario {
    name: &'static str,
    log: CpuLog,
    vid: Vid,
    brg: Brg,
    vram0: Vec<u16>,
    vram: Vec<u16>,
}

fn scenarios(quick: bool) -> Vec<Scenario> {
    let f = |n: u64| if quick { n * FRAME / 4 } else { n * FRAME };
    let mut out = Vec::new();
    for (name, cart, len) in [
        ("bios", None, 3),
        ("game", Some("sdk/samples/game/build/game.bin"), 3),
    ] {
        let Some(mut c) = boot(cart) else {
            eprintln!("{name}: ROM がないので飛ばす");
            continue;
        };
        let (mut log, mut vid, mut brg) = (CpuLog::default(), Vid::default(), Brg::default());
        run_cpu(&mut c, &mut log, &mut vid, &mut brg, f(len));
        out.push(finish(name, c.sys, log, vid, brg, vec![0; 0x1_0000]));
    }
    for (name, seed) in [
        ("random_display", 0x1985_0C0D_E0E0_7777_u64),
        ("random_display2", 0x0BAD_F00D_2468_1357),
    ] {
        out.push(random_display(name, seed, f(3)));
    }
    for (name, seed) in [
        ("random_bridge", 0x5EED_AC0D_1985_0001_u64),
        ("random_bridge2", 0x7777_0C0D_D3AC_2468),
    ] {
        out.push(random_bridge(name, seed, f(3)));
    }
    out
}

#[test]
fn video_traces() {
    let dir = std::env::var_os("FC85_VIDEO_TRACE");
    let quick = dir.is_none() || std::env::var_os("FC85_VIDEO_QUICK").is_some();
    for s in scenarios(quick) {
        let (name, v, c) = (s.name, &s.vid, &s.log.counts);
        let random = name.starts_with("random");
        // 表示の読出し、リフレッシュ、属性のサイクルと、色の付いた画素がある（短いと BIOS はまだ表示を始めない）
        if random || !quick {
            // ゲームは初めの数フレームでは色を付けない（パレットが黒のまま VRAM を消す）。ブリッジの筋書きは
            // パレットを書かない
            let dark = name == "game" || name.starts_with("random_bridge");
            let lit = if dark { 0 } else { 1000 };
            assert!(
                v.kinds[1] > 1000 && v.kinds[4] > 100 && v.kinds[5] > 10 && v.lit >= lit,
                "{name}: 種類 {:?}、色 {}",
                v.kinds,
                v.lit
            );
        }
        let (b, a) = (&s.brg.counts, &s.log.acounts);
        if name.starts_with("random_bridge") {
            // DMA の両向き、DONE の付いた答え、CQ、68000 の読み書き、バイトの書込み、DMA を待ったアクセス
            let n = if quick { 50 } else { 200 };
            assert!(
                b[2] > n
                    && b[3] > n
                    && b[7] > 10
                    && b[0] > 4 * n
                    && a[0] > n
                    && a[1] > n
                    && a[2] > 10
                    && a[4] > 10,
                "{name}: ブリッジ {b:?}、ACRTC の窓 {a:?}"
            );
        }
        if name.starts_with("random_display") && !quick {
            // 描画の読み書き、横のズーム、穴、ずらした描画のサイクル、ウィンドウ、カーソル、映像の窓のアクセス
            assert!(
                v.kinds[6] > 100
                    && v.kinds[7] > 100
                    && v.kinds[2] > 100
                    && v.kinds[3] > 10
                    && v.shifted > 10
                    && v.disp2 > 10
                    && v.cud > 10,
                "{name}: 種類 {:?}、ずらした {}、DISP2 {}、CUD {}",
                v.kinds,
                v.shifted,
                v.disp2,
                v.cud
            );
            assert!(
                c[0] > 50 && c[1] > 10 && c[2] > 50 && c[3] > 20,
                "{name}: 映像の窓 {c:?}"
            );
        }
        if let Some(d) = &dir {
            let d = std::path::Path::new(d);
            std::fs::write(d.join(format!("{name}.vid")), &v.out).unwrap();
            std::fs::write(d.join(format!("{name}.cpu")), format!("V 1\n{}", s.log.out)).unwrap();
            std::fs::write(d.join(format!("{name}.vram0.hex")), hex16(&s.vram0)).unwrap();
            std::fs::write(d.join(format!("{name}.vram.hex")), hex16(&s.vram)).unwrap();
            std::fs::write(d.join(format!("{name}.brg")), format!("V 1\n{}", s.brg.out)).unwrap();
            std::fs::write(
                d.join(format!("{name}.acpu")),
                format!("V 1\n{}", s.log.aout),
            )
            .unwrap();
            eprintln!(
                "{name}: メモリサイクル {:?}（何もしない・表示・繰り返し・穴・リフレッシュ・属性・描画の読み・書き）、\
                 組にならない 2CLK {}、ずらした描画 {}、色の付いた画素 {}、DISP2 {}、CUD {}、\
                 映像の窓 {c:?}（パレット・バスエラー・読出し・レジスタの書込み・RESET）、\
                 ブリッジ {b:?}（CQ・T1・DMA の書込み・読出し・答え・打切り・RDY1・DONE）、\
                 ACRTC の窓 {a:?}（読出し・書込み・バイトの書込み・ほかのバスエラー・5 ウェイト以上）",
                v.kinds, v.singles, v.shifted, v.lit, v.disp2, v.cud
            );
        }
    }
}
