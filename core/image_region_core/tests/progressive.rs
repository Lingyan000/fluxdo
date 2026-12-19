use fluxdo_image_region::{Region, decode};
use jpeg::{Encoder, PixelFormat, ScanScript, Subsampling};

// 平坦背景里放入彩色细节，兼顾跨行的空块游程、亮度和色度的细化扫描。
fn source(width: usize, height: usize) -> Vec<u8> {
    (0..height)
        .flat_map(|y| {
            (0..width).flat_map(move |x| {
                if y % 89 < 39 {
                    [235; 3]
                } else {
                    [(x * 13) as u8, (y * 7) as u8, (x ^ y) as u8]
                }
            })
        })
        .collect()
}

fn compare(data: &[u8], region: Region) {
    let image = jpeg::decompress(data).unwrap();
    let channels = image.pixel_format.bytes_per_pixel();
    let width = region.width / region.step;
    let mut out = vec![0; width * (region.height / region.step) * 4];
    decode(data, region, &mut out).expect("应能解码渐进式 JPEG 的可见区域");
    for (i, rgba) in out.as_chunks::<4>().0.iter().enumerate() {
        let x = region.x + (i % width) * region.step;
        let y = region.y + (i / width) * region.step;
        let mut sum = [0usize; 3];
        for row in y..y + region.step {
            for col in x..x + region.step {
                let start = (row * image.width + col) * channels;
                for (c, value) in sum.iter_mut().enumerate() {
                    *value += usize::from(image.data[start + c % channels]);
                }
            }
        }
        let count = region.step * region.step;
        let rgb = sum.map(|v| ((v + count / 2) / count) as u8);
        assert_eq!(&rgba[..3], &rgb, "像素 ({x}, {y})");
        assert_eq!(rgba[3], 255);
    }
}

#[test]
fn long_screenshot_with_seven_scans() {
    // 七次扫描的长图，亮度分频段，两个色度分量分别细化。
    let scan = |components, ss, se, ah, al| ScanScript {
        components,
        ss,
        se,
        ah,
        al,
    };
    let data = Encoder::new(&source(83, 1861), 83, 1861, PixelFormat::Rgb)
        .subsampling(Subsampling::S444)
        .progressive(true)
        .scan_script(vec![
            scan(vec![0, 1, 2], 0, 0, 0, 0),
            scan(vec![0], 1, 8, 0, 0),
            scan(vec![0], 9, 63, 0, 0),
            scan(vec![1], 1, 63, 0, 1),
            scan(vec![2], 1, 63, 0, 1),
            scan(vec![1], 1, 63, 1, 0),
            scan(vec![2], 1, 63, 1, 0),
        ])
        .encode()
        .unwrap();
    for y in [0, 743, 1808] {
        compare(
            &data,
            Region {
                x: 0,
                y,
                width: 83,
                height: 53,
                step: 1,
            },
        );
    }
    assert!(
        decode(
            &data[..data.len() / 2],
            Region {
                x: 2,
                y: 1859,
                width: 2,
                height: 2,
                step: 1
            },
            &mut [0; 16]
        )
        .is_none()
    );
}

#[test]
fn subsampling_restart_and_unaligned_edges() {
    let pixels = source(47, 141);
    for sampling in [Subsampling::S420, Subsampling::S422, Subsampling::S444] {
        for restart in [0, 5] {
            let data = Encoder::new(&pixels, 47, 141, PixelFormat::Rgb)
                .progressive(true)
                .subsampling(sampling)
                .restart_blocks(restart)
                .encode()
                .unwrap();
            for (y, step) in [(0, 1), (63, 1), (64, 2), (105, 3)] {
                compare(
                    &data,
                    Region {
                        x: 5,
                        y,
                        width: 42,
                        height: 36,
                        step,
                    },
                );
            }
        }
    }
}

#[test]
fn grayscale_and_invalid_scan() {
    let gray: Vec<_> = (0..17 * 131).map(|i| (i * 17) as u8).collect();
    let mut data = Encoder::new(&gray, 17, 131, PixelFormat::Grayscale)
        .progressive(true)
        .encode()
        .unwrap();
    let region = Region {
        x: 3,
        y: 95,
        width: 14,
        height: 36,
        step: 1,
    };
    compare(&data, region);

    // 第一轮不能直接细化尚不存在的 DC 系数。
    let sos = data.windows(2).position(|b| b == [0xff, 0xda]).unwrap();
    data[sos + 9] = 0x10;
    assert!(decode(&data, region, &mut [0; 14 * 36 * 4]).is_none());
}
