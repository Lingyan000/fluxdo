use fluxdo_image_region::{Region, decode};
use libwebp_sys::{WebPEncodeLosslessRGBA, WebPEncodeRGBA, WebPFree};

fn fixture(lossless: bool) -> Vec<u8> {
    // 四个灰度象限，右下角为 188，无损版同时验证半透明像素。
    let mut rgba = [0u8; 16 * 16 * 4];
    for (i, p) in rgba.as_chunks_mut::<4>().0.iter_mut().enumerate() {
        let value = (i % 16 / 8 * 60 + i / 128 * 128) as u8;
        *p = [value, value, value, if lossless { 128 } else { 255 }];
    }
    let mut ptr = std::ptr::null_mut();
    // SAFETY: 输入正好 16 行，每行 64 字节。成功后复制编码数据并释放库分配的缓冲。
    unsafe {
        let len = if lossless {
            WebPEncodeLosslessRGBA(rgba.as_ptr(), 16, 16, 64, &mut ptr)
        } else {
            WebPEncodeRGBA(rgba.as_ptr(), 16, 16, 64, 100.0, &mut ptr)
        };
        assert!(len > 0 && !ptr.is_null());
        let bytes = std::slice::from_raw_parts(ptr, len).to_vec();
        WebPFree(ptr.cast());
        bytes
    }
}

#[test]
fn crop_scale_and_premultiply() {
    for lossless in [false, true] {
        let data = fixture(lossless);
        for step in [1, 2] {
            let region = Region {
                x: 8,
                y: 8,
                width: 8,
                height: 8,
                step,
            };
            let mut pixels = vec![0; (8 / step).pow(2) * 4];
            decode(&data, region, &mut pixels).unwrap();
            for px in pixels.as_chunks::<4>().0 {
                let expected = if lossless { 94 } else { 188 };
                assert!(px[..3].iter().all(|v| v.abs_diff(expected) <= 2));
                assert_eq!(px[3], if lossless { 128 } else { 255 });
            }
        }
    }
}

#[test]
fn reject_misaligned_lossy_crop_and_truncated_data() {
    let data = fixture(false);
    let region = Region {
        x: 2,
        y: 4,
        width: 3,
        height: 3,
        step: 1,
    };
    let mut pixels = [0; 36];
    assert!(decode(&data, region, &mut pixels).is_some());
    assert!(decode(&data, Region { y: 5, ..region }, &mut pixels).is_none());
    assert!(decode(&data, Region { x: 3, ..region }, &mut pixels).is_none());
    assert!(decode(&data[..24], region, &mut pixels).is_none());
    assert!(decode(&data, region, &mut pixels[..35]).is_none());
}
