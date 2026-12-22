//! 映像のクロックのベンド点（仕様書 §11、DR-035 (1)・(5)）：Main RAM と VRAM の行の割当てと、リフレッシュが
//! 遅れたときの崩れ（DR-072 の `dram`）。
//!
//! 映像系の 21.47727 MHz を外部のクロックに替えると、ACRTC の 2CLK（÷4）と HSYNC が一緒に動く。Main RAM の
//! リフレッシュは HSYNC ごとに 5 行（DR-026）、VRAM のリフレッシュは ACRTC が HSYNC の間に行う（台帳 HD63484.md
//! §3.1）ので、クロックを下げるか止めると、どちらもリフレッシュの間が延びる。
//!
//! 模型 [P]（追跡は Bend モードのときだけ。通常モードでは何もしない）：
//! - 部品はどちらも 64K×1 の DRAM×16（HM4864A-12。Main RAM は DR-151）で、128 行のリフレッシュ
//!   （行の番地の下位 7 bit。RA7 の違う 2 行を一度に活性化する。HM4864A は 128 行／2 ms [D MEM8505 p.192]）。
//!   行のまとまりは 128 個、1 つが 2 行×256 列＝512 語。
//! - Main RAM の行は 68000 の A9〜A16（語の番地の bit 8〜15）、列は A1〜A8 [P]。同じ 512 byte の中を使う
//!   プログラムの作業領域（スタック、変数）は、CPU のアクセスで行が活性化されて残り、ほかが崩れる。
//!   リフレッシュは 7 bit のカウンタで、HSYNC ごとに 5 行（DR-026）。リフレッシュの要求が `MAIN_REFRESH_WATCHDOG`
//!   （約 72 µs）来なければ、16 MHz 系の見張りのカウンタが代わりに 5 行をリフレッシュする（DR-081）。ベンドの
//!   `dram refresh hsync` は見張りを切る。CPU の Main RAM へのアクセスも、その語の行を活性化する。
//! - CPU の Main RAM のアクセスの待ちは、回路（docs/spec/hostbus.md §07、DR-151）のリフレッシュとの取り合いで
//!   決める（`main_ram_start`。DR-152）。保持の模型のリフレッシュの時刻は、要求の縁ではなく HSYNC の始まりと
//!   見張りの周期で数える（数周期の差は保持に効かない）。
//! - VRAM の行は ACRTC の語の番地の bit 0〜7、列は bit 8〜15 [P]。ACRTC はリフレッシュの番地を MAD に出す
//!   （8 bit、台帳 §3.1）ので、それを行の番地の線に通すにはこの割当てになる（MAD7–0 に出るとした [V]）。
//!   表示の読出し（1 ラインに連続した 65 語）、描画の読み書き、リフレッシュが行を活性化する。表示の読出しは
//!   2 ラインで 128 行の全部を通る。
//! - 放電した値：行の番地の bit 0（RA0）が 0 の行は真のセルで 0、1 の行は補のセルで 1 [P]（折り返しの
//!   ビット線で、隣の行が BL と /BL に交互につながるとした。実際の配置は資料にない [V]）。崩れた Main RAM は
//!   512 byte ごとに $00 と $FF、VRAM は 1 語（4 画素）ごとにパレットの 0 番と 15 番の縦の縞に近づく。
//! - どのセルが先に崩れるかは `DramEnv::decays`（DR-072）。チップの番号は Main RAM が `MAIN_RAM_CHIP0`、
//!   VRAM が `VRAM_CHIP0` から（データの bit i がチップ CHIP0＋i）、セルの番号は語の番地。

use fc85_chips::hd63484::{DisplayOut, Vram};
use fc85_core::time::{PERIOD_16M, PERIOD_21M, Time, UNITS_PER_SECOND};
use serde::{Deserialize, Serialize};

use crate::access::AccessTime;
use crate::acrtc::AcrtcBridge;
use crate::analog::Analog;
use crate::bend::{CsyncPins, Mode, VIDEO_CLOCK_HZ, video_period_of};
use crate::console::System;
use crate::dram::{Dram, DramEnv};
use crate::video::{RASTER_H, VideoScope};

/// 映像系のクロックの公称の周波数（基板の 21.47727 MHz の発振器。Hz）。
pub const VIDEO_NOMINAL_HZ: f64 = UNITS_PER_SECOND as f64 / PERIOD_21M as f64;
/// 色副搬送波の公称の周波数（基板の 21.47727 MHz の ÷6。Hz）。
pub const SC_NOMINAL_HZ: f64 = UNITS_PER_SECOND as f64 / (6 * PERIOD_21M) as f64;

/// 行のまとまり（128 行のリフレッシュ）の数。
pub const GROUPS: usize = 128;
/// Main RAM の HSYNC ごとのリフレッシュの行の数（DR-026）。
pub const MAIN_ROWS_PER_HSYNC: u64 = 5;
/// HSYNC が来ないときに Main RAM のリフレッシュを起こす見張りのカウンタの周期（16 MHz の周期の数）：同期式の
/// カウンタ（74LS163×3）が 16 MHz の縁を数え、要求の次の縁で 0 に戻り、1152（bit 7 と bit 10）を次の縁で見るので、
/// 最後のリフレッシュの要求の縁から 1154 周期（72.125 µs）。128 行を 25.6 回で一巡して 1.85 ms で、2 ms に収まる。
/// 工場出荷の HSYNC（63.69 µs）では満ちない。DR-081、DR-152、DR-154 [P]。
pub const MAIN_REFRESH_WATCHDOG_EDGES: u64 = 1154;
pub const MAIN_REFRESH_WATCHDOG: Time = MAIN_REFRESH_WATCHDOG_EDGES * PERIOD_16M;
/// リフレッシュの一続きを始めた縁から、CPU の RAS を始められる最初の偶数の縁まで（16 MHz の周期）。一続きは
/// 24 周期で、最後の RAS の後に 2 周期休む。DR-152。
pub const MAIN_REFRESH_BLOCK: u64 = 26;
/// CPU の RAS の長さ（16 MHz の周期）。後の 2 周期はリフレッシュを始めない（プリチャージ）。DR-152。
pub const MAIN_RASC_EDGES: u64 = 6;
/// アクセスの待ちを決めるのに見るリフレッシュの要求の範囲（S4 の縁からさかのぼる 16 MHz の周期）。これより前の
/// 要求の一続きは、要求が 2 つ続いても終わっている。
const MAIN_REFRESH_WINDOW: u64 = 200;
/// `DramEnv::decays` のチップの番号の始まり。
pub const MAIN_RAM_CHIP0: u32 = 0x100;
pub const VRAM_CHIP0: u32 = 0x200;

/// Main RAM の語（0〜0xFFFF）の行の番地（A9〜A16）。
#[inline]
pub fn main_row(word: usize) -> usize {
    word >> 8
}

/// VRAM の語（0〜0xFFFF）の行の番地（語の番地の bit 0〜7）。
#[inline]
pub fn vram_row(word: usize) -> usize {
    word & 0xFF
}

/// 行の放電した値（16 bit）：RA0 が 1 なら補のセルで 1。
#[inline]
pub fn discharged(row: usize) -> u16 {
    if row & 1 != 0 { 0xFFFF } else { 0 }
}

/// 語の 16 bit のうち崩れるものを放電した値にする。
fn decay_word(d: &Dram, chip0: u32, word: usize, v: u16, p: f64, dis: u16) -> u16 {
    let env = d.env();
    let cell = word as u32;
    let lo = env.decay_byte(v as u8, chip0, cell, p, dis as u8);
    let hi = env.decay_byte((v >> 8) as u8, chip0 + 8, cell, p, (dis >> 8) as u8);
    (u16::from(hi) << 8) | u16::from(lo)
}

impl System {
    /// 映像系の 21.47727 MHz の周波数（Hz。0 は止まっている）。外部のクロックは、時刻の単位に丸める前の
    /// 周波数（テレビの模型が見る。色副搬送波の引込みは時刻の 1 単位より細かい [P]）。
    pub fn video_clock_hz(&self) -> f64 {
        let p = self.ports.acrtc.video_period();
        if p == 0 {
            return 0.0;
        }
        match self.bends.clocks.video {
            Some(m) if self.bends.mode == Mode::Bend && video_period_of(Some(m)) == p => {
                m as f64 / 1000.0
            }
            _ => UNITS_PER_SECOND as f64 / p as f64,
        }
    }

    /// 色副搬送波の周波数（Hz。0 は止まっている）。Bend モードで ÷6（U163）のソケットに外の発振器をつないだ
    /// （`clock sc`、DR-224）ならその値、ほかは映像系のクロックの ÷6。発振器を音で動かす（`vco sc`、DR-227）
    /// なら、その中心（`clock sc` がなければ公称の 3.579545 MHz）。映像系のクロックを音で動かす（`vco video`、
    /// DR-228）なら、その中心の ÷6。
    pub fn subcarrier_hz(&self) -> f64 {
        let bend = self.bends.mode == Mode::Bend;
        match self.bends.clocks.sc {
            Some(m) if bend => m as f64 / 1000.0,
            None if bend && self.bends.vco.sc > 0 => SC_NOMINAL_HZ,
            _ => match self.video_vco() {
                Some((center, _)) => center / 6.0,
                None => self.video_clock_hz() / 6.0,
            },
        }
    }

    /// 色副搬送波が LINE OUT の L で動いているなら、中心の周波数（Hz）と感度（Hz/V）。外の発振器を動かす
    /// （`vco sc`、DR-227）か、÷6 のままで映像系のクロックを動かす（`vco video`、DR-228。中心と感度の ÷6）。
    /// 外の発振器が止まっている（`clock sc 0`）か、一定の外の発振器か、Bend モードでなければ `None`。テレビの
    /// 模型が見る。
    pub fn sc_vco(&self) -> Option<(f64, f64)> {
        let b = &self.bends;
        if b.mode != Mode::Bend {
            return None;
        }
        if b.clocks.sc.is_none() && b.vco.sc == 0 {
            return self.video_vco().map(|(c, k)| (c / 6.0, k / 6.0));
        }
        let center = self.subcarrier_hz();
        (b.vco.sc > 0 && center > 0.0).then(|| (center, f64::from(b.vco.sc)))
    }

    /// 映像系のクロックの外部入力を LINE OUT の L で動かしている（`vco video`、DR-228）なら、中心の周波数
    /// （`clock video`、なければ 21.47727 MHz。Hz）と感度（Hz/V）。止めている（`clock video 0`）か、Bend
    /// モードでなければ `None`。
    pub fn video_vco(&self) -> Option<(f64, f64)> {
        let b = &self.bends;
        if b.mode != Mode::Bend || b.vco.video == 0 {
            return None;
        }
        let center = match b.clocks.video {
            Some(0) => return None,
            Some(m) => m as f64 / 1000.0,
            None => VIDEO_NOMINAL_HZ,
        };
        Some((center, f64::from(b.vco.video)))
    }

    /// VSY の HSYNC・VSYNC の入力のテストピン（`csync`、DR-224）。通常モードはソケットに挿したまま。
    pub fn csync_pins(&self) -> CsyncPins {
        if self.bends.mode == Mode::Bend {
            self.bends.csync
        } else {
            CsyncPins::default()
        }
    }

    /// LINE OUT の L を BA7230LS の R・G・B の入力に混ぜる利得（V/V。`amix`、DR-226）。Bend モードで混ぜて
    /// いなければ `None`。テレビの模型が見る。
    pub fn rgb_mix(&self) -> Option<[f64; 3]> {
        (self.bends.mode == Mode::Bend && self.bends.amix != [0; 3])
            .then(|| self.bends.amix.map(|g| f64::from(g) / 1000.0))
    }

    /// 映像のクロックのジャンパと、DRAM（Main RAM・VRAM）の保持の追跡を回路に入れる（`apply_bends` から）。
    /// 通常モードは基板の発振器で、追跡しない。
    pub(crate) fn apply_video_bends(&mut self, on: bool) {
        let now = self.now();
        let env = self.bends.dram;
        let a = &mut self.ports.acrtc;
        a.set_video_period(if on {
            self.bends.clocks.video_period()
        } else {
            PERIOD_21M
        });
        // 映像の線と ACRTC のデータ線（DR-223）：通常モードは何もつながない
        let b = &self.bends;
        a.video.bend = if on {
            crate::video::VideoBend::new(b.vdata.active(), b.rgb.active(), b.acrtc_db.active())
        } else {
            None
        };
        // 音と映像の混ぜ（DR-226）と、音で動かす色副搬送波・映像のクロック（DR-227、DR-228）：通常モードは
        // どれもつながない。テレビの模型が見る記録（ラインの始まりと LINE OUT の L）は、つないだときに空から始める
        let logs = on && (b.amix != [0; 3] || b.vco.sc > 0 || b.vco.video > 0);
        if logs != a.video.line_t.is_some() {
            a.video.line_t = logs.then(|| vec![0; RASTER_H]);
        }
        self.analog.set_out_log(logs);
        let cable = (on && b.vmix > 0).then_some((b.csync, b.vmix));
        match (a.video.scope.as_deref_mut(), cable) {
            (Some(s), Some((pins, gain))) => {
                s.pins = pins;
                s.gain = gain;
            }
            (_, cable) => {
                a.video.scope = cable.map(|(pins, gain)| Box::new(VideoScope::new(pins, gain)));
            }
        }
        // VRAM のアクセス時間（DR-083）：通常モードは個体 0・25 °C
        a.set_access_env(if on { env } else { DramEnv::default() });
        a.dram.set_env(env);
        self.main_dram.dram.set_env(env);
        self.main_dram.watchdog = !(on && self.bends.refresh_hsync_only);
        if on {
            a.dram.start(now);
            self.main_dram.start(now, a.video.lines);
        } else {
            a.dram.stop();
            self.main_dram.dram.stop();
        }
    }
}

/// 映像系のクロックを、今の LINE OUT の L の電圧に合わせる（`vco video`、DR-228）。`vco` は中心（Hz）と感度
/// （Hz/V）。発振器は中心の 1/4〜4 倍で頭打ちにする [P]。周期は時刻の単位に丸める（21.47727 MHz の近くで約
/// 30 kHz の段）。音の刻みの道から呼ぶので、`System` ごとは借りない（借りると、刻みの道で読んだ値を呼んだ後に
/// 読み直すことになり、遅くなる）。
#[cold]
#[inline(never)]
pub(crate) fn steer_video_clock(analog: &Analog, acrtc: &mut AcrtcBridge, (center, k): (f64, f64)) {
    let (lo, hi) = VIDEO_CLOCK_HZ;
    let f = (center + k * analog.output().0).clamp(lo.max(center / 4.0), hi.min(center * 4.0));
    acrtc.set_video_period(video_period_of(Some((f * 1000.0).round() as u64)));
}

/// Main RAM のリフレッシュの回路（DR-026、DR-081）と保持の模型。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MainRamRefresh {
    pub dram: Dram,
    /// 次にリフレッシュする行（7 bit のカウンタ）。
    pub row: u8,
    /// 数えた HSYNC（`Video::lines`）。
    lines: u64,
    /// HSYNC が来ないときの見張りのカウンタ（DR-081）が働くか。ベンドの `dram refresh hsync` で切る。
    #[serde(default = "yes")]
    pub watchdog: bool,
    /// 見張りのカウンタが次に満ちる時刻（追跡しているときだけ使う）。
    #[serde(default)]
    next_watchdog: Time,
    /// CPU が Main RAM の RAS を最後に始めた 16 MHz の縁（`main_ram_start`。DR-152）。
    #[serde(default)]
    pub rasc: Option<u64>,
}

fn yes() -> bool {
    true
}

/// HSYNC の始まりの時刻 `hs` から、リフレッシュの要求の縁（16 MHz の周期の番号。時刻 0 が縁 0）：74S74 が
/// `hs` の後の最初の縁 e1 で取り込み（同じ時刻の縁は取り込まない [P][V]）、DRC が e1＋1 で要求を立てる。
#[inline]
pub fn hsync_request(hs: Time) -> u64 {
    hs / PERIOD_16M + 2
}

/// Main RAM のリフレッシュの要求の縁を数える材料（DR-152）：分かっている HSYNC の要求の縁と、見張り。
#[derive(Clone, Copy, Debug, Default)]
pub struct RefreshRequests {
    /// HSYNC の要求の縁（前の HSYNC、直前の HSYNC、次の HSYNC。分からなければ `None`）。
    pub hsync: [Option<u64>; 3],
    /// これより前の HSYNC がないか（あれば、知らない要求より前の見張りは数えない）。電源投入のリセットの解除
    /// （時刻 0 の縁の直前）で見張りのカウンタは 0 から数え、最初の要求は縁 1153（DR-154）。
    pub complete: bool,
    /// 見張りのカウンタが働くか（ベンドの `dram refresh hsync` で切る）。
    pub watchdog: bool,
}

impl RefreshRequests {
    /// 縁 `x` 以後の最初の要求の縁。見張りは、`x` の前の最後の要求から 1154 周期ごと。
    pub fn next(&self, x: u64) -> Option<u64> {
        let known = self.hsync.iter().flatten().copied();
        let det = known.clone().filter(|&h| h >= x).min();
        if !self.watchdog {
            return det;
        }
        let w = MAIN_REFRESH_WATCHDOG_EDGES;
        let first = match known.filter(|&h| h < x).max() {
            Some(h) => h + w,
            None if self.complete => w - 1,
            None => return det,
        };
        let wd = first + x.saturating_sub(first).div_ceil(w) * w;
        Some(det.map_or(wd, |d| d.min(wd)))
    }
}

/// Main RAM の取り合い（hostbus.md §07、DR-152）：S4 の縁 `d`（偶数）で RAS を始めたい CPU のアクセスが RAS を
/// 始める縁を返す。`rasc` は前のアクセスが RAS を始めた縁で、このアクセスの縁にする。
///
/// 要求は立てた縁の次から見え、偶数の縁で、CPU の RAS がその前の 2 周期になければ一続きを始める（同じ縁の CPU
/// より先）。CPU の RAS は始めた縁から 6 周期。要求が見えていれば、CPU の RAS はその一続きの始まり b から b＋26 の
/// 前まで始められない（まだ始まっていなくても待つ）。まだ始めていない要求に重なった要求は 1 つになり、一続きの
/// 間に来た要求は b＋26 で次の一続きになる。前のアクセスより前に見えた要求の一続きは、そのアクセスより前に
/// 終わっているので、見るのは前のアクセスの縁より後の要求だけでよい。
pub fn main_ram_start(req: &RefreshRequests, rasc: &mut Option<u64>, d: u64) -> u64 {
    let c = *rasc;
    let mut x = d.saturating_sub(MAIN_REFRESH_WINDOW).max(c.unwrap_or(0));
    let mut burst: Option<u64> = None;
    let mut start = d;
    loop {
        while let Some(h) = req.next(x).filter(|&h| h < start) {
            x = h + 1;
            if burst.is_some_and(|b| h < b) {
                continue;
            }
            let mut e = h + 1;
            if let Some(b) = burst {
                e = e.max(b + MAIN_REFRESH_BLOCK);
            }
            e += e % 2;
            if let Some(c) = c
                && (c + 2..c + MAIN_RASC_EDGES + 2).contains(&e)
            {
                e = c + MAIN_RASC_EDGES + 2;
            }
            burst = Some(e);
        }
        match burst {
            Some(b) if start < b + MAIN_REFRESH_BLOCK => start = b + MAIN_REFRESH_BLOCK,
            _ => break,
        }
    }
    *rasc = Some(start);
    start
}

impl Default for MainRamRefresh {
    fn default() -> Self {
        Self::new()
    }
}

impl MainRamRefresh {
    pub fn new() -> Self {
        Self {
            dram: Dram::new(GROUPS),
            row: 0,
            lines: 0,
            watchdog: true,
            next_watchdog: 0,
            rasc: None,
        }
    }

    /// 追跡を始める（Bend モード）。`lines` は今の HSYNC の数。
    pub fn start(&mut self, now: Time, lines: u64) {
        if !self.dram.tracking() {
            self.lines = lines;
            self.next_watchdog = now + MAIN_REFRESH_WATCHDOG;
        }
        self.dram.start(now);
    }

    /// 5 行をリフレッシュし、カウンタを進める。
    fn refresh_rows(&mut self, ram: &mut [u8], rows: u64, t: Time) {
        for k in 0..rows.min(GROUPS as u64) {
            let g = (u64::from(self.row) + k) as usize & (GROUPS - 1);
            self.activate(ram, g, t);
        }
        self.row = ((u64::from(self.row) + rows % GROUPS as u64) % GROUPS as u64) as u8;
    }

    /// `advance` がリフレッシュするか（HSYNC が来たか、見張りのカウンタが満ちた）。しないときに呼んでも変わらない。
    #[inline(always)]
    pub fn due(&self, lines: u64, now: Time) -> bool {
        lines != self.lines || now >= self.watchdog_at()
    }

    /// 追跡しているとき、HSYNC が来なければ見張りのカウンタが次に満ちる時刻（切っていれば来ない）。
    #[inline(always)]
    pub fn watchdog_at(&self) -> Time {
        if self.watchdog {
            self.next_watchdog
        } else {
            Time::MAX
        }
    }

    /// 時刻 `now` まで進める：見張りのカウンタが満ちた分と、HSYNC（`lines` 本目が `hs`）の分をリフレッシュ
    /// する（DR-026、DR-081）。追跡しているときに、`due` のスロットで呼ぶ。
    pub fn advance(&mut self, ram: &mut [u8], lines: u64, hs: Time, now: Time) {
        let new = lines != self.lines;
        if self.watchdog {
            let until = if new { hs } else { now };
            // 長く進めていなければ、位相を保って最後の 32 回だけにする（それより前の分は 128 行を一巡済み）
            let w = MAIN_REFRESH_WATCHDOG;
            if self.next_watchdog + 32 * w < until {
                self.next_watchdog += (until - 32 * w - self.next_watchdog) / w * w;
            }
            while self.next_watchdog < until || (!new && self.next_watchdog == until) {
                let t = self.next_watchdog;
                self.refresh_rows(ram, MAIN_ROWS_PER_HSYNC, t);
                self.next_watchdog = t + w;
            }
        }
        if new {
            self.hsync(ram, lines, hs);
            self.next_watchdog = hs + MAIN_REFRESH_WATCHDOG;
        }
    }

    /// 行のまとまり `g` を活性化し、崩れるセルがあれば崩す。
    #[inline]
    fn activate(&mut self, ram: &mut [u8], g: usize, t: Time) {
        if let Some(p) = self.dram.activate(g, t) {
            self.decay(ram, g, p);
        }
    }

    #[cold]
    #[inline(never)]
    fn decay(&mut self, ram: &mut [u8], g: usize, p: f64) {
        for row in [g, g | 0x80] {
            let dis = discharged(row);
            for word in row << 8..(row + 1) << 8 {
                let i = 2 * word;
                let v = u16::from_be_bytes([ram[i], ram[i + 1]]);
                let n = decay_word(&self.dram, MAIN_RAM_CHIP0, word, v, p, dis);
                ram[i..i + 2].copy_from_slice(&n.to_be_bytes());
            }
        }
    }

    /// 68000 の Main RAM へのアクセス（語の番地 `word`、時刻 `t`）。読み書きの前に呼ぶ。
    pub fn access(&mut self, ram: &mut [u8], word: usize, t: Time) {
        self.activate(ram, main_row(word) & (GROUPS - 1), t);
    }

    /// HSYNC を `lines` まで数えた：増えた数×5 行をリフレッシュする（時刻は最後の HSYNC の `t`）。
    pub fn hsync(&mut self, ram: &mut [u8], lines: u64, t: Time) {
        let n = lines.wrapping_sub(self.lines);
        if n == 0 {
            return;
        }
        self.lines = lines;
        let rows = n.saturating_mul(MAIN_ROWS_PER_HSYNC);
        self.refresh_rows(ram, rows, t);
    }
}

/// VRAM の行のまとまり `g` を活性化し、崩れるセルがあれば崩す。
#[inline]
fn vram_activate(dram: &mut Dram, mem: &mut [u16], g: usize, t: Time) {
    if let Some(p) = dram.activate(g, t) {
        vram_decay(dram, mem, g, p);
    }
}

/// 表示の 2CLK（時刻 `t`）が VRAM の行を活性化する：リフレッシュ、表示の読出し（横のズームの繰り返しのサイクルも、
/// VTM は RAS・CAS を出す。video.md §05）の順。
#[inline]
pub fn track_display(dram: &mut Dram, mem: &mut [u16], o: &DisplayOut, t: Time) {
    if let Some(r) = o.refresh {
        vram_activate(dram, mem, usize::from(r) & (GROUPS - 1), t);
    }
    if let Some(a) = o.fetch.or(o.repeat) {
        let g = vram_row((a & 0xFFFF) as usize) & (GROUPS - 1);
        vram_activate(dram, mem, g, t);
    }
}

#[cold]
#[inline(never)]
fn vram_decay(dram: &Dram, mem: &mut [u16], g: usize, p: f64) {
    for row in [g, g | 0x80] {
        let dis = discharged(row);
        for col in 0..256 {
            let word = row | (col << 8);
            mem[word] = decay_word(dram, VRAM_CHIP0, word, mem[word], p, dis);
        }
    }
}

/// 追跡しているときの VRAM：ACRTC の読み書きが行を活性化する。アクセス時間が足りなければ、読出しの間に
/// 合わない bit は 1、書込みの間に合わない bit は前の値のまま（DR-083）。
pub struct TrackedVram<'a> {
    pub mem: &'a mut [u16],
    pub dram: &'a mut Dram,
    pub read: &'a mut AccessTime,
    pub write: &'a mut AccessTime,
    /// この 2CLK の立上りの時刻。
    pub at: Time,
}

impl TrackedVram<'_> {
    /// 語番地 `addr`（下位 16 bit を使う）の行を活性化する。
    pub fn activate_word(&mut self, addr: u32) {
        let g = vram_row((addr & 0xFFFF) as usize) & (GROUPS - 1);
        vram_activate(self.dram, self.mem, g, self.at);
    }
}

impl Vram for TrackedVram<'_> {
    fn read(&mut self, addr: u32) -> u16 {
        self.activate_word(addr);
        // 間に合わない bit：DRAM の Dout は Hi-Z で、MAD の双方向バッファの浮いた入力は 1 [P][V]
        self.read
            .read(self.mem[(addr & 0xFFFF) as usize], || 0xFFFF)
    }
    fn write(&mut self, addr: u32, data: u16) {
        self.activate_word(addr);
        // 間に合わない bit：書きの CAS̄↓＋tRSH がサイクルの終わり（RAS̄↑）に入らず、前の値のまま [P][V]
        let m = &mut self.mem[(addr & 0xFFFF) as usize];
        let old = *m;
        *m = self.write.read(data, || old);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use fc85_core::time::{PERIOD_8M, UNITS_PER_SECOND};

    #[test]
    fn rows_and_discharged_values_follow_the_mapping() {
        // Main RAM：語 0x1234 は A9〜A16＝0x12 の行。VRAM：語 0x1234 は 0x34 の行
        assert_eq!(main_row(0x1234), 0x12);
        assert_eq!(vram_row(0x1234), 0x34);
        assert_eq!(discharged(0x12), 0);
        assert_eq!(discharged(0x13), 0xFFFF);
    }

    #[test]
    fn hsync_refreshes_five_rows_per_line_and_wraps_at_128() {
        let mut m = MainRamRefresh::new();
        let mut ram = vec![0u8; 0x2_0000];
        m.start(0, 10);
        m.hsync(&mut ram, 13, 1);
        assert_eq!(m.row, 15);
        // 25.6 ラインで一巡：26 ライン後は 15＋130＝145 → 17
        m.hsync(&mut ram, 39, 2);
        assert_eq!(m.row, 17);
        // 10 秒止めた後の 1 ラインは 5 行（17〜21）だけを活性化し、その行は崩れる（10 秒の割合は 0.999998）
        let s = UNITS_PER_SECOND;
        ram[2 * (18 << 8)..2 * (19 << 8)].fill(0xFF);
        ram[2 * (30 << 8)..2 * (31 << 8)].fill(0xFF);
        m.hsync(&mut ram, 40, 10 * s);
        assert_eq!(m.row, 22);
        let ones = |ram: &[u8], row: usize| -> u32 {
            ram[2 * (row << 8)..2 * ((row + 1) << 8)]
                .iter()
                .map(|b| b.count_ones())
                .sum()
        };
        // 行 17・145（RA0＝1、補のセル）は 1 に、行 18（RA0＝0、真のセル）は 0 になる
        assert!(ones(&ram, 17) >= 4090 && ones(&ram, 145) >= 4090);
        assert!(ones(&ram, 18) <= 6);
        // 活性化していない行 30 は、崩れていても読み書きされるまで値が変わらない（模型の約束）
        assert_eq!(ones(&ram, 30), 4096);
    }

    fn only_hsync(h: u64) -> RefreshRequests {
        RefreshRequests {
            hsync: [Some(h), None, None],
            complete: false,
            watchdog: false,
        }
    }

    #[test]
    fn main_ram_waits_follow_the_refresh_burst() {
        // hostbus.md §07：要求の縁 h（HSYNC の始まりの後の最初の縁の次）。一続きは h＋1 以後の偶数の縁 b から
        assert_eq!(hsync_request(10 * PERIOD_16M), 12);
        assert_eq!(hsync_request(10 * PERIOD_16M + 1), 12);
        let r = only_hsync(1001);
        // b＝1002。S4 の縁が b なら b＋26 まで待つ（13 クロック）、b＋24 なら 1 クロック、b＋26 なら待たない
        for (d, start) in [(1000, 1000), (1002, 1028), (1026, 1028), (1028, 1028)] {
            let mut rasc = None;
            assert_eq!(main_ram_start(&r, &mut rasc, d), start, "d {d}");
            assert_eq!(rasc, Some(start));
        }
        // CPU の RAS（縁 996〜1001）の後は 2 周期休むので、一続きは 1004 から。同じ縁の CPU より先
        let mut rasc = Some(996);
        assert_eq!(main_ram_start(&r, &mut rasc, 1004), 1030);
        // 一続きの間の要求は、終わった後の b＋26 で次の一続きになる
        let r2 = RefreshRequests {
            hsync: [Some(1001), Some(1010), None],
            complete: false,
            watchdog: false,
        };
        let mut rasc = None;
        assert_eq!(main_ram_start(&r2, &mut rasc, 1030), 1054);
        // 見張りの要求（100）の一続きが CPU の RAS（100〜105）の休みで 108 に遅れ、その縁の HSYNC の要求が
        // 134 からの 2 つ目になる。間の CPU は、2 つ目の一続きの後の 160 まで待つ
        let r3 = RefreshRequests {
            hsync: [Some(100), Some(108), None],
            complete: false,
            watchdog: false,
        };
        let mut rasc = Some(100);
        assert_eq!(main_ram_start(&r3, &mut rasc, 116), 160);
    }

    #[test]
    fn the_watchdog_requests_follow_the_last_request() {
        let w = MAIN_REFRESH_WATCHDOG_EDGES;
        let r = RefreshRequests {
            hsync: [Some(5000), None, None],
            complete: false,
            watchdog: true,
        };
        assert_eq!(r.next(4000), Some(5000));
        assert_eq!(r.next(5001), Some(5000 + w));
        assert_eq!(r.next(5000 + w + 1), Some(5000 + 2 * w));
        // HSYNC の前は、電源投入のリセットの解除から数える
        let r = RefreshRequests {
            hsync: [None, Some(5000), None],
            complete: true,
            watchdog: true,
        };
        assert_eq!(r.next(0), Some(w - 1));
        assert_eq!(r.next(w), Some(2 * w - 1));
        assert_eq!(r.next(4 * w), Some(5000));
    }

    /// hostbus_logic.py の `RamArbiter`：要求の一覧を全部持ち、アクセスごとに状態を進める。
    struct Reference {
        req: Vec<u64>,
        i: usize,
        burst: Option<u64>,
        rasc: Option<u64>,
    }

    impl Reference {
        fn access(&mut self, d: u64) -> u64 {
            let mut start = d;
            loop {
                while self.i < self.req.len() && self.req[self.i] < start {
                    let h = self.req[self.i];
                    self.i += 1;
                    if self.burst.is_some_and(|b| h < b) {
                        continue;
                    }
                    let mut e = h + 1;
                    if let Some(b) = self.burst {
                        e = e.max(b + MAIN_REFRESH_BLOCK);
                    }
                    e += e % 2;
                    if let Some(c) = self.rasc
                        && c + 2 <= e
                        && e < c + MAIN_RASC_EDGES + 2
                    {
                        e = c + MAIN_RASC_EDGES + 2;
                    }
                    self.burst = Some(e);
                }
                match self.burst {
                    Some(b) if start < b + MAIN_REFRESH_BLOCK => start = b + MAIN_REFRESH_BLOCK,
                    _ => break,
                }
            }
            self.rasc = Some(start);
            start
        }
    }

    #[test]
    fn main_ram_start_matches_the_reference_with_the_whole_history() {
        // 乱数の HSYNC（ふだんの 1019 周期、短め、見張りが満ちる長さ）と CPU のアクセス（続けて、少し空けて、
        // 長く空けて）。エミュレータと同じく、直前・前・次の HSYNC だけを見せて、全部を持つ参照と比べる
        let mut seed = 0x2545_F491_4F6C_DD1Du64;
        let mut rand = move |n: u64| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed % n
        };
        let w = MAIN_REFRESH_WATCHDOG_EDGES;
        let mut waited = 0;
        for case in 0..200 {
            let span = 200_000u64;
            let mut hs = Vec::new();
            let mut t = (300 + rand(3000)) * PERIOD_16M + rand(PERIOD_16M);
            while t < span * PERIOD_16M {
                hs.push(t);
                // 見張りの満了のすぐ後に HSYNC が来る間隔（1150〜1169）も混ぜる
                let gap = match rand(5) {
                    0 | 1 => 1019,
                    2 => 300 + rand(900),
                    3 => 1150 + rand(20),
                    _ => 1100 + rand(1600),
                };
                t += gap * PERIOD_16M + rand(PERIOD_16M);
            }
            // 要求の縁：HSYNC と、最後の要求から 1154 周期ごとの見張り（リセットの解除は縁 −1）
            let det: Vec<u64> = hs.iter().map(|&t| hsync_request(t)).collect();
            let mut req = Vec::new();
            let mut last = w - 1;
            let mut i = 0;
            loop {
                let wd = if req.is_empty() { last } else { last + w };
                let e = det.get(i).map_or(wd, |&h| h.min(wd));
                if e > span + 2000 {
                    break;
                }
                if det.get(i) == Some(&e) {
                    i += 1;
                }
                req.push(e);
                last = e;
            }
            let mut reference = Reference {
                req,
                i: 0,
                burst: None,
                rasc: None,
            };
            let mut rasc = None;
            let mut at = 100u64;
            while 2 * at < span {
                let now = at * PERIOD_8M;
                let n = hs.partition_point(|&t| t <= now);
                let r = RefreshRequests {
                    hsync: [
                        (n >= 2).then(|| det[n - 2]),
                        (n >= 1).then(|| det[n - 1]),
                        det.get(n).copied(),
                    ],
                    complete: n <= 2,
                    watchdog: true,
                };
                let d = 2 * at + 4;
                let got = main_ram_start(&r, &mut rasc, d);
                assert_eq!(got, reference.access(d), "case {case} at {at}");
                waited += u64::from(got > d);
                let waits = (got - d) / 2;
                at += 4
                    + waits
                    + match rand(40) {
                        0..=23 => 0,
                        24..=35 => rand(8),
                        36..=38 => rand(600),
                        _ => rand(3000),
                    };
            }
        }
        assert!(waited > 3000, "{waited}");
    }
}
