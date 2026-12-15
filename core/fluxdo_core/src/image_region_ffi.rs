//! 长图局部解码。输入输出缓冲由调用方持有，不跨调用保留指针。
use fluxdo_image_region::{Region, decode};
use std::{panic::catch_unwind, slice};

/// 成功时写满预乘 RGBA8888，失败时保留查看器预览。
///
/// # Safety
/// `data` 和 `pixels` 分别指向至少 `len` 字节可读、`capacity` 字节可写的互不重叠缓冲。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_image_decode_region(
    data: *const u8,
    len: usize,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    step: u32,
    pixels: *mut u8,
    capacity: usize,
) -> i32 {
    if data.is_null() || pixels.is_null() || len == 0 || len > 64 << 20 || capacity > 16 << 20 {
        return 0;
    }
    let region = Region {
        x: x as usize,
        y: y as usize,
        width: width as usize,
        height: height as usize,
        step: step as usize,
    };
    catch_unwind(|| {
        // SAFETY: 指针、长度已检查，缓冲有效期和不重叠由调用方保证。
        let bytes = unsafe { slice::from_raw_parts(data, len) };
        let out = unsafe { slice::from_raw_parts_mut(pixels, capacity) };
        i32::from(decode(bytes, region, out).is_some())
    })
    .unwrap_or(0)
}
