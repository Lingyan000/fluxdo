//! 复杂静态 SVG 后台光栅化的 C ABI 导出层（底层实现位于独立 crate `fluxdo_svg`）。
//!
//! 内存约定：[`fluxdo_svg_render_rgba`] 在返回 [`SVG_RENDER_OK`] 时分配的 `u8` 像素缓冲，
//! 须由宿主读取后调用 [`fluxdo_svg_buffer_free`] 归还。

use std::ffi::c_int;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use std::slice;

use fluxdo_svg::{SvgRenderError, render_svg_to_rgba};

/// 渲染成功。
pub const SVG_RENDER_OK: c_int = 0;
/// 参数非法或输入为空/超限。
pub const SVG_RENDER_ERR_INVALID_ARGS: c_int = -1;
/// 检测到 `resvg` 不支持的特性（如 `<foreignObject>`），宿主应回退。
pub const SVG_RENDER_ERR_UNSUPPORTED: c_int = -2;
/// SVG 解析或光栅化失败。
pub const SVG_RENDER_ERR_PARSE_OR_RENDER: c_int = -3;
/// FFI 边界捕获到 panic。
pub const SVG_RENDER_ERR_PANIC: c_int = -99;

/// FFI 入口：同步光栅化 SVG 字节为 premultiplied RGBA8888 缓冲。
///
/// 返回值：`0` 成功，`-1` 参数非法，`-2` 不支持特性（应回退），`-3` 解析/渲染失败，`-99` panic。
/// 调用方在收到 [`SVG_RENDER_OK`] 后，必须调用 [`fluxdo_svg_buffer_free`] 释放 `*out_buf`。
///
/// # Safety
/// - `out_buf`、`out_len`、`out_width`、`out_height` 必须是非空可写指针；
/// - `out_intrinsic_width`、`out_intrinsic_height` 若非空则必须为有效可写指针；
/// - `svg_len > 0` 时 `svg_ptr` 必须指向至少 `svg_len` 字节的有效只读内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_svg_render_rgba(
    svg_ptr: *const u8,
    svg_len: usize,
    max_width: u32,
    max_height: u32,
    out_buf: *mut *mut u8,
    out_len: *mut usize,
    out_width: *mut u32,
    out_height: *mut u32,
    out_intrinsic_width: *mut f32,
    out_intrinsic_height: *mut f32,
) -> c_int {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if out_buf.is_null()
            || out_len.is_null()
            || out_width.is_null()
            || out_height.is_null()
        {
            return SVG_RENDER_ERR_INVALID_ARGS;
        }

        // 先清零输出指针，防止失败路径留下未初始化内存。
        unsafe {
            *out_buf = ptr::null_mut();
            *out_len = 0;
            *out_width = 0;
            *out_height = 0;
            if !out_intrinsic_width.is_null() {
                *out_intrinsic_width = 0.0;
            }
            if !out_intrinsic_height.is_null() {
                *out_intrinsic_height = 0.0;
            }
        }

        if svg_ptr.is_null() || svg_len == 0 {
            return SVG_RENDER_ERR_INVALID_ARGS;
        }

        // SAFETY: 调用方保证 svg_ptr 指向至少 svg_len 字节的有效只读内存。
        let svg_bytes = unsafe { slice::from_raw_parts(svg_ptr, svg_len) };

        match render_svg_to_rgba(svg_bytes, max_width, max_height) {
            Ok(rendered) => {
                let boxed = rendered.pixels.into_boxed_slice();
                let len = boxed.len();
                let raw = Box::into_raw(boxed) as *mut u8;
                // SAFETY: 上文已校验输出指针非空。
                unsafe {
                    *out_buf = raw;
                    *out_len = len;
                    *out_width = rendered.width;
                    *out_height = rendered.height;
                    if !out_intrinsic_width.is_null() {
                        *out_intrinsic_width = rendered.intrinsic_width;
                    }
                    if !out_intrinsic_height.is_null() {
                        *out_intrinsic_height = rendered.intrinsic_height;
                    }
                }
                SVG_RENDER_OK
            }
            Err(SvgRenderError::InvalidArgs) => SVG_RENDER_ERR_INVALID_ARGS,
            Err(SvgRenderError::Unsupported) => SVG_RENDER_ERR_UNSUPPORTED,
            Err(SvgRenderError::ParseOrRender) => SVG_RENDER_ERR_PARSE_OR_RENDER,
        }
    }));

    result.unwrap_or(SVG_RENDER_ERR_PANIC)
}

/// FFI 入口：释放由 [`fluxdo_svg_render_rgba`] 分配的像素缓冲区。
///
/// # Safety
/// `ptr` 与 `len` 必须是同一次 [`fluxdo_svg_render_rgba`] 成功调用返回且尚未释放的配对值。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_svg_buffer_free(ptr: *mut u8, len: usize) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if ptr.is_null() || len == 0 {
            return;
        }
        // SAFETY: ptr 与 len 必须成对来自 fluxdo_svg_render_rgba 的 Box::into_raw。
        unsafe {
            drop(Box::from_raw(ptr::slice_from_raw_parts_mut(ptr, len)));
        }
    }));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ffi_roundtrip_and_buffer_free() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="#0000ff"/></svg>"##;
        let mut buf: *mut u8 = ptr::null_mut();
        let mut len: usize = 0;
        let mut w: u32 = 0;
        let mut h: u32 = 0;
        let mut iw: f32 = 0.0;
        let mut ih: f32 = 0.0;
        let code = unsafe {
            fluxdo_svg_render_rgba(
                svg.as_ptr(),
                svg.len(),
                20,
                20,
                &mut buf,
                &mut len,
                &mut w,
                &mut h,
                &mut iw,
                &mut ih,
            )
        };
        assert_eq!(code, SVG_RENDER_OK);
        assert!(!buf.is_null());
        assert_eq!(w, 20);
        assert_eq!(h, 20);
        assert_eq!(len, (20 * 20 * 4) as usize);
        assert!((iw - 10.0).abs() < 0.01);
        assert!((ih - 10.0).abs() < 0.01);
        let pixels = unsafe { slice::from_raw_parts(buf, len) };
        assert_eq!(&pixels[0..4], &[0, 0, 255, 255]);
        unsafe { fluxdo_svg_buffer_free(buf, len) };
    }

    #[test]
    fn ffi_handles_null_and_unsupported_safely() {
        let mut buf: *mut u8 = ptr::null_mut();
        let mut len: usize = 99;
        let mut w: u32 = 99;
        let mut h: u32 = 99;
        let code = unsafe {
            fluxdo_svg_render_rgba(
                ptr::null(),
                0,
                20,
                20,
                &mut buf,
                &mut len,
                &mut w,
                &mut h,
                ptr::null_mut(),
                ptr::null_mut(),
            )
        };
        assert_eq!(code, SVG_RENDER_ERR_INVALID_ARGS);
        assert!(buf.is_null());
        assert_eq!(len, 0);
        assert_eq!(w, 0);
        assert_eq!(h, 0);

        let foreign = br##"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><foreignObject width="20" height="20"/></svg>"##;
        let code2 = unsafe {
            fluxdo_svg_render_rgba(
                foreign.as_ptr(),
                foreign.len(),
                20,
                20,
                &mut buf,
                &mut len,
                &mut w,
                &mut h,
                ptr::null_mut(),
                ptr::null_mut(),
            )
        };
        assert_eq!(code2, SVG_RENDER_ERR_UNSUPPORTED);
        unsafe { fluxdo_svg_buffer_free(ptr::null_mut(), 0) };
    }
}
