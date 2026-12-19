//! 渐进式 JPEG 的各次扫描分别保存读指针，按相同的 MCU 行依次叠加系数。
//! 这样只需一行系数就能还原最终像素，无需保存整张长图的系数或像素平面。
use super::{MAX_JPEG_SCANS, Region, Rows};
use jpeg::decode::bitstream::BitReader;
use jpeg::decode::marker::{JpegMetadata, MarkerReader, ScanInfo};
use jpeg::decode::{progressive, upsample};
use jpeg::simd::SimdRoutines;
use jpeg::{ColorSpace, ComponentInfo, FrameHeader};

type Block = [i16; 64];

/// 每一轮扫描的预测值、连续空块计数和重启标记都独立跨行延续。
struct Scan<'a> {
    info: &'a ScanInfo,
    reader: BitReader<'a>,
    components: Vec<usize>,
    dc: [i16; 3],
    eob: u16,
    remaining: u16,
    restart: u8,
}

impl<'a> Scan<'a> {
    fn new(
        data: &'a [u8],
        frame: &FrameHeader,
        info: &'a ScanInfo,
        precision: &mut [[Option<u8>; 64]; 3],
    ) -> Option<Self> {
        let header = &info.header;
        let (ss, se) = (header.spec_start, header.spec_end);
        let (ah, al) = (header.succ_high, header.succ_low);
        // 直流扫描允许交错，交流扫描一次只能描述一个分量。
        if ss > se
            || se > 63
            || (ss == 0 && se != 0)
            || (ss > 0 && header.components.len() != 1)
            || al > 13
            || (ah != 0 && ah != al + 1)
        {
            return None;
        }
        let mut components = Vec::new();
        for selector in &header.components {
            let index = frame
                .components
                .iter()
                .position(|c| c.id == selector.component_id)?;
            let levels = &mut precision[index];
            if ss != 0 && levels[0].is_none() {
                return None;
            }
            // 细化只能接续已经读到的位平面，拒绝重复或缺失的前序扫描。
            for level in &mut levels[ss as usize..=se as usize] {
                if *level != (ah != 0).then_some(ah) {
                    return None;
                }
                *level = Some(al);
            }
            components.push(index);
        }
        Some(Self {
            info,
            reader: BitReader::new(data.get(info.data_offset..)?),
            components,
            dc: [0; 3],
            eob: 0,
            remaining: info.restart_interval,
            restart: 0,
        })
    }

    fn begin_mcu(&mut self) -> Option<()> {
        if self.info.restart_interval != 0 {
            if self.remaining == 0 {
                if self.reader.reset_and_consume_rst()? != self.restart {
                    return None;
                }
                self.restart = (self.restart + 1) % 8;
                self.dc.fill(0);
                self.eob = 0;
                self.remaining = self.info.restart_interval;
            }
            self.remaining -= 1;
        }
        Some(())
    }

    fn block(&mut self, slot: usize, block: &mut Block) -> Option<()> {
        let header = &self.info.header;
        let selector = &header.components[slot];
        let (ss, se) = (header.spec_start, header.spec_end);
        let al = header.succ_low;
        let refine = header.succ_high != 0;
        if ss == 0 {
            if refine {
                progressive::decode_dc_refine(&mut self.reader, block, al).ok()?;
            } else {
                let table =
                    self.info.dc_huffman_tables[selector.dc_table_index as usize].as_ref()?;
                progressive::decode_dc_first(
                    &mut self.reader,
                    table,
                    &mut self.dc[slot],
                    block,
                    al,
                )
                .ok()?;
            }
        } else {
            // 处于 EOB 游程且没有非零交流系数时，没有细化位要读。
            // 长截图的大面积纯色背景可以直接跳过整块。
            if refine && self.eob > 0 && block[1..] == [0; 63] {
                self.eob -= 1;
                return Some(());
            }
            let table = self.info.ac_huffman_tables[selector.ac_table_index as usize].as_ref()?;
            let decode = if refine {
                progressive::decode_ac_refine
            } else {
                progressive::decode_ac_first
            };
            decode(&mut self.reader, table, block, ss, se, al, &mut self.eob).ok()?;
        }
        (!self.reader.insufficient_data()).then_some(())
    }

    fn read_band(&mut self, band: usize, columns: usize, planes: &mut [Plane]) -> Option<()> {
        if self.components.len() == 1 {
            // 单分量扫描只编码真实块，不包含交错扫描在右侧和底部的补齐块。
            let p = &mut planes[self.components[0]];
            let count = (p.height.div_ceil(8) - band * p.v).min(p.v);
            for row in p.blocks.chunks_exact_mut(p.stride).take(count) {
                for block in &mut row[..p.width.div_ceil(8)] {
                    self.begin_mcu()?;
                    self.block(0, block)?;
                }
            }
        } else {
            for x in 0..columns {
                self.begin_mcu()?;
                for slot in 0..self.components.len() {
                    let p = &mut planes[self.components[slot]];
                    for row in p.blocks.chunks_exact_mut(p.stride) {
                        for block in &mut row[x * p.h..(x + 1) * p.h] {
                            self.block(slot, block)?;
                        }
                    }
                }
            }
        }
        Some(())
    }
}

struct Plane<'a> {
    h: usize,
    v: usize,
    width: usize,
    height: usize,
    stride: usize,
    quant: &'a [u16; 64],
    blocks: Vec<Block>,
    samples: Vec<u8>,
}

impl<'a> Plane<'a> {
    fn new(meta: &'a JpegMetadata, component: &ComponentInfo, columns: usize) -> Option<Self> {
        let h = usize::from(component.horizontal_sampling);
        let v = usize::from(component.vertical_sampling);
        let frame = &meta.frame;
        let luma = &frame.components[0];
        let stride = columns * h;
        let quant = meta.quant_tables[component.quant_table_index as usize].as_ref()?;
        // 垂直色度插值需要上下相邻行，保留两条 MCU 带交替覆盖。
        let bands = usize::from(luma.vertical_sampling);
        Some(Self {
            h,
            v,
            width: (frame.width() * h).div_ceil(usize::from(luma.horizontal_sampling)),
            height: (frame.height() * v).div_ceil(bands),
            stride,
            quant: &quant.values,
            blocks: vec![[0; 64]; stride * v],
            samples: vec![0; stride * v * 64 * bands],
        })
    }

    fn reconstruct(&mut self, band: usize, simd: &SimdRoutines) {
        let base = band * self.blocks.len() * 64 % self.samples.len();
        let pitch = self.stride * 8;
        for (index, coeffs) in self.blocks.iter().enumerate() {
            let mut block = [0; 64];
            (simd.idct_islow)(coeffs, self.quant, &mut block);
            let offset = base + (index / self.stride) * 8 * pitch + (index % self.stride) * 8;
            for (i, row) in block.as_chunks::<8>().0.iter().enumerate() {
                let start = offset + i * pitch;
                self.samples[start..start + 8].copy_from_slice(row);
            }
        }
    }

    fn row(&self, y: usize) -> &[u8] {
        let offset = y * self.stride * 8 % self.samples.len();
        &self.samples[offset..offset + self.width]
    }

    fn chroma<'b>(&'b self, y: usize, h: usize, v: usize, out: &'b mut [u8]) -> &'b [u8] {
        let row = self.row(y / v);
        if h == 1 {
            return row;
        }
        if self.width <= 2 {
            upsample::simple_h2v1(row, self.width, out, out.len());
        } else if v == 1 {
            upsample::fancy_h2v1(row, self.width, out, out.len());
        } else {
            let other = if y.is_multiple_of(2) {
                (y / 2).saturating_sub(1)
            } else {
                (y / 2 + 1).min(self.height - 1)
            };
            upsample::fancy_h2v2_row(row, self.row(other), out, self.width);
        }
        out
    }
}

pub(super) fn decode(
    data: &[u8],
    color: ColorSpace,
    region: Region,
    pixels: &mut [u8],
) -> Option<()> {
    let mut reader = MarkerReader::new(data);
    reader.set_scan_cap(MAX_JPEG_SCANS);
    let meta = reader.read_markers().ok()?;
    let frame = &meta.frame;
    let (width, height) = frame.dimensions();
    let (luma, chroma) = frame.components.split_first()?;
    let h = usize::from(luma.horizontal_sampling);
    let v = usize::from(luma.vertical_sampling);
    // 仅对支持的采样方式做颜色转换，避免把 RGB、CMYK 等误当成 YCbCr。
    match color {
        ColorSpace::Grayscale if h == 1 && v == 1 && chroma.is_empty() => {}
        ColorSpace::YCbCr
            if (1..=2).contains(&h)
                && (1..=h).contains(&v)
                && chroma.len() == 2
                && chroma
                    .iter()
                    .all(|c| c.horizontal_sampling == 1 && c.vertical_sampling == 1) => {}
        _ => return None,
    }
    let mut precision = [[None; 64]; 3];
    let mut scans = meta
        .scans
        .iter()
        .map(|s| Scan::new(data, frame, s, &mut precision))
        .collect::<Option<Vec<_>>>()?;
    if precision[..frame.components.len()]
        .iter()
        .any(|levels| levels[0].is_none())
    {
        return None;
    }
    let columns = width.div_ceil(8 * h);
    let mut planes = frame
        .components
        .iter()
        .map(|c| Plane::new(&meta, c, columns))
        .collect::<Option<Vec<_>>>()?;
    let simd = jpeg::simd::detect();
    let mut writer = Rows::new(region, pixels);
    let mut cb = vec![0; width.next_multiple_of(h)];
    let mut cr = vec![0; cb.len()];
    let mut rgb = vec![0; region.width * 3];
    let x = region.x..region.x + region.width;
    let mut y = region.y;
    let end = region.y + region.height;
    for band in 0..height.div_ceil(8 * v) {
        for plane in &mut planes {
            plane.blocks.fill([0; 64]);
        }
        for scan in &mut scans {
            scan.read_band(band, columns, &mut planes)?;
        }
        // 视口前的扫描仍要推进预测值，只对实际用到的带做反变换。
        let bottom = (band + 1) * 8 * v;
        let lookahead = v - 1;
        if bottom + lookahead <= y {
            continue;
        }
        for p in &mut planes {
            p.reconstruct(band, &simd);
        }
        // 4:2:0 的最后一行等下一带首行到达再插值，避免带间出现接缝。
        let ready = if bottom >= height {
            height
        } else {
            bottom - lookahead
        };
        while y < ready.min(end) {
            let luma = &planes[0].row(y)[x.clone()];
            if chroma.is_empty() {
                writer.push(y - region.y, luma, 1);
            } else {
                let blue = planes[1].chroma(y, h, v, &mut cb);
                let red = planes[2].chroma(y, h, v, &mut cr);
                simd.ycbcr_to_rgb_row(
                    luma,
                    &blue[x.clone()],
                    &red[x.clone()],
                    &mut rgb,
                    region.width,
                );
                writer.push(y - region.y, &rgb, 3);
            }
            y += 1;
        }
        if y == end {
            return Some(());
        }
    }
    None
}
