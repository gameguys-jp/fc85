//! 映像入力基板（拡張、port 8。仕様書 §10、DR-209）の模型。入力の輝度を 128×96、8 bit で Capture RAM に
//! 取り込み、Data Fabric の port 8 に読ませる。
//!
//! - 前段（`parts/clock-video-1985.md` §7.4 の構成案）：75 Ω の終端、バックポーチのクランプ、約 1.2 MHz の
//!   LPF（2 次のバターワース [P]）、利得 2 のバッファ、TDC1048（8 bit）。符号はブランキング（0 IRE）が 8、
//!   100 IRE が 248（1 IRE が 2.4）で、0〜255 で飽和する [P]。8 をはかせたので、16 階調の灰色 n（n/15 の白）の
//!   上位 4 bit は n に戻る。
//! - 標本化は 21.47727 MHz÷8（2.6847 MHz。出力の 2 ドットに 1 回）。分周器は H 同期の前縁ごとにそろえる
//!   （§7.4 の 2 の一つ目の案）。前縁から HPOS×8 クロックの後に最初の標本を取り、続けて 128 個。
//! - V 同期の始まりから数えて VPOS ライン目から、1 ライン置きに 96 ライン。RUN を立ててから最初の V 同期の
//!   フィールドを取り込み、そこから RATE（1・2・4・8）フィールドに 1 回取り込む。
//! - Capture RAM は 32 KiB×2 面（HM6264×8。DR-031）。基板は片方に書き、取り込んだフィールドの次の V 同期で
//!   1 枚を終える。そのとき DONE が 0（読む側が前の 1 枚を返した）なら面を入れ替えて DONE を立て、1 なら
//!   入れ替えずに LOST を立てる（次の 1 枚は同じ面に上書き）。port 8 は読む側の面を byte の番地の下位 15 bit
//!   で読む。PACK は 2 つの標本の上位 4 bit を 1 byte にする（1 ラインが 64 byte）。先の標本を下位ニブルに
//!   置く：ACRTC の語は下位のニブルから左に出るので、偶数番地の byte を語の下位、奇数番地を上位に運べば、
//!   VRAM で標本の順に並ぶ（DR-209）。
//! - 割込みの線は拡張の口にないので、68000 は STATUS を読んで待つ [P]。PORT_RESET の bit 8 は何もしない [P]。
//!
//! 入力：`Source::Loop` は本体の VIDEO OUT を、ケーブルで VIDEO IN に戻したもの（§11 の Composite feedback）。
//! 本体の出力を画面の配列（`Video::frame`、$0RGB）から組み立て直す：輝度と色差は NTSC の行列、色副搬送波は
//! 21.47727 MHz÷6 で、ドットとの位相は 0 にする（位相は決めていない。DR-141）[P][V]。同期は本体の出力から
//! 取るので、標本化の位相は毎回同じ。ケーブルの間に置いた機器の利得と直流（`Cable`）を掛けられる（機械の外。
//! 既定は 1 と 0）。模型は、取り込んだフィールドの 96 ラインを、次のフィールドの頭（終える時刻）で画面の
//! 配列からまとめて作る。書いている面は port 8 から見えないので、68000 から見た結果は回路と同じ。
//! 外の映像（カメラなど）はまだない。

use fc85_core::time::{Time, UNITS_PER_SECOND};
use serde::{Deserialize, Serialize};

/// 1 面の大きさ（HM6264×4）。
pub const BANK_BYTES: usize = 0x8000;
/// 1 ラインの標本の数と、1 枚のライン数。
pub const SAMPLES: usize = 128;
pub const LINES: usize = 96;
/// 画面の配列の 1 ラインのドット数（`video::RASTER_W`）。
const DOTS: usize = crate::video::RASTER_W;

pub const CTRL_RUN: u16 = 0x0001;
pub const CTRL_RATE: u16 = 0x0006;
pub const CTRL_PACK: u16 = 0x0008;
pub const CTRL_ONE: u16 = 0x0010;
pub const ST_DONE: u16 = 0x0001;
pub const ST_LOST: u16 = 0x0002;
pub const ST_BUSY: u16 = 0x0004;
pub const ST_SIGNAL: u16 = 0x0008;
pub const ST_BANK: u16 = 0x0010;
/// 電源投入の HPOS・VPOS：本体の出力の表示の範囲（256×192、ドット 64・ライン 43 から）に合わせる。
pub const HPOS_RESET: u8 = 32;
pub const VPOS_RESET: u8 = 43;

/// ブランキングの符号と、1 IRE の符号。
const BLANK_CODE: f64 = 8.0;
const CODE_PER_IRE: f64 = 2.4;
/// 1.2 MHz の 2 次のバターワース（21.47727 MHz の双一次変換）。値は計算で出した定数（環境で変わらない
/// ように関数で計算しない）。色副搬送波（3.58 MHz）で約 −20.5 dB。
const LPF_B0: f64 = 0.024_530_632_689_077_427;
const LPF_A1: f64 = -1.510_668_302_100_975_2;
const LPF_A2: f64 = 0.608_790_832_857_285_2;
/// 色副搬送波の 1 クロック（60°）ごとの sin と cos。
const SIN6: [f64; 6] = [0.0, R3, R3, 0.0, -R3, -R3];
const COS6: [f64; 6] = [1.0, 0.5, -0.5, -1.0, -0.5, 0.5];
const R3: f64 = 0.866_025_403_784_438_6;

/// VIDEO IN につないだもの。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Source {
    /// 何もつないでいない（同期がないので取り込まない）。
    #[default]
    None,
    /// 本体の VIDEO OUT を戻したケーブル。
    Loop(Cable),
}

/// ケーブルの間の機器：出力 ＝ 入力×`gain_q8`/256 ＋ `offset_dire`/10 IRE。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Cable {
    pub gain_q8: u16,
    pub offset_dire: i16,
}

impl Default for Cable {
    fn default() -> Self {
        Self {
            gain_q8: 256,
            offset_dire: 0,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Capture {
    /// Capture RAM の 2 面。
    pub banks: [Vec<u8>; 2],
    /// port 8 が読む面。基板は他方に書く。
    pub read_bank: u8,
    pub ctrl: u16,
    pub hpos: u8,
    pub vpos: u8,
    pub done: bool,
    pub lost: bool,
    /// 終えた枚数（8 bit で回る）。
    pub frame: u8,
    /// 今のフィールドを取り込んでいるか。
    pub busy: bool,
    /// RATE の数え（RUN が 0 の間は 0）。
    phase: u8,
    /// 最後の V 同期の時刻。
    last_vsync: Option<Time>,
    /// VIDEO IN につないだもの（機械の外）。
    pub source: Source,
    /// 最後に見た本体のフィールドの数（`Video::frames`）。
    pub seen_frames: u64,
}

impl Default for Capture {
    fn default() -> Self {
        Self::new()
    }
}

impl Capture {
    pub fn new() -> Self {
        let p = power_on_pattern();
        Self {
            banks: [p[..BANK_BYTES].to_vec(), p[BANK_BYTES..].to_vec()],
            read_bank: 0,
            ctrl: 0,
            hpos: HPOS_RESET,
            vpos: VPOS_RESET,
            done: false,
            lost: false,
            frame: 0,
            busy: false,
            phase: 0,
            last_vsync: None,
            source: Source::None,
            seen_frames: 0,
        }
    }

    /// port 8 の読出し（byte の番地）。
    pub fn read_port(&self, addr: u16) -> u8 {
        self.banks[usize::from(self.read_bank)][usize::from(addr) & (BANK_BYTES - 1)]
    }

    /// 68000 の読出し（窓の 0x20〜0x28。`now` は SIGNAL のため）。表にない番地は `None`。
    pub fn read_reg(&self, off: u32, now: Time) -> Option<u16> {
        Some(match off {
            0x20 => self.ctrl,
            0x22 => self.status(now),
            0x24 => u16::from(self.hpos),
            0x26 => u16::from(self.vpos),
            0x28 => u16::from(self.frame),
            _ => return None,
        })
    }

    pub fn status(&self, now: Time) -> u16 {
        // 同期がある：最後の V 同期から 2 フィールド（約 33 ms）の内
        let signal = self
            .last_vsync
            .is_some_and(|t| now.saturating_sub(t) < UNITS_PER_SECOND / 30);
        u16::from(self.done)
            | u16::from(self.lost) << 1
            | u16::from(self.busy) << 2
            | u16::from(signal) << 3
            | u16::from(self.read_bank) << 4
    }

    /// 68000 の書込み。表にない番地は false。
    pub fn write_reg(&mut self, off: u32, v: u16) -> bool {
        match off {
            0x20 => {
                let v = v & (CTRL_RUN | CTRL_RATE | CTRL_PACK | CTRL_ONE);
                if v & CTRL_RUN == 0 {
                    // 止めると、取り込み中のフィールドは捨てる
                    self.busy = false;
                    self.phase = 0;
                }
                self.ctrl = v;
            }
            0x22 => {
                if v & ST_DONE != 0 {
                    self.done = false;
                }
                if v & ST_LOST != 0 {
                    self.lost = false;
                }
            }
            0x24 => self.hpos = v as u8,
            0x26 => self.vpos = v as u8,
            0x28 => {}
            _ => return false,
        }
        true
    }

    /// 入力の V 同期（時刻 `t`）。`frame` は終わったフィールドの画面の配列（$0RGB）。
    pub fn vsync(&mut self, frame: &[u16], t: Time) {
        self.last_vsync = Some(t);
        if self.busy {
            self.busy = false;
            let w = 1 - usize::from(self.read_bank);
            self.fill(w, frame);
            if self.done {
                self.lost = true;
            } else {
                self.read_bank = w as u8;
                self.done = true;
            }
            self.frame = self.frame.wrapping_add(1);
            if self.ctrl & CTRL_ONE != 0 {
                self.ctrl &= !CTRL_RUN;
                self.phase = 0;
            }
        }
        if self.ctrl & CTRL_RUN != 0 {
            let n = 1u8 << ((self.ctrl & CTRL_RATE) >> 1);
            self.busy = self.phase == 0;
            self.phase = (self.phase + 1) % n;
        }
    }

    /// 面 `w` に 1 枚を書く。
    fn fill(&mut self, w: usize, frame: &[u16]) {
        let Source::Loop(cable) = self.source else {
            return;
        };
        let pack = self.ctrl & CTRL_PACK != 0;
        let mut codes = [0u8; SAMPLES];
        for j in 0..LINES {
            let r = usize::from(self.vpos) + 2 * j;
            let row = frame.get(r * DOTS..(r + 1) * DOTS);
            line_codes(row, self.hpos, cable, &mut codes);
            let bank = &mut self.banks[w];
            if pack {
                for k in 0..SAMPLES / 2 {
                    bank[j * SAMPLES / 2 + k] = (codes[2 * k + 1] & 0xF0) | codes[2 * k] >> 4;
                }
            } else {
                bank[j * SAMPLES..(j + 1) * SAMPLES].copy_from_slice(&codes);
            }
        }
    }
}

/// 1 ラインの 128 個の符号。`row` は画面の配列の 1 ライン（ないラインはブランキング）。
fn line_codes(row: Option<&[u16]>, hpos: u8, cable: Cable, out: &mut [u8; SAMPLES]) {
    let gain = f64::from(cable.gain_q8) / 256.0;
    let offset = f64::from(cable.offset_dire) / 10.0;
    // ドットの輝度と色差（IRE）。RGB の各 4 bit を 0〜100 IRE とする
    let yuv = |d: usize| -> (f64, f64, f64) {
        let Some(c) = row.and_then(|r| r.get(d)) else {
            return (0.0, 0.0, 0.0);
        };
        let ire = |n: u16| f64::from(n & 15) * (100.0 / 15.0);
        let (r, g, b) = (ire(c >> 8), ire(c >> 4), ire(*c));
        let y = 0.299 * r + 0.587 * g + 0.114 * b;
        (y, 0.492 * (b - y), 0.877 * (r - y))
    };
    let signal = |c: usize| -> f64 {
        let (y, u, v) = yuv(c / 4);
        gain * (y + u * SIN6[c % 6] + v * COS6[c % 6]) + offset
    };
    let first = 8 * usize::from(hpos);
    // クランプの後、最初の標本の 16 ドット前から LPF を回す（初めは定常）
    let start = first.saturating_sub(64);
    let x0 = gain * yuv(start / 4).0 + offset;
    let (mut s1, mut s2) = ((1.0 - LPF_B0) * x0, (LPF_B0 - LPF_A2) * x0);
    let mut k = 0;
    let mut c = start;
    while k < SAMPLES {
        let x = signal(c);
        // 直接形 II の転置
        let y = LPF_B0 * x + s1;
        s1 = 2.0 * LPF_B0 * x - LPF_A1 * y + s2;
        s2 = LPF_B0 * x - LPF_A2 * y;
        if c == first + 8 * k {
            out[k] = (BLANK_CODE + CODE_PER_IRE * y).round().clamp(0.0, 255.0) as u8;
            k += 1;
        }
        c += 1;
    }
}

/// 電源投入の SRAM の中身（資料にないので決まった擬似乱数の模様 [P][V]。Temporal RAM とは別の種）。
fn power_on_pattern() -> Vec<u8> {
    let mut x: u16 = 0x0858;
    (0..2 * BANK_BYTES)
        .map(|_| {
            let b = x & 1;
            x >>= 1;
            if b != 0 {
                x ^= 0xB400;
            }
            x as u8
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn flat(rgb: u16) -> Vec<u16> {
        vec![rgb; DOTS * crate::video::RASTER_H]
    }

    #[test]
    fn grey_levels_come_back_as_the_same_nibble() {
        for n in 0..16u16 {
            let f = flat(n << 8 | n << 4 | n);
            let mut out = [0; SAMPLES];
            line_codes(Some(&f[..DOTS]), HPOS_RESET, Cable::default(), &mut out);
            assert!(
                out.iter().all(|&c| c >> 4 == n as u8),
                "{n}: {:?}",
                &out[..4]
            );
        }
    }

    #[test]
    fn the_lpf_steady_state_is_the_input() {
        // 直流の利得 1：(b0+b1+b2)/(1+a1+a2)
        let g = 4.0 * LPF_B0 / (1.0 + LPF_A1 + LPF_A2);
        assert!((g - 1.0).abs() < 1e-12, "{g}");
    }
}
