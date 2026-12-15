//! ADPCM のアダプタ：MSM5205 と port 5 の FIFO のつなぎ（DR-017、DR-018、DR-035、仕様書 §06・§07）。
//!
//! 模型：
//! - MSM5205 は 384 kHz の発振で進める（core 層の `PERIOD_384K`）。ベンド点のジャンパで外部クロックに
//!   替えられる（DR-035。`set_input_period`）。
//! - V̄C̄K̄ の立上りで、次の取込み（立下りの 6 クロック後。台帳 MSM5205.md §3.2）に使うニブルを D3〜D0 に
//!   置く [P]。byte の 1 つ目のニブルのときに FIFO から 1 byte を取り出す。既定は上位のニブルから、CTRL で
//!   下位からにできる（DR-017 (3)）。もう片方のニブルは 1 つ目のときに分けて覚える（ANB の O3–O0）。
//! - 置く時点は回路（bports.md §05、DR-170）に合わせる：74S175 が q1・q3＋15 ns で 2 段に取り、APS が q3 の縁で
//!   立上りを見て、次の q0 の縁で置く。立上りが (τ3(j−1), τ3(j)]（τ3(j) はスロット j の q3＋15 ns）にあれば、
//!   スロット j＋1 の頭（Fabric のアクセス j の後、j＋1 の前）。FIFO の空は ORQ（q2(j＋1) の OR）で見るので、
//!   アクセス j までを含む。
//! - FIFO が空（OR の線が 0）なら 0x08 を使い（ニブル 0000 と 1000 が交互になる）、UNDERRUN を記録する
//!   （DR-017 (2)）。CTRL の「置換しない」（Bend）では、Shift Out をせず FIFO の出力（Q）の byte を使う：空なら
//!   前に出した byte、EMPTY のテストピンを H に固定したときは先頭の byte（取り出さない）。
//! - RESET（CTRL の RESET。電源投入時は 1 [P]）の間は FIFO から取り出さず、解除の後は byte の 1 つ目の
//!   ニブルから始める [P]。
//! - 半分空きの割込みは、外の語数のカウンタ（74S169×2 の下位 7 bit。`Fifo::count`）が 32 以下の間のレベル
//!   （DR-017 (4)、DR-170）。
//! - TRIGGER 5 は V̄C̄K̄ のピンのレベル（DR-018）。
//! - S1＝S2＝H（V̄C̄K̄ が入力になる Bend のモード）では V̄C̄K̄ を駆動しないので、取込みは起きない [V]。
//! - CTRL は構造体の値で持つ（ビットは console.rs の窓）。
//! - Bend モードの MSM5205 のソケットの線（`adpcm`、DR-225）：アダプタは元の値のまま動き、MSM5205 の D3〜D0 と
//!   RESET だけが線を通った値を受ける。浮かせた線は、ニブルを置くたびと CTRL を書いたときに値を決める [P]。
//! - DA OUT（段階 4、analog.rs の入力）：V̄C̄K̄ の立下りから 2 クロック（5.2 µs）後に、そのときの DAC の符号
//!   （前の周期に取り込んだニブルを復号した値）に変わる（台帳 MSM5205.md §3.2 の図。段数は [V]）。取込みは
//!   立下りの 6 クロック後なので、取り込んだ値が DA OUT に出るのは、次の周期の立下りの 2 クロック後
//!   （8 kHz で 44 クロック、114.6 µs 後）。デジタルの出力（DR-054）は遅れのない `dac_code` のまま。

use crate::bend::BusLines;
use crate::fifo::Fifo;
use fc85_chips::msm5205::{Edge, Msm5205};
use fc85_core::time::{Clock, PERIOD_16M, PERIOD_384K, SLOT, Time};
use serde::{Deserialize, Serialize};

/// FIFO が空のときに使う byte（DR-017 (2)）。
pub const UNDERRUN_BYTE: u8 = 0x08;

/// スロットの頭から、74S175 が V̄C̄K̄ を取る時刻のうち APS が見るもの（q3＋15 ns。PH0↑）。
pub const TAU3: Time = 3 * PERIOD_16M + 227;

/// 時刻 `t` の V̄C̄K̄ の立上りを置くスロット（その頭）。
pub fn rise_head(t: Time) -> u64 {
    (t + SLOT - 1 - TAU3) / SLOT + 1
}

/// V̄C̄K̄ の立下りから DA OUT が変わるまでの発振のクロック数（台帳 MSM5205.md §3.2）。
pub const DA_OUT_DELAY: u8 = 2;

/// ADPCM ブリッジの CTRL（台帳 MSM5205.md §4.6 の案）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdpcmCtrl {
    /// MSM5205 の RESET。
    pub reset: bool,
    /// S1・S2（既定は H・L で 8 kHz）。
    pub s1: bool,
    pub s2: bool,
    /// ニブルを下位から使う。
    pub low_first: bool,
    /// FIFO が空のとき 0x08 に置き換えない（Bend）。
    pub no_replace: bool,
    /// 半分空きの割込みを許す。
    pub half_irq: bool,
}

impl Default for AdpcmCtrl {
    fn default() -> Self {
        Self {
            reset: true,
            s1: true,
            s2: false,
            low_first: false,
            no_replace: false,
            half_irq: false,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdpcmPort {
    pub msm: Msm5205,
    clk: Clock,
    ctrl: AdpcmCtrl,
    /// byte のもう片方のニブル（ANB の O3–O0）。
    #[serde(default)]
    other: u8,
    /// 次に使うのが byte の 2 つ目のニブルか。
    second: bool,
    /// V̄C̄K̄ の立上りを置くスロット（`rise_head`）。
    #[serde(default)]
    pending: Option<u64>,
    /// V̄C̄K̄ の最後の縁の時刻（STATUS の bit 10 が過去のレベルを見る）。
    #[serde(default)]
    vck_at: Time,
    /// UNDERRUN（STATUS、W1C）。
    pub underrun: bool,
    /// 空の FIFO から byte を取ろうとした回数。
    pub underruns: u64,
    /// 取込みの数と、最後に取り込んだニブル。
    pub captures: u64,
    pub last_nibble: u8,
    /// DA OUT の 10 bit の符号と、それに変わった時刻（analog.rs の入力）。電源投入時は 0（中央）[V]。
    #[serde(default)]
    pub da_out: i16,
    #[serde(default)]
    pub da_at: Time,
    /// DA OUT が変わるまでの残りのクロック数（0 は待っていない）。
    #[serde(default)]
    da_wait: u8,
    /// MSM5205 のソケットの D0〜D3 と RESET の線のベンド（`adpcm`、DR-225）。手を加えていなければ `None`。
    #[serde(default)]
    bend: Option<Box<AdpcmBend>>,
}

/// MSM5205 のソケットの線（DR-225）。アダプタ（ANB・APS・CTRL のラッチ）は元の値のまま動き、MSM5205 だけが
/// 線を通った値を受ける。値は bit 0〜3 がニブル、bit 4 が RESET（`bend::ADPCM_PINS`）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct AdpcmBend {
    lines: BusLines,
    /// アダプタが D3〜D0 に置いたニブル（線を通る前）。
    nibble: u8,
}

impl Default for AdpcmPort {
    fn default() -> Self {
        Self::new()
    }
}

impl AdpcmPort {
    pub fn new() -> Self {
        let mut a = Self {
            msm: Msm5205::new(),
            clk: Clock::new(PERIOD_384K, 0),
            ctrl: AdpcmCtrl::default(),
            other: 0,
            second: false,
            pending: None,
            vck_at: 0,
            underrun: false,
            underruns: 0,
            captures: 0,
            last_nibble: 0,
            da_out: 0,
            da_at: 0,
            da_wait: 0,
            bend: None,
        };
        a.set_ctrl(AdpcmCtrl::default());
        a
    }

    pub fn ctrl(&self) -> AdpcmCtrl {
        self.ctrl
    }

    /// CTRL の書込み。
    pub fn set_ctrl(&mut self, ctrl: AdpcmCtrl) {
        self.ctrl = ctrl;
        self.msm.set_reset(ctrl.reset);
        self.msm.set_rate_pins(ctrl.s1, ctrl.s2);
        if ctrl.reset {
            self.second = false;
        }
        if self.bend.is_some() {
            self.drive_pins(None);
        }
    }

    /// MSM5205 のソケットの線（DR-225。`None` は挿したまま）。
    pub fn set_lines(&mut self, lines: Option<BusLines>) {
        let nibble = self
            .bend
            .as_ref()
            .map_or_else(|| self.msm.data(), |b| b.nibble);
        self.bend = lines.map(|lines| Box::new(AdpcmBend { lines, nibble }));
        if self.bend.is_some() {
            self.drive_pins(None);
        } else {
            self.msm.set_data(nibble);
            self.msm.set_reset(self.ctrl.reset);
        }
    }

    /// 線を通した D3〜D0 と RESET を MSM5205 に入れる（`nibble` はアダプタが新しく置いたニブル）。浮かせた線は
    /// ここで値を決める（ニブルを置くたびと、CTRL を書いたとき）。
    #[cold]
    #[inline(never)]
    fn drive_pins(&mut self, nibble: Option<u8>) {
        let Some(b) = self.bend.as_mut() else {
            return;
        };
        if let Some(n) = nibble {
            b.nibble = n & 0x0F;
        }
        let v = u32::from(b.nibble) | (u32::from(self.ctrl.reset) << 4);
        let o = b.lines.route(v);
        self.msm.set_data((o & 0x0F) as u8);
        self.msm.set_reset(o & 0x10 != 0);
    }

    /// 発振の周期（既定は 384 kHz）。
    pub fn set_input_period(&mut self, period: Time) {
        self.clk.set_period(period);
    }

    /// PORT_RESET の bit 5：byte の 1 つ目のニブルから始め直す [P]。
    pub fn restart_byte(&mut self) {
        self.second = false;
    }

    /// TRIGGER 5 のレベル（V̄C̄K̄ のピン）。
    pub fn vck(&self) -> bool {
        self.msm.vck()
    }

    /// 時刻 `t`（進めた時刻より前で、最後の縁の 1 つ前の縁より後）の V̄C̄K̄ のピンのレベル。V̄C̄K̄ の縁の間は発振の
    /// 24 クロック以上あく。
    pub fn vck_at_time(&self, t: Time) -> bool {
        // 最後の縁より前なら、今のレベルの反対
        self.msm.vck() == (t >= self.vck_at)
    }

    /// 次の取込みが byte の 2 つ目のニブルか（APS の SEC）と、もう片方のニブル（ANB の O3–O0）。読むだけ
    /// （HDL の突き合わせの記録。DR-174）。
    pub fn nibble_state(&self) -> (bool, u8) {
        (self.second, self.other)
    }

    /// V̄C̄K̄ の最後の縁の時刻（読むだけ。DR-174）。
    pub fn vck_edge_at(&self) -> Time {
        self.vck_at
    }

    /// 半分空きの割込み。
    pub fn irq(&self, fifo: &Fifo) -> bool {
        self.ctrl.half_irq && fifo.count() <= 32
    }

    /// `end` より前の発振の立上りを進める。V̄C̄K̄ の立上りは `rise_head` のスロットの頭で置く（`end` が呼ぶ側の
    /// スロットの終わりなので、そのスロットの中の発振の立上りより前に置く）。
    pub fn run(&mut self, end: Time, fifo: &mut Fifo) {
        while let Some(at) = self.clk.take_before(end) {
            if let Some(h) = self.pending
                && h * SLOT <= at
            {
                self.pending = None;
                self.act(fifo);
            }
            let t = self.msm.tick();
            if let Some(c) = t.capture {
                self.captures += 1;
                self.last_nibble = c.nibble;
            }
            if self.da_wait > 0 {
                self.da_wait -= 1;
                if self.da_wait == 0 {
                    self.da_out = self.msm.dac_code();
                    self.da_at = at;
                }
            }
            match t.edge {
                Some(Edge::Rise) => {
                    self.vck_at = at;
                    self.pending = Some(rise_head(at));
                }
                Some(Edge::Fall) => {
                    self.vck_at = at;
                    self.da_wait = DA_OUT_DELAY;
                }
                None => {}
            }
        }
        if let Some(h) = self.pending
            && h * SLOT < end
        {
            self.pending = None;
            self.act(fifo);
        }
    }

    /// 取込み（APS の FD の q0 の縁）：次のニブルを置く。
    fn act(&mut self, fifo: &mut Fifo) {
        if self.ctrl.reset {
            self.second = false;
            if self.bend.is_some() {
                self.drive_pins(None);
            }
            return;
        }
        let nibble = if self.second {
            self.other
        } else {
            let byte = if fifo.or() {
                fifo.shift_out() as u8
            } else {
                self.underrun = true;
                self.underruns += 1;
                if self.ctrl.no_replace {
                    fifo.peek() as u8
                } else {
                    UNDERRUN_BYTE
                }
            };
            let (first, other) = if self.ctrl.low_first {
                (byte & 0x0F, byte >> 4)
            } else {
                (byte >> 4, byte & 0x0F)
            };
            self.other = other;
            first
        };
        if self.bend.is_some() {
            self.drive_pins(Some(nibble));
        } else {
            self.msm.set_data(nibble);
        }
        self.second = !self.second;
    }
}
