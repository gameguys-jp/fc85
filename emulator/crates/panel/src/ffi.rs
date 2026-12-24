//! C の口（hardware/fpga/pcie_win/fc85panel.h）。

use crate::{LINE_BYTES, PIC_H, Panel, REGS};
use fc85_board::video::{RASTER_H, RASTER_W};
use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};

#[unsafe(no_mangle)]
pub extern "C" fn panel_new() -> *mut Panel {
    Box::into_raw(Box::new(Panel::new()))
}

/// # Safety
/// p は `panel_new` が返したもの（か NULL）で、この後は使わない。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_free(p: *mut Panel) {
    if !p.is_null() {
        // SAFETY: 上の約束
        drop(unsafe { Box::from_raw(p) });
    }
}

/// 今の register の値を書く。
///
/// # Safety
/// p は生きている `panel_new` の答え。regs は `REGS` 語。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_regs(p: *mut Panel, regs: *mut u32) {
    // SAFETY: 上の約束
    unsafe {
        let v = (*p).regs();
        std::ptr::copy_nonoverlapping(v.as_ptr(), regs, REGS);
    }
}

/// ベンドの要求（JSON）を処理して答えを返し、register の値を書く。ベンドの要求でなければ NULL。
///
/// # Safety
/// p は生きている `panel_new` の答え。request は 0 で終わる文字列。regs は `REGS` 語。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_call(
    p: *mut Panel,
    request: *const c_char,
    at: f64,
    regs: *mut u32,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 上の約束
        let (p, r) = unsafe { (&mut *p, CStr::from_ptr(request)) };
        let out = p.call(r.to_str().ok()?, at)?;
        let v = p.regs();
        // SAFETY: 上の約束
        unsafe { std::ptr::copy_nonoverlapping(v.as_ptr(), regs, REGS) };
        Some(CString::new(out).ok()?.into_raw())
    }))
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// s は `panel_call` が返したもの（か NULL）。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_free_string(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: 上の約束
        drop(unsafe { CString::from_raw(s) });
    }
}

/// 板の音 n 標本（L、R の組）を、時刻 t の設定で LINE OUT の音に置き換える。raw は今の絵の記録、key はその番号。
///
/// # Safety
/// p は生きている `panel_new` の答え。s は n 組（2n 語）。raw は 192 ラインの記録（256 byte ずつ）か NULL。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_sound(
    p: *mut Panel,
    t: f64,
    s: *mut [i16; 2],
    n: usize,
    raw: *const u8,
    key: u64,
) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 上の約束
        let (p, s) = unsafe { (&mut *p, std::slice::from_raw_parts_mut(s, n)) };
        let pic = (!raw.is_null()).then(|| {
            // SAFETY: 上の約束
            let raw = unsafe { std::slice::from_raw_parts(raw, LINE_BYTES * PIC_H) };
            (raw, key)
        });
        p.sound(t, s, pic);
    }));
}

/// 時刻 t の絵（342×262、0RGB）を out に書く。板の絵のままでよければ何も書かず 0 を返す。
///
/// # Safety
/// p は生きている `panel_new` の答え。raw は 192 ラインの記録（256 byte ずつ）、sound は n 個（n が 0 なら NULL でよい）、
/// out は 342×262 語。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_picture(
    p: *mut Panel,
    raw: *const u8,
    t: f64,
    rate: f64,
    sound: *const i16,
    n: usize,
    out: *mut u32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 上の約束
        let (p, raw) = unsafe { (&mut *p, std::slice::from_raw_parts(raw, LINE_BYTES * PIC_H)) };
        if p.plain(t) {
            return 0;
        }
        let sound = if n == 0 || sound.is_null() {
            &[]
        } else {
            // SAFETY: 上の約束
            unsafe { std::slice::from_raw_parts(sound, n) }
        };
        let pic = p.picture(raw, t, rate, sound);
        // SAFETY: 上の約束
        unsafe { std::ptr::copy_nonoverlapping(pic.as_ptr(), out, RASTER_W * RASTER_H) };
        1
    }))
    .unwrap_or(0)
}
