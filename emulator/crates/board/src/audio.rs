//! 本体の音声クロック（TRIGGER 3）と、DOC 子基板がないときの本体 DAC。
//!
//! DR-018、DR-019、DR-035、仕様書 §06（port 2）・§07。
//!
//! 模型：
//! - 音声クロックは、8 MHz を N で割る 12 bit の分周器。入力はベンド点のジャンパで外部に替えられる
//!   （DR-035。`set_input_period`）。N は AUDIO_N（0x250102）の値で、0 は 4096 として数える [V]。
//!   N を書き換えると、次の拍から効く（分周器が一回りしたときに読み込む）[P]。
//! - 拍（TRIGGER 3 の立上り）は、分周器が一回りした入力クロックの立上り。出力は入力の 2 クロック
//!   （8 MHz で 250 ns）High にする（DR-018 の最小パルス幅）[P]。N が 2 以下では High のままで、
//!   トリガの立上りは出ない [V]。
//! - 本体 DAC は、拍ごとに port 2 の FIFO から 1 語を取り込む（上位 byte が L、下位 byte が R）。空（OR の線が
//!   0）なら直前の値を保ち、UNDERRUN を記録する（DR-019 (2)）。DOC 子基板があるときは FIFO を読まない
//!   （DR-019 (3)）。
//! - 取り込む時点は回路（bports.md §05、DR-170）に合わせる：分周器の BTG は拍ごとに返り、74S175 が q1・q3＋15 ns
//!   で 2 段に取り、DSQ が q0 の縁で前の q0 の縁の値と比べる。スロット h の頭（Fabric のアクセス h−1 の後、h の
//!   前）で取り込むのは、(σ(h−1), σ(h)]（σ(h) はスロット h の q1＋15 ns）の拍の数が奇数のとき。8 MHz の入力では
//!   q2(h−1) と q0(h) の拍がスロット h に入り、N＝1 では取り込まない（2 つずつ打ち消す）。`FabricPorts` が
//!   `run_split` で数える。

use crate::bend::BusLines;
use crate::fifo::Fifo;
use fc85_core::time::{Clock, PERIOD_8M, PERIOD_16M, Time};
use serde::{Deserialize, Serialize};

/// 音声クロックの分周器（TRIGGER 3、BIO の拍）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioClock {
    clk: Clock,
    /// 今の周期の N。
    n: u16,
    /// 次の周期から使う N（AUDIO_N に書いた値）。
    n_next: u16,
    count: u32,
    /// 出力が High の残りの入力クロック数。
    high: u8,
    /// 最後の拍の時刻。
    beat_at: Option<Time>,
    /// 拍の数。
    pub ticks: u64,
}

impl Default for AudioClock {
    fn default() -> Self {
        Self::new()
    }
}

impl AudioClock {
    /// 電源投入時。N は 0（4096 として数える）[V]。
    pub fn new() -> Self {
        Self {
            clk: Clock::new(PERIOD_8M, 0),
            n: 0,
            n_next: 0,
            count: 0,
            high: 0,
            beat_at: None,
            ticks: 0,
        }
    }

    /// AUDIO_N の書込み（12 bit）。
    pub fn set_n(&mut self, n: u16) {
        self.n_next = n & 0xFFF;
    }

    /// 今の周期の分周比。
    pub fn divisor(&self) -> u32 {
        if self.n == 0 { 4096 } else { u32::from(self.n) }
    }

    /// 入力クロックの周期（既定は 8 MHz）。
    pub fn set_input_period(&mut self, period: Time) {
        self.clk.set_period(period);
    }

    /// TRIGGER 3 のレベル。
    pub fn level(&self) -> bool {
        self.high > 0
    }

    /// 最後の拍（TRIGGER 3 の立上り）の時刻。DSP の拍のラッチ（DR-049）が使う。
    pub fn beat_at(&self) -> Option<Time> {
        self.beat_at
    }

    /// 次の拍の入力クロックの立上り（`run` の `end` がこれ以下なら拍はない。DR-136）。
    pub fn next_beat(&self) -> Time {
        let left = self.divisor().saturating_sub(self.count + 1);
        self.clk.next() + Time::from(left) * self.clk.period()
    }

    /// `end` より前の入力クロックの立上りを進め、拍の数を返す。スロットごとに呼ぶので展開する。
    #[inline(always)]
    pub fn run(&mut self, end: Time) -> u32 {
        // 拍の来ない区間はまとめて進める（立上りごとに進めたのと同じ状態になる）
        let next = self.clk.next();
        if next >= end {
            return 0;
        }
        let p = self.clk.period();
        // 8 MHz の入力はスロット（250 ns）に 2 つ（割り算は WebAssembly では重いので避ける）
        let k = match end - next {
            d if d <= p => 1,
            d if d <= 2 * p => 2,
            _ => (end - 1 - next) / p + 1,
        };
        if u64::from(self.count) + k < u64::from(self.divisor()) {
            self.count += k as u32;
            self.high = self.high.saturating_sub(k.min(255) as u8);
            self.clk.set_next(next + k * p);
            return 0;
        }
        let mut beats = 0;
        while let Some(t) = self.clk.take_before(end) {
            self.high = self.high.saturating_sub(1);
            self.count += 1;
            if self.count >= self.divisor() {
                self.count = 0;
                self.n = self.n_next;
                self.high = 2;
                self.beat_at = Some(t);
                self.ticks += 1;
                beats += 1;
            }
        }
        beats
    }

    /// `run(mid)` と `run(end)` の拍の数。
    #[inline(always)]
    pub fn run_split(&mut self, mid: Time, end: Time) -> (u32, u32) {
        let early = self.run(mid.min(end));
        (early, self.run(end))
    }
}

/// ベンドした DAC の線を通す（熱い道に入れない）。
#[cold]
#[inline(never)]
fn bent_out(l: &mut BusLines, v: u16) -> u16 {
    l.route(u32::from(v)) as u16
}

/// スロットの頭から、74S175 が BTG を取る時刻のうち DSQ が見るもの（q1＋15 ns。PH0↑）。
pub const DAC_SIGMA: Time = PERIOD_16M + 227;

/// 本体 DAC（HA17408×2、8 bit ステレオ。DR-019）の入口のラッチ。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MainDac {
    /// DAC に出している語（上位 byte が L、下位 byte が R）。電源投入時は 0 [V]。
    pub latch: u16,
    /// UNDERRUN（STATUS、W1C）。
    pub underrun: bool,
    /// 空の FIFO で取り込もうとした回数。
    pub underruns: u64,
    /// 取込みの数（取り込んだか保ったか。DIRECT の間も数える）。
    pub beats: u64,
    /// CTRL の DIRECT（DR-053）：拍で FIFO を読まず、CPU が DATA に書いた値を出す。
    #[serde(default)]
    pub direct: bool,
    /// ラッチ（74LS298×4）と HA17408×2 の間の線のベンド（`dac`、DR-225）。手を加えていなければ `None`。
    /// ラッチの値（`latch`、DATA の読出し）は変わらず、DAC が受ける値（`out`）だけが変わる。
    #[serde(default)]
    pub lines: Option<Box<BusLines>>,
}

impl MainDac {
    pub fn new() -> Self {
        Self::default()
    }

    /// 取込み（DSQ の q0 の縁）：FIFO から 1 語を取り込む。空なら保つ。
    pub fn act(&mut self, fifo: &mut Fifo) {
        self.beats += 1;
        if self.direct {
            return;
        }
        if fifo.or() {
            self.latch = fifo.shift_out();
        } else {
            self.underrun = true;
            self.underruns += 1;
        }
    }

    /// DAC が受ける語（上位 byte が L、下位 byte が R）。浮かせた線は読むたびに値が変わる。
    #[inline]
    pub fn out(&mut self) -> u16 {
        match &mut self.lines {
            None => self.latch,
            Some(l) => bent_out(l, self.latch),
        }
    }

    pub fn left(&self) -> u8 {
        (self.latch >> 8) as u8
    }

    pub fn right(&self) -> u8 {
        self.latch as u8
    }
}
