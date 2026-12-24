//! 板のデジタルの音（48 kHz、DR-054 の和）を、エミュレータのアナログの段（`fc85_board::analog`）に通して LINE OUT の
//! 音にする（DR-274）。帰還（`fb`）の輪もここで閉じる。
//!
//! 板は、DOC の S/H の和と ADPCM を足した後の値だけを送る。段は線形なので、足した値を DOC の道（反転加算、LPF、
//! ミキサ、結合容量）に通す。違うのは ADPCM の LPF（3.4 kHz）を通らないことと、飽和の時点だけ。
//! 48 kHz の値は 4 倍の補間で 192 kHz の刻みにする。

use crate::cable::Cable;
use fc85_board::analog::{Analog, Feedback, Inputs, TICKS_PER_SAMPLE};
use std::sync::OnceLock;

/// 補間の片側の標本の数。出る音はこの数だけ遅れる（0.17 ms）。
const HALF: usize = 8;
const N: usize = 2 * HALF;
const UP: usize = TICKS_PER_SAMPLE as usize;

/// 4 倍の補間の係数（窓は Blackman、遮断は 24 kHz）。
fn taps() -> &'static [[f64; N]; UP] {
    static T: OnceLock<[[f64; N]; UP]> = OnceLock::new();
    T.get_or_init(|| {
        let mut t = [[0.0; N]; UP];
        for (p, row) in t.iter_mut().enumerate() {
            // 刻みの時刻：標本 HALF−1 の後、(p＋½)÷4
            let at = (HALF - 1) as f64 + (p as f64 + 0.5) / UP as f64;
            for (k, c) in row.iter_mut().enumerate() {
                let x = k as f64 - at;
                let w = std::f64::consts::PI * x / HALF as f64;
                let win = 0.42 + 0.5 * w.cos() + 0.08 * (2.0 * w).cos();
                let px = std::f64::consts::PI * x;
                *c = px.sin() / px * win;
            }
            let sum: f64 = row.iter().sum();
            for c in row.iter_mut() {
                *c /= sum;
            }
        }
        t
    })
}

/// 1 台の LINE OUT。
pub struct LineOut {
    analog: Analog,
    hist: [[f64; 2]; N],
    pos: usize,
}

impl Default for LineOut {
    fn default() -> Self {
        Self {
            analog: Analog::new(),
            hist: [[0.0; 2]; N],
            pos: 0,
        }
    }
}

impl LineOut {
    /// 標本（L、R）をその場で置き換える。`fb` は帰還のつなぎ、`cable` は AUDIO IN に挿した VIDEO OUT。
    pub fn run(&mut self, fb: Option<Feedback>, mut cable: Option<&mut Cable>, s: &mut [[i16; 2]]) {
        self.analog.set_feedback(fb);
        let t = taps();
        for v in s {
            self.hist[self.pos] = v.map(f64::from);
            self.pos = (self.pos + 1) % N;
            for row in t {
                let mut x = [0.0; 2];
                for (k, c) in row.iter().enumerate() {
                    let h = self.hist[(self.pos + k) % N];
                    x[0] += c * h[0];
                    x[1] += c * h[1];
                }
                // 板の和は SIG の和の 1/4（DR-054）。段の入力の単位は、その 2 倍の Q16
                let inp = Inputs {
                    doc: x.map(|x| x * (4.0 * 2.0 * 65536.0)),
                    line: cable.as_mut().map(|c| [c.volts(); 2]),
                    ..Inputs::default()
                };
                if let Some((l, r)) = self.analog.tick(&inp) {
                    *v = [l, r];
                }
            }
        }
    }
}
