use super::Region;
use libwebp_sys::{
    VP8StatusCode::VP8_STATUS_OK, WEBP_CSP_MODE::MODE_rgbA, WebPDecode, WebPDecoderConfig,
    WebPFreeDecBuffer, WebPGetFeatures, WebPRGBABuffer,
};

/// 无损图和透明通道可能需要按原图面积分配解码历史，每像素最多按四字节估算。
const MAX_HISTORY_PIXELS: u64 = (128 << 20) / 4;

pub(super) fn decode(data: &[u8], region: Region, pixels: &mut [u8]) -> Option<()> {
    let mut config = WebPDecoderConfig::new().ok()?;
    let input = &mut config.input;
    // SAFETY: 输入切片在同步调用期间有效，配置已按库的 ABI 初始化。
    let status = unsafe { WebPGetFeatures(data.as_ptr(), data.len(), input) };
    if status != VP8_STATUS_OK || input.has_animation != 0 {
        return None;
    }
    let (width, height) = (input.width as u32, input.height as u32);
    if !region.valid(width, height, pixels.len())
        || ((input.format == 2 || input.has_alpha != 0)
            && u64::from(width) * u64::from(height) > MAX_HISTORY_PIXELS)
        // 有损解码器会把起点向左上取偶，拒绝与绘制坐标不一致的请求。
        || (input.format == 1 && (region.x | region.y) & 1 != 0)
        || !normal_orientation(data)?
    {
        return None;
    }

    let options = &mut config.options;
    options.use_cropping = 1;
    options.crop_left = region.x as i32;
    options.crop_top = region.y as i32;
    options.crop_width = region.width as i32;
    options.crop_height = region.height as i32;
    options.use_scaling = i32::from(region.step > 1);
    options.scaled_width = (region.width / region.step) as i32;
    options.scaled_height = (region.height / region.step) as i32;
    // 由解码器先裁切再缩小，直接写入 Flutter 所需的预乘 RGBA。
    config.output.colorspace = MODE_rgbA;
    config.output.is_external_memory = 1;
    config.output.u.RGBA = WebPRGBABuffer {
        rgba: pixels.as_mut_ptr(),
        stride: options.scaled_width * 4,
        size: pixels.len(),
    };
    // SAFETY: region.valid 已验证输出尺寸和容量。输入、输出切片不重叠，
    // 同步解码结束后释放解码器内部资源，外部像素仍归调用方所有。
    let status = unsafe {
        let result = WebPDecode(data.as_ptr(), data.len(), &mut config);
        WebPFreeDecBuffer(&mut config.output);
        result
    };
    (status == VP8_STATUS_OK).then_some(())
}

/// 与 JPEG、PNG 一致，带旋转或镜像的原图沿用已应用方向的预览。
fn normal_orientation(data: &[u8]) -> Option<bool> {
    if data.get(12..16)? != b"VP8X" || data.get(20)? & 0x08 == 0 {
        return Some(true);
    }
    let mut chunks = &data[12..];
    while !chunks.is_empty() {
        let size = u32::from_le_bytes(chunks.get(4..8)?.try_into().ok()?) as usize;
        let payload = &chunks[8..];
        if chunks.starts_with(b"EXIF") {
            let exif = payload.get(..size)?;
            let tiff = exif.strip_prefix(b"Exif\0\0").unwrap_or(exif);
            return Some(jpeg::common::exif::parse_orientation(tiff).is_none_or(|v| v == 1));
        }
        chunks = payload.get(size.checked_add(size & 1)?..)?;
    }
    None
}
