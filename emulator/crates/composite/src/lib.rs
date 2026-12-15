//! fc85 の画面を、CompositeSim（別のリポジトリ gameguys-jp/CompositeSim、MIT）のコンポジットの鎖に通す（DR-141）。
//!
//! 鎖は、映像の出力段の DAC（RGB 各 4 bit）→ エンコーダ（BA7230LS の代わりに CompositeSim の Ref-3 の回路）→
//! 伝送路 → 家庭用テレビ。回路はバンドル（CompositeSim の Python で書き出す係数と表）に焼き込まれ、同期の
//! タイミングと映像のクロックは工場出荷の値（ACRTC の案B：1 ライン 342 ドット、HSYNC 26 ドット、262 ライン、
//! VSYNC 3 ライン）だけを表す。それ以外（ソフトが ACRTC のタイミングを変えた、映像のクロックのベンド）は、
//! board 層の簡単なテレビの模型（`fc85_board::tv`、DR-078）に戻す。
//!
//! - 渡すのは `Video::frame`（ラインの頭からのドット × VSYNC の始まりからのラスタ、`$0RGB`）。パレットは
//!   ラインの途中でも変わるので、パレットの番号ではなく DAC のコード（r | g<<4 | b<<8）の並びで渡す。
//! - 機能 `gpu` で、CompositeSim の本番のランタイム（Rust + wgpu）を使う（`Composite`）。WebAssembly の版には
//!   入れない。

use fc85_board::console::System;
use fc85_board::tv::Tv;
use fc85_board::video::{RASTER_H, RASTER_W};

#[cfg(feature = "gpu")]
mod gpu;
#[cfg(feature = "gpu")]
pub use gpu::Composite;

#[cfg(test)]
mod tests;

/// 鎖の映像チップの出力の大きさ（横のドット、ライン、DAC のビット数）。
pub const PIXEL_SIZE: (u32, u32, u32) = (RASTER_W as u32, RASTER_H as u32, 4);

/// バンドルに焼き込むタイミング（`Hd63484::frame` の 1 ラインの 2CLK、HSYNC の幅、ラスタの数、VSYNC の幅）。
pub const TIMING: (u16, u16, u16, u16) = (342, 26, 262, 3);

/// `$0RGB` を DAC のコード r | g<<4 | b<<8 にする。
pub fn code(c: u16) -> u16 {
    ((c >> 8) & 0x0F) | (c & 0xF0) | ((c & 0x0F) << 8)
}

/// 画面の配列（`$0RGB`）を、鎖に渡す DAC のコードの並び（u16 の little endian）にする。
pub fn codes(frame: &[u16], out: &mut Vec<u8>) {
    out.clear();
    out.extend(frame.iter().flat_map(|&c| code(c).to_le_bytes()));
}

/// 鎖が表せる信号か：工場出荷のクロック（テレビの模型で同期と色がずれない）で、ACRTC のタイミングが
/// バンドルに焼き込んだ値。音を RGB に混ぜている（`amix`、DR-226）間と、色副搬送波か映像のクロックを音で
/// 動かしている（`vco sc`・`vco video`、DR-227・DR-228）間は、鎖の入力（DAC のコードと一定の副搬送波と
/// 同期）に表せないのでテレビの模型に戻す。
pub fn applies(sys: &System, tv: &Tv) -> bool {
    let f = sys.ports.acrtc.acrtc.frame();
    (f.line, f.hsync, f.rasters, f.vsync) == TIMING
        && tv.status(sys).normal()
        && sys.rgb_mix().is_none()
        && sys.sc_vco().is_none()
        && sys.video_vco().is_none()
}

/// 鎖の表示（RGBA8、R が下位の byte）を 0RGB にする。
pub fn xrgb(p: u32) -> u32 {
    ((p & 0xFF) << 16) | (p & 0xFF00) | ((p >> 16) & 0xFF)
}
