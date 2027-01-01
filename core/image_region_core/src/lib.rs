//! 只输出可见区域，按格式限制解码器的工作内存。
use std::io::{Cursor, ErrorKind};

mod progressive;
mod webp;

const MAX_PIXELS: u64 = 128 * 1024 * 1024;
// 解析时即限制扫描数，避免异常文件堆积扫描头和哈夫曼表。
const MAX_JPEG_SCANS: usize = 32;

/// 原图像素坐标。宽高按采样率对齐，每个输出像素覆盖 step × step 个原像素。
#[derive(Clone, Copy)]
pub struct Region {
    pub x: usize,
    pub y: usize,
    pub width: usize,
    pub height: usize,
    pub step: usize,
}

impl Region {
    fn valid(self, width: u32, height: u32, len: usize) -> bool {
        (1..=32).contains(&self.step)
            && self.width > 0
            && self.height > 0
            && self
                .x
                .checked_add(self.width)
                .is_some_and(|v| v <= width as usize)
            && self
                .y
                .checked_add(self.height)
                .is_some_and(|v| v <= height as usize)
            && self.width.is_multiple_of(self.step)
            && self.height.is_multiple_of(self.step)
            && self.width / self.step <= 4096
            && self.height / self.step <= 4096
            && len == (self.width / self.step) * (self.height / self.step) * 4
            && len <= 16 * 1024 * 1024
            && u64::from(width) * u64::from(height) <= MAX_PIXELS
    }
}

/// 输出为预乘透明度的 RGBA8888。不支持的容器、动图及超出预算的区域沿用预览。
pub fn decode(data: &[u8], region: Region, pixels: &mut [u8]) -> Option<()> {
    if data.len() > 64 * 1024 * 1024 {
        return None;
    }
    if data.starts_with(b"\x89PNG\r\n\x1a\n") {
        let mut decoder =
            png::Decoder::new_with_limits(Cursor::new(data), png::Limits { bytes: 16 << 20 });
        decoder.set_ignore_text_chunk(true);
        decoder.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
        let mut reader = decoder.read_info().ok()?;
        let info = reader.info();
        if !region.valid(info.width, info.height, pixels.len())
            || info.interlaced
            || info.animation_control.is_some()
            || info.width > 65536
            || info
                .exif_metadata
                .as_deref()
                .and_then(jpeg::common::exif::parse_orientation)
                .is_some_and(|orientation| orientation != 1)
        {
            return None;
        }
        let (color, depth) = reader.output_color_type();
        if depth != png::BitDepth::Eight || color == png::ColorType::Indexed {
            return None;
        }
        for _ in 0..region.y {
            reader.next_row().ok()??;
        }
        let channels = color.samples();
        let start = region.x * channels;
        let mut writer = Rows::new(region, pixels);
        for y in 0..region.height {
            let row = reader.next_row().ok()??;
            writer.push(
                y,
                row.data().get(start..start + region.width * channels)?,
                channels,
            );
        }
    } else if data.starts_with(b"RIFF") && data.get(8..12) == Some(b"WEBP") {
        return webp::decode(data, region, pixels);
    } else if data.starts_with(&[0xff, 0xd8]) {
        let limits = jpeg::DecodeLimits {
            max_pixels: MAX_PIXELS,
            max_scans: MAX_JPEG_SCANS,
            ..Default::default()
        };
        let decoder = jpeg::Decoder::new_with_limits(data, limits).ok()?;
        let header = decoder.header();
        if !region.valid(header.width.into(), header.height.into(), pixels.len())
            || decoder.exif_orientation().is_some_and(|v| v != 1)
        {
            return None;
        }
        if header.is_progressive {
            if header.precision != 8 || decoder.is_arithmetic() {
                return None;
            }
            let color = decoder.jpeg_color_space();
            drop(decoder);
            return progressive::decode(data, color, region, pixels);
        }
        drop(decoder);
        // 单扫描 JPEG 继续用库的逐行解码。
        let start = region.x * 3;
        let end = region.y + region.height;
        let mut writer = Rows::new(region, pixels);
        let mut y = 0;
        let result = jpeg::for_each_rgb_row_with_limits(data, limits, |row| {
            if y >= region.y {
                let rgb = row
                    .get(start..start + region.width * 3)
                    .ok_or(jpeg::JpegError::UnexpectedEof)?;
                writer.push(y - region.y, rgb, 3);
            }
            y += 1;
            // 已取完所需行，提前停止，避免每次拖动都解到长图底部。
            if y == end {
                return Err(std::io::Error::from(ErrorKind::Interrupted).into());
            }
            Ok(())
        });
        if y != end
            || !matches!(result, Err(jpeg::JpegError::Io(e)) if e.kind() == ErrorKind::Interrupted)
        {
            return None;
        }
    } else {
        return None;
    }
    Some(())
}

/// 只在视口原像素超出纹理预算时做盒式降采样，避免细线和文字因隔点取样而消失。
struct Rows<'a> {
    step: usize,
    sums: Vec<[u32; 4]>,
    out: &'a mut [u8],
}

impl<'a> Rows<'a> {
    fn new(region: Region, out: &'a mut [u8]) -> Self {
        Self {
            step: region.step,
            sums: vec![[0; 4]; region.width / region.step],
            out,
        }
    }

    fn push(&mut self, y: usize, row: &[u8], channels: usize) {
        let pixels = self.sums.len();
        let start = (y / self.step) * pixels * 4;
        // 原分辨率的 RGB 行无需做盒式滤波和透明度运算。
        if self.step == 1 && channels == 3 {
            let out = self.out[start..start + pixels * 4].as_chunks_mut::<4>().0;
            for (dst, &[r, g, b]) in out.iter_mut().zip(row.as_chunks::<3>().0) {
                *dst = [r, g, b, 255];
            }
            return;
        }
        for (i, px) in row.chunks_exact(channels).enumerate() {
            let alpha = if channels.is_multiple_of(2) {
                px[channels - 1] as u32
            } else {
                255
            };
            let sum = &mut self.sums[i / self.step];
            for c in 0..3 {
                sum[c] += u32::from(px[if channels < 3 { 0 } else { c }]) * alpha;
            }
            sum[3] += alpha * 255;
        }
        if (y + 1).is_multiple_of(self.step) {
            let divisor = (255 * self.step * self.step) as u32;
            for (sum, px) in self
                .sums
                .iter_mut()
                .zip(self.out[start..].as_chunks_mut::<4>().0)
            {
                for c in 0..4 {
                    px[c] = ((sum[c] + divisor / 2) / divisor) as u8;
                }
                *sum = [0; 4];
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> Vec<u8> {
        let mut data = Vec::new();
        let mut encoder = png::Encoder::new(&mut data, 4, 4);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        let pixels: Vec<u8> = (0..16).flat_map(|i| [i * 10, 80, 0, 128]).collect();
        encoder
            .write_header()
            .unwrap()
            .write_image_data(&pixels)
            .unwrap();
        data
    }

    #[test]
    fn cropped_rows_and_alpha() {
        let region = Region {
            x: 1,
            y: 2,
            width: 2,
            height: 2,
            step: 1,
        };
        let mut pixels = [0; 16];
        decode(&fixture(), region, &mut pixels).unwrap();
        assert_eq!(
            pixels,
            [
                45, 40, 0, 128, 50, 40, 0, 128, 65, 40, 0, 128, 70, 40, 0, 128
            ]
        );
    }

    #[test]
    fn box_filter_averages_rows() {
        let region = Region {
            x: 0,
            y: 0,
            width: 4,
            height: 4,
            step: 2,
        };
        let mut pixels = [0; 16];
        decode(&fixture(), region, &mut pixels).unwrap();
        assert_eq!(
            pixels,
            [
                13, 40, 0, 128, 23, 40, 0, 128, 53, 40, 0, 128, 63, 40, 0, 128
            ]
        );
    }

    #[test]
    fn jpeg_crop_near_bottom_matches_full_decode() {
        let source: Vec<u8> = (0..63)
            .flat_map(|y| (0..31).flat_map(move |x| [x * 7, y * 3, x + y]))
            .collect();
        for sampling in [jpeg::Subsampling::S420, jpeg::Subsampling::S444] {
            let data =
                jpeg::compress(&source, 31, 63, jpeg::PixelFormat::Rgb, 94, sampling).unwrap();
            let reference = jpeg::decompress(&data).unwrap();
            for y in [0, 33, 59] {
                let region = Region {
                    x: 9,
                    y,
                    width: 17,
                    height: 4,
                    step: 1,
                };
                let mut pixels = [0; 17 * 4 * 4];
                decode(&data, region, &mut pixels).unwrap();
                for (i, pixel) in pixels.as_chunks::<4>().0.iter().enumerate() {
                    let offset = ((y + i / 17) * 31 + region.x + i % 17) * 3;
                    assert_eq!(&pixel[..3], &reference.data[offset..offset + 3]);
                    assert_eq!(pixel[3], 255);
                }
            }
        }
    }

    #[test]
    fn rejects_invalid_or_unbounded_requests() {
        let region = Region {
            x: 0,
            y: 0,
            width: 2,
            height: 2,
            step: 1,
        };
        let data = fixture();
        assert!(decode(&data, region, &mut [0; 15]).is_none());
        assert!(
            decode(
                &data,
                Region {
                    x: usize::MAX,
                    ..region
                },
                &mut [0; 16]
            )
            .is_none()
        );
        assert!(decode(&data, Region { step: 0, ..region }, &mut [0; 16]).is_none());
        assert!(decode(&data[..24], region, &mut [0; 16]).is_none());
        assert!(decode(&[0xff, 0xd8], region, &mut [0; 16]).is_none());
        assert!(!region.valid(65536, 65000, 16));
    }
}
