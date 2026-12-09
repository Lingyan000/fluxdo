//! 语法高亮的 C ABI 导出层（底层实现位于独立 crate `fluxdo_highlight`）。
//!
//! 内存约定：[`fluxdo_highlight_code`] 分配的 `u32` 缓冲区须由宿主在读取后调用
//! [`fluxdo_highlight_free`] 归还。

use std::ffi::c_int;
use std::panic::catch_unwind;
use std::ptr;
use std::slice;

/// 预热语法高亮核心（加载预编译语法集与 scope 匹配器）。重复调用无副作用。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_highlight_warmup() {
    let _ = catch_unwind(fluxdo_highlight::warm_up);
}

/// 对 UTF-8 源码执行语法高亮，输出扁平 UTF-16 偏移三元组，同时可选返回实际命中的
/// 静态 UTF-8 语言显示名（`lang_out_ptr` 指向静态只读内存，宿主**不得**释放）。
///
/// 返回值：`0` 成功，`-1` 参数或编码非法，`-2` 内部 panic。
///
/// # Safety
/// - `out_ptr` 与 `out_len` 必须是非空可写指针；
/// - `lang_out_ptr` 与 `lang_out_len` 若非空则必须为有效可写指针；
/// - `code_len > 0` / `lang_len > 0` 时对应输入指针必须指向有效内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_highlight_code_ex(
    code_ptr: *const u8,
    code_len: usize,
    lang_ptr: *const u8,
    lang_len: usize,
    out_ptr: *mut *mut u32,
    out_len: *mut usize,
    lang_out_ptr: *mut *const u8,
    lang_out_len: *mut usize,
) -> c_int {
    if out_ptr.is_null() || out_len.is_null() {
        return -1;
    }
    unsafe {
        *out_ptr = ptr::null_mut();
        *out_len = 0;
        if !lang_out_ptr.is_null() {
            *lang_out_ptr = ptr::null();
        }
        if !lang_out_len.is_null() {
            *lang_out_len = 0;
        }
    }
    if code_len == 0 {
        return 0;
    }
    if code_ptr.is_null() {
        return -1;
    }

    let result = catch_unwind(|| {
        let code_bytes = unsafe { slice::from_raw_parts(code_ptr, code_len) };
        let Ok(code) = std::str::from_utf8(code_bytes) else {
            return Err(-1);
        };
        let lang = if lang_ptr.is_null() || lang_len == 0 {
            None
        } else {
            let lang_bytes = unsafe { slice::from_raw_parts(lang_ptr, lang_len) };
            match std::str::from_utf8(lang_bytes) {
                Ok(s) => Some(s),
                Err(_) => return Err(-1),
            }
        };

        let output = fluxdo_highlight::highlight_with_language(code, lang);
        let (raw, len) = if output.spans.is_empty() {
            (ptr::null_mut(), 0usize)
        } else {
            let boxed = output.spans.into_boxed_slice();
            let len = boxed.len();
            (Box::into_raw(boxed) as *mut u32, len)
        };
        Ok((raw, len, output.language))
    });

    match result {
        Ok(Ok((raw, len, resolved_lang))) => {
            unsafe {
                *out_ptr = raw;
                *out_len = len;
                if let Some(name) = resolved_lang {
                    if !lang_out_ptr.is_null() {
                        *lang_out_ptr = name.as_ptr();
                    }
                    if !lang_out_len.is_null() {
                        *lang_out_len = name.len();
                    }
                }
            }
            0
        }
        Ok(Err(code)) => code,
        Err(_) => -2,
    }
}

/// 对 UTF-8 源码执行语法高亮，输出扁平 UTF-16 偏移三元组
/// `[utf16_start, utf16_len, slot_id, ...]`。
///
/// 返回值：`0` 成功，`-1` 参数或编码非法，`-2` 内部 panic。
/// 成功且结果为空时 `*out_ptr = NULL`、`*out_len = 0`，此时无需调用 free。
///
/// # Safety
/// - `out_ptr` 与 `out_len` 必须是非空可写指针；
/// - `code_len > 0` 时 `code_ptr` 必须指向至少 `code_len` 字节的有效内存；
/// - `lang_len > 0` 时 `lang_ptr` 必须指向至少 `lang_len` 字节的有效内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_highlight_code(
    code_ptr: *const u8,
    code_len: usize,
    lang_ptr: *const u8,
    lang_len: usize,
    out_ptr: *mut *mut u32,
    out_len: *mut usize,
) -> c_int {
    unsafe {
        fluxdo_highlight_code_ex(
            code_ptr,
            code_len,
            lang_ptr,
            lang_len,
            out_ptr,
            out_len,
            ptr::null_mut(),
            ptr::null_mut(),
        )
    }
}

/// 释放 [`fluxdo_highlight_code`] 返回的 `u32` 缓冲区。
///
/// # Safety
/// `ptr` 与 `len` 必须是同一次 [`fluxdo_highlight_code`] 调用返回且尚未释放的配对值。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_highlight_free(ptr: *mut u32, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    let _ = catch_unwind(|| unsafe {
        let slice_ptr = ptr::slice_from_raw_parts_mut(ptr, len);
        drop(Box::from_raw(slice_ptr));
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ffi_roundtrip_highlights_and_frees_cleanly() {
        fluxdo_highlight_warmup();
        let code = "const x = 42; // 注释";
        let lang = "js";
        let mut out_ptr: *mut u32 = ptr::null_mut();
        let mut out_len: usize = 0;

        let rc = unsafe {
            fluxdo_highlight_code(
                code.as_ptr(),
                code.len(),
                lang.as_ptr(),
                lang.len(),
                &mut out_ptr,
                &mut out_len,
            )
        };
        assert_eq!(rc, 0);
        assert!(!out_ptr.is_null());
        assert!(out_len > 0 && out_len % 3 == 0);

        let data = unsafe { slice::from_raw_parts(out_ptr, out_len) };
        let total_u16 = code.encode_utf16().count() as u32;
        for triplet in data.chunks_exact(3) {
            assert!(triplet[0] + triplet[1] <= total_u16);
        }

        unsafe { fluxdo_highlight_free(out_ptr, out_len) };
    }

    #[test]
    fn ffi_handles_empty_and_invalid_inputs() {
        let mut out_ptr: *mut u32 = ptr::null_mut();
        let mut out_len: usize = 99;

        let rc = unsafe {
            fluxdo_highlight_code(ptr::null(), 0, ptr::null(), 0, &mut out_ptr, &mut out_len)
        };
        assert_eq!(rc, 0);
        assert!(out_ptr.is_null());
        assert_eq!(out_len, 0);

        let bad = [0xffu8, 0xfeu8];
        let rc = unsafe {
            fluxdo_highlight_code(
                bad.as_ptr(),
                bad.len(),
                ptr::null(),
                0,
                &mut out_ptr,
                &mut out_len,
            )
        };
        assert_eq!(rc, -1);
        assert!(out_ptr.is_null());
        assert_eq!(out_len, 0);

        unsafe { fluxdo_highlight_free(ptr::null_mut(), 0) };
    }
}
