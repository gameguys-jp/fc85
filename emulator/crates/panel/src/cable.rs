//! VIDEO OUT を AUDIO IN に挿したケーブル（`vmix`。DR-226、DR-285）。板から届いた絵から VIDEO OUT の電圧を作り、LINE OUT の
//! 段（`line`）の Audio IN に入れる。値の式はエミュレータの記録（`fc85_board::video::VideoScope`）と同じ：CSYNC が L なら
//! −40 IRE、ほかは画素の輝度、ブランキングは 0 IRE を、音の刻みの区間ごとに平均する。
//!
//! 絵は 1 枚そろってから届くので、鳴るのは 1 フレーム前までの絵になる。走査の位相は板のものと合わせない（合わせても
//! 聞こえ方は変わらない）[P]。

use fc85_board::analog::TICK;
use fc85_board::bend::{CsyncPins, Pin};
use fc85_board::video::{RASTER_H, RASTER_W};
use fc85_core::time::Time;

/// HSYNC の幅（2CLK）と VSYNC の幅（ラスタ）。BIOS の設定。
const HSYNC: usize = 26;
const VSYNC: usize = 3;
const DOTS: usize = RASTER_W * RASTER_H;

#[derive(Default)]
pub struct Cable {
    /// 信号の値（IRE×10）の、フレームの頭からの和（`DOTS`＋1 個）。
    sum: Vec<i32>,
    /// 走査の位置（ドット）。
    at: f64,
    held: f64,
    /// 減衰（1 で直結）と、1 刻みに進むドット。
    gain: f64,
    step: f64,
}

impl Cable {
    /// 絵（`RASTER_W`×`RASTER_H`、0RGB の 12 bit）を入れる。
    pub fn load(&mut self, frame: &[u16], pins: CsyncPins) {
        let pin = |p: Pin, low: bool| match p {
            Pin::Open => low,
            Pin::Low => true,
            Pin::High => false,
        };
        self.sum.clear();
        self.sum.push(0);
        let mut s = 0;
        for (y, row) in frame.chunks_exact(RASTER_W).enumerate() {
            let vs = pin(pins.vsync, y < VSYNC);
            for (x, &c) in row.iter().enumerate() {
                s += if pin(pins.hsync, x < HSYNC) != vs {
                    -400
                } else {
                    let c = |n: u16| i32::from((c >> n) & 15);
                    (299 * c(8) + 587 * c(4) + 114 * c(0)) / 15
                };
                self.sum.push(s);
            }
        }
    }

    /// 利得（×1000）と、映像の 21.47727 MHz の周期（0 は止まっている）。
    pub fn set(&mut self, gain: u16, p21: Time) {
        self.gain = f64::from(gain) / 1000.0;
        self.step = if p21 == 0 {
            0.0
        } else {
            TICK as f64 / (4 * p21) as f64
        };
    }

    /// 頭からドット `x` までの和（フレームをくり返す）。
    fn until(&self, x: f64) -> f64 {
        let turns = (x / DOTS as f64).floor();
        let x = x - turns * DOTS as f64;
        let k = (x as usize).min(DOTS - 1);
        let (a, b) = (f64::from(self.sum[k]), f64::from(self.sum[k + 1]));
        turns * f64::from(self.sum[DOTS]) + a + (b - a) * (x - k as f64)
    }

    /// 次の刻みの、AUDIO IN の RCA の電圧（V）。140 IRE が約 2 V（`VideoScope::volts`）。
    pub fn volts(&mut self) -> f64 {
        if self.sum.len() == DOTS + 1 && self.step > 0.0 {
            let end = self.at + self.step;
            self.held = (self.until(end) - self.until(self.at)) / self.step / 10.0;
            self.at = end % DOTS as f64;
        }
        self.held * (2.0 / 140.0) * self.gain
    }
}
