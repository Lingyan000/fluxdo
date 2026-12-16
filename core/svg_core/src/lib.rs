//! FluxDO 复杂静态 SVG 后台光栅化核心（基于 `resvg`）。
//!
//! 职责：
//! - 将复杂静态 SVG 字节在原生线程光栅化为 premultiplied RGBA8888 像素缓冲，
//!   直接喂给 Flutter `ui.decodeImageFromPixels(PixelFormat.rgba8888)`；
//! - 复用平台系统字体（通过 `fontdb` 懒加载一次并跨调用共享），不在安装包内嵌字体；
//! - 禁止读取外部本地文件/网络资源，对 `<foreignObject>` 等不支持特性返回显式错误，
//!   由宿主自动回退到矢量管线。

use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, OnceLock};

use resvg::tiny_skia;
use resvg::usvg::{
    self, FontData, FontFamily, FontKey, FontResolver, FontdbResolver, ImageHrefResolver,
    Resolvers, fontdb,
};

/// 单次 SVG 输入最大字节数（16 MB）。
const MAX_SVG_INPUT_BYTES: usize = 16 * 1024 * 1024;
/// 输出单边最大像素。
const MAX_DIMENSION: u32 = 4096;
/// 输出最大像素总数（64 MB RGBA）。
const MAX_TOTAL_PIXELS: u64 = 16 * 1024 * 1024;
/// `FontKey` 最高位标记：0 表示来自一级快速核心库，1 表示来自二级全量系统字体库。
const FULL_FONT_KEY_BIT: u64 = 1u64 << 63;

struct FontTier {
    db: Arc<fontdb::Database>,
    /// 与 `FontdbResolver` 内部一致的 face ID 表，用于通过 `FontKey` 反查实际回退 face 属性。
    ids: Vec<fontdb::ID>,
    resolver: FontdbResolver,
    /// 若本机路径未命中核心字体而退化为全库扫描，则一级库本身已等价全库，无需重复扫描二级库。
    loaded_full_fallback: bool,
}

impl FontTier {
    fn from_db(db: fontdb::Database, loaded_full_fallback: bool) -> Self {
        let ids: Vec<fontdb::ID> = db.faces().map(|face| face.id).collect();
        let db = Arc::new(db);
        let db_for_resolver = Arc::clone(&db);
        let resolver = FontdbResolver::new(move || db_for_resolver);
        Self {
            db,
            ids,
            resolver,
            loaded_full_fallback,
        }
    }

    fn face_for_key(&self, key: FontKey) -> Option<&fontdb::FaceInfo> {
        self.ids
            .get(key.0 as usize)
            .and_then(|&id| self.db.face(id))
    }
}

/// 两级完全惰性系统字体解析器（实现 `usvg::FontResolver`）：
/// - 无 `<text>` 元素的 SVG 零次回调、零字体文件 I/O；
/// - 常规图文在 `select_font` 仅加载各平台少量主力 CJK/拉丁/等宽/衬线字体，避免冷启动全盘扫描；
/// - 遇到自定义/OEM 字体、未覆盖字重/斜体或 `select_fallback` 缺字（Emoji/生僻字/小语种等）
///   时在回调内按需惰性升级到全量系统字体库，并通过 `FontKey` 高位路由 `load`。
struct TwoTierFontResolver {
    fast: OnceLock<FontTier>,
    full: OnceLock<FontTier>,
    fast_loads: AtomicUsize,
    full_loads: AtomicUsize,
}

impl TwoTierFontResolver {
    const fn new() -> Self {
        Self {
            fast: OnceLock::new(),
            full: OnceLock::new(),
            fast_loads: AtomicUsize::new(0),
            full_loads: AtomicUsize::new(0),
        }
    }

    fn fast(&self) -> &FontTier {
        self.fast.get_or_init(|| {
            self.fast_loads.fetch_add(1, Ordering::Relaxed);
            let mut db = fontdb::Database::new();
            preload_priority_cjk_fonts(&mut db);
            preload_core_latin_fonts(&mut db);
            let loaded_full_fallback = if db.is_empty() {
                db.load_system_fonts();
                load_platform_fallback_fonts(&mut db);
                true
            } else {
                false
            };
            configure_generic_families(&mut db);
            FontTier::from_db(db, loaded_full_fallback)
        })
    }

    fn full(&self) -> &FontTier {
        self.full.get_or_init(|| {
            self.full_loads.fetch_add(1, Ordering::Relaxed);
            let mut db = fontdb::Database::new();
            // 先置入平台首选无衬线 CJK 系统字体，使 fontdb 在西文字体缺汉字回退时
            // 首个遍历即 O(1) 命中高质量系统 CJK 字体，避免全库扫描上百个字体或落入冷门字体。
            preload_priority_cjk_fonts(&mut db);
            db.load_system_fonts();
            load_platform_fallback_fonts(&mut db);
            configure_generic_families(&mut db);
            FontTier::from_db(db, true)
        })
    }

    #[cfg(test)]
    fn from_dbs_for_test(fast_db: fontdb::Database, full_db: fontdb::Database) -> Self {
        let resolver = Self::new();
        let _ = resolver.fast.set(FontTier::from_db(fast_db, false));
        resolver.fast_loads.store(1, Ordering::Relaxed);
        let _ = resolver.full.set(FontTier::from_db(full_db, true));
        resolver
    }

    #[cfg(test)]
    fn face_for_key_for_test(&self, key: FontKey) -> Option<&fontdb::FaceInfo> {
        if (key.0 & FULL_FONT_KEY_BIT) != 0 {
            self.full()
                .face_for_key(FontKey(key.0 & !FULL_FONT_KEY_BIT))
        } else {
            self.fast().face_for_key(key)
        }
    }

    #[cfg(test)]
    fn fast_load_count(&self) -> usize {
        self.fast_loads.load(Ordering::Relaxed)
    }

    #[cfg(test)]
    fn full_load_count(&self) -> usize {
        self.full_loads.load(Ordering::Relaxed)
    }
}

static GLOBAL_FONT_RESOLVER: TwoTierFontResolver = TwoTierFontResolver::new();

fn is_virtual_system_family_alias(name: &str) -> bool {
    name.eq_ignore_ascii_case("system-ui")
        || name.eq_ignore_ascii_case("-apple-system")
        || name.eq_ignore_ascii_case("blinkmacsystemfont")
        || name.eq_ignore_ascii_case("ui-sans-serif")
        || name.eq_ignore_ascii_case("ui-serif")
        || name.eq_ignore_ascii_case("ui-monospace")
        || name.eq_ignore_ascii_case("ui-rounded")
}

fn face_matches_style_precisely(face: &fontdb::FaceInfo, font: &usvg::Font) -> bool {
    let target_style: fontdb::Style = font.style().into();
    let target_stretch: fontdb::Stretch = font.stretch().into();
    // 严格要求字重精确匹配：不允许邻近字重（例如快库 700 顶替全库 600）跳过全量字体库。
    face.style == target_style
        && face.stretch == target_stretch
        && face.weight.0 == font.weight()
}

fn fast_db_covers_font_precisely(db: &fontdb::Database, font: &usvg::Font) -> bool {
    let weight = fontdb::Weight(font.weight());
    let stretch: fontdb::Stretch = font.stretch().into();
    let style: fontdb::Style = font.style().into();

    for family in font.families() {
        match family {
            FontFamily::Named(name) => {
                if is_virtual_system_family_alias(name) {
                    continue;
                }
                if !has_family(db, name) {
                    // 快速库中不存在该显式族名：可能是系统已安装的用户/OEM 字体，必须升级全库查询。
                    return false;
                }
                let q = fontdb::Query {
                    families: &[fontdb::Family::Name(name)],
                    weight,
                    stretch,
                    style,
                };
                return db
                    .query(&q)
                    .and_then(|id| db.face(id))
                    .is_some_and(|face| face_matches_style_precisely(face, font));
            }
            FontFamily::SansSerif => {
                let q = fontdb::Query {
                    families: &[fontdb::Family::SansSerif],
                    weight,
                    stretch,
                    style,
                };
                return db
                    .query(&q)
                    .and_then(|id| db.face(id))
                    .is_some_and(|face| face_matches_style_precisely(face, font));
            }
            FontFamily::Serif => {
                let q = fontdb::Query {
                    families: &[fontdb::Family::Serif],
                    weight,
                    stretch,
                    style,
                };
                return db
                    .query(&q)
                    .and_then(|id| db.face(id))
                    .is_some_and(|face| face_matches_style_precisely(face, font));
            }
            FontFamily::Monospace => {
                let q = fontdb::Query {
                    families: &[fontdb::Family::Monospace],
                    weight,
                    stretch,
                    style,
                };
                return db
                    .query(&q)
                    .and_then(|id| db.face(id))
                    .is_some_and(|face| face_matches_style_precisely(face, font));
            }
            FontFamily::Cursive | FontFamily::Fantasy => {
                return false;
            }
        }
    }

    // 列表为空或全为虚拟别名（如仅指定 `system-ui`）时，检查默认兜底族字面是否精确覆盖。
    let q = fontdb::Query {
        families: &[fontdb::Family::Serif],
        weight,
        stretch,
        style,
    };
    db.query(&q)
        .and_then(|id| db.face(id))
        .is_some_and(|face| face_matches_style_precisely(face, font))
}

fn face_shares_any_style_axis(face: &fontdb::FaceInfo, font: &usvg::Font) -> bool {
    let target_style: fontdb::Style = font.style().into();
    let target_stretch: fontdb::Stretch = font.stretch().into();
    face.style == target_style
        || face.stretch == target_stretch
        || face.weight.0 == font.weight()
}

/// 构造最简合法内存 TrueType 字体（用于无宿主依赖的样式探针与单元测试夹具）。
/// - `codepoint = None` 时 `cmap` 不映射任何字符（仅用作 `FontdbResolver` 同样式探针基底）；
/// - `codepoint = Some(cp)` 时将 `cp` 映射到 glyph 1 的最简 3 点三角形轮廓。
fn build_minimal_ttf(
    family: &str,
    weight: u16,
    style: fontdb::Style,
    stretch: fontdb::Stretch,
    codepoint: Option<u32>,
) -> Vec<u8> {
    fn checksum(data: &[u8]) -> u32 {
        let mut sum = 0u32;
        let mut chunks = data.chunks_exact(4);
        for c in chunks.by_ref() {
            sum = sum.wrapping_add(u32::from_be_bytes([c[0], c[1], c[2], c[3]]));
        }
        let rem = chunks.remainder();
        if !rem.is_empty() {
            let mut buf = [0u8; 4];
            buf[..rem.len()].copy_from_slice(rem);
            sum = sum.wrapping_add(u32::from_be_bytes(buf));
        }
        sum
    }

    // OS/2 (96 bytes, version 4，完整支持 Regular / Italic / Oblique 与 usWidthClass)
    let mut os2 = vec![0u8; 96];
    os2[0..2].copy_from_slice(&4u16.to_be_bytes()); // version = 4
    os2[2..4].copy_from_slice(&500i16.to_be_bytes());
    os2[4..6].copy_from_slice(&weight.to_be_bytes());
    os2[6..8].copy_from_slice(&stretch.to_number().to_be_bytes());
    let mut fs_sel: u16 = match style {
        fontdb::Style::Normal => 0x0040,
        fontdb::Style::Italic => 0x0001,
        fontdb::Style::Oblique => 0x0200,
    };
    if weight >= 700 {
        fs_sel |= 0x0020;
    }
    os2[62..64].copy_from_slice(&fs_sel.to_be_bytes());
    os2[64..66].copy_from_slice(&0x0020u16.to_be_bytes());
    os2[66..68].copy_from_slice(&0xFFFFu16.to_be_bytes());
    os2[68..70].copy_from_slice(&800i16.to_be_bytes());
    os2[70..72].copy_from_slice(&(-200i16).to_be_bytes());
    os2[74..76].copy_from_slice(&800u16.to_be_bytes());
    os2[76..78].copy_from_slice(&200u16.to_be_bytes());
    os2[86..88].copy_from_slice(&500i16.to_be_bytes()); // sxHeight
    os2[88..90].copy_from_slice(&700i16.to_be_bytes()); // sCapHeight

    // cmap (format 12, Windows Unicode full)
    let mut cmap = Vec::with_capacity(40);
    cmap.extend_from_slice(&0u16.to_be_bytes()); // version
    cmap.extend_from_slice(&1u16.to_be_bytes()); // numTables
    cmap.extend_from_slice(&3u16.to_be_bytes()); // platformID = Windows
    cmap.extend_from_slice(&10u16.to_be_bytes()); // encodingID = Unicode full
    cmap.extend_from_slice(&12u32.to_be_bytes()); // offset
    cmap.extend_from_slice(&12u16.to_be_bytes()); // format = 12
    cmap.extend_from_slice(&0u16.to_be_bytes()); // reserved
    if let Some(cp) = codepoint {
        cmap.extend_from_slice(&28u32.to_be_bytes()); // length = 16 + 12
        cmap.extend_from_slice(&0u32.to_be_bytes()); // language
        cmap.extend_from_slice(&1u32.to_be_bytes()); // numGroups
        cmap.extend_from_slice(&cp.to_be_bytes());
        cmap.extend_from_slice(&cp.to_be_bytes());
        cmap.extend_from_slice(&1u32.to_be_bytes());
    } else {
        cmap.extend_from_slice(&16u32.to_be_bytes()); // length = 16
        cmap.extend_from_slice(&0u32.to_be_bytes()); // language
        cmap.extend_from_slice(&0u32.to_be_bytes()); // numGroups = 0
    }

    // glyf: glyph 0 为空，glyph 1 为最简 3 点三角形轮廓（32 bytes，4 字节对齐）
    let mut glyf = Vec::with_capacity(32);
    glyf.extend_from_slice(&1i16.to_be_bytes());
    glyf.extend_from_slice(&0i16.to_be_bytes());
    glyf.extend_from_slice(&0i16.to_be_bytes());
    glyf.extend_from_slice(&500i16.to_be_bytes());
    glyf.extend_from_slice(&500i16.to_be_bytes());
    glyf.extend_from_slice(&2u16.to_be_bytes());
    glyf.extend_from_slice(&0u16.to_be_bytes());
    glyf.extend_from_slice(&[0x01, 0x01, 0x01]);
    glyf.extend_from_slice(&0i16.to_be_bytes());
    glyf.extend_from_slice(&500i16.to_be_bytes());
    glyf.extend_from_slice(&(-250i16).to_be_bytes());
    glyf.extend_from_slice(&0i16.to_be_bytes());
    glyf.extend_from_slice(&0i16.to_be_bytes());
    glyf.extend_from_slice(&500i16.to_be_bytes());
    while glyf.len() % 4 != 0 {
        glyf.push(0);
    }

    // head (54 bytes, indexToLocFormat = 0 -> short loca)
    let mut head = vec![0u8; 54];
    head[0..4].copy_from_slice(&0x00010000u32.to_be_bytes());
    head[12..16].copy_from_slice(&0x5F0F3CF5u32.to_be_bytes());
    head[18..20].copy_from_slice(&1000u16.to_be_bytes());
    head[40..42].copy_from_slice(&500i16.to_be_bytes());
    head[42..44].copy_from_slice(&800i16.to_be_bytes());

    // hhea (36 bytes)
    let mut hhea = vec![0u8; 36];
    hhea[0..4].copy_from_slice(&0x00010000u32.to_be_bytes());
    hhea[4..6].copy_from_slice(&800i16.to_be_bytes());
    hhea[6..8].copy_from_slice(&(-200i16).to_be_bytes());
    hhea[10..12].copy_from_slice(&500u16.to_be_bytes());
    hhea[34..36].copy_from_slice(&2u16.to_be_bytes());

    // hmtx (8 bytes)
    let mut hmtx = Vec::with_capacity(8);
    for _ in 0..2 {
        hmtx.extend_from_slice(&500u16.to_be_bytes());
        hmtx.extend_from_slice(&0i16.to_be_bytes());
    }

    // loca (6 bytes)
    let mut loca = Vec::with_capacity(6);
    loca.extend_from_slice(&0u16.to_be_bytes());
    loca.extend_from_slice(&0u16.to_be_bytes());
    loca.extend_from_slice(&((glyf.len() / 2) as u16).to_be_bytes());

    // maxp (32 bytes)
    let mut maxp = vec![0u8; 32];
    maxp[0..4].copy_from_slice(&0x00010000u32.to_be_bytes());
    maxp[4..6].copy_from_slice(&2u16.to_be_bytes());

    // name (Windows UTF-16BE, nameID 1=Family, 2=Subfamily, 4=Full, 6=PostScriptName)
    let subfamily = if weight >= 700 { "Bold" } else { "Regular" };
    let fam_u16: Vec<u8> = family
        .encode_utf16()
        .flat_map(|u| u.to_be_bytes())
        .collect();
    let sub_u16: Vec<u8> = subfamily
        .encode_utf16()
        .flat_map(|u| u.to_be_bytes())
        .collect();
    let mut name = Vec::new();
    name.extend_from_slice(&0u16.to_be_bytes());
    name.extend_from_slice(&4u16.to_be_bytes());
    name.extend_from_slice(&54u16.to_be_bytes());
    let records: [(u16, usize, usize); 4] = [
        (1, fam_u16.len(), 0),
        (2, sub_u16.len(), fam_u16.len()),
        (4, fam_u16.len(), 0),
        (6, fam_u16.len(), 0),
    ];
    for (name_id, len, off) in records {
        name.extend_from_slice(&3u16.to_be_bytes());
        name.extend_from_slice(&1u16.to_be_bytes());
        name.extend_from_slice(&0x0409u16.to_be_bytes());
        name.extend_from_slice(&name_id.to_be_bytes());
        name.extend_from_slice(&(len as u16).to_be_bytes());
        name.extend_from_slice(&(off as u16).to_be_bytes());
    }
    name.extend_from_slice(&fam_u16);
    name.extend_from_slice(&sub_u16);

    // post (32 bytes, version 3.0)
    let mut post = vec![0u8; 32];
    post[0..4].copy_from_slice(&0x00030000u32.to_be_bytes());

    let tables: [([u8; 4], Vec<u8>); 10] = [
        (*b"OS/2", os2),
        (*b"cmap", cmap),
        (*b"glyf", glyf),
        (*b"head", head),
        (*b"hhea", hhea),
        (*b"hmtx", hmtx),
        (*b"loca", loca),
        (*b"maxp", maxp),
        (*b"name", name),
        (*b"post", post),
    ];
    let num_tables = tables.len() as u16;
    let mut out = Vec::new();
    out.extend_from_slice(&0x00010000u32.to_be_bytes());
    out.extend_from_slice(&num_tables.to_be_bytes());
    out.extend_from_slice(&128u16.to_be_bytes());
    out.extend_from_slice(&3u16.to_be_bytes());
    out.extend_from_slice(&32u16.to_be_bytes());

    let mut offset = 12 + tables.len() * 16;
    for (tag, data) in &tables {
        out.extend_from_slice(tag);
        out.extend_from_slice(&checksum(data).to_be_bytes());
        out.extend_from_slice(&(offset as u32).to_be_bytes());
        out.extend_from_slice(&(data.len() as u32).to_be_bytes());
        offset += (data.len() + 3) & !3;
    }
    for (_, data) in &tables {
        out.extend_from_slice(data);
        while out.len() % 4 != 0 {
            out.push(0);
        }
    }
    out
}

/// 当全库恰有唯一精确候选且不存在任何与目标共享任一样式轴的基底字面时，
/// 构造同样式空字符探针基底驱动 `FontdbResolver::select_fallback` 直接复用 `skrifa`
/// 精确检查该单一候选是否覆盖字符 `c`（完整支持所有 OpenType / CFF / TTC 格式）。
fn single_face_covers_char(
    tier: &FontTier,
    candidate_key: FontKey,
    c: char,
    font: &usvg::Font,
) -> bool {
    let Some(&face_id) = tier.ids.get(candidate_key.0 as usize) else {
        return false;
    };
    let Some(face_info) = tier.db.face(face_id) else {
        return false;
    };
    let target_index = face_info.index;
    let probe_ttf = build_minimal_ttf(
        "__FluxdoProbe",
        face_info.weight.0,
        face_info.style,
        face_info.stretch,
        None,
    );
    tier.db
        .with_face_data(face_id, |data, _| {
            let mut tmp_db = fontdb::Database::new();
            tmp_db.load_font_data(probe_ttf);
            tmp_db.load_font_data(data.to_vec());
            let mut target_tmp_key: Option<FontKey> = None;
            let mut tmp_used = vec![FontKey(0)];
            for (i, f) in tmp_db.faces().enumerate().skip(1) {
                let k = FontKey(i as u64);
                if f.index == target_index && target_tmp_key.is_none() {
                    target_tmp_key = Some(k);
                } else {
                    tmp_used.push(k);
                }
            }
            let target_k = target_tmp_key?;
            let tmp_resolver = FontdbResolver::new(move || tmp_db);
            let found = tmp_resolver.select_fallback(c, font, &tmp_used);
            Some(found == Some(target_k))
        })
        .flatten()
        .unwrap_or(false)
}

/// 在指定字体层内优先查找同时覆盖字符 `c` 且三项样式（style / stretch / weight）
/// 与 `font` 全部精确匹配的回退字面，规避 `usvg::FontdbResolver::select_fallback`
/// 因忽略 `font` 而选中排在前面的近似字重（如 400 顶替 700）。
fn select_exact_fallback(
    tier: &FontTier,
    c: char,
    font: &usvg::Font,
    used: &[FontKey],
) -> Option<FontKey> {
    let mut excluded = Vec::new();
    let mut exact_candidates = Vec::new();
    let mut compatible_excluded_base: Option<FontKey> = None;

    for (idx, face) in tier.db.faces().enumerate() {
        let key = FontKey(idx as u64);
        if used.contains(&key) || !face_matches_style_precisely(face, font) {
            if compatible_excluded_base.is_none() && face_shares_any_style_axis(face, font) {
                compatible_excluded_base = Some(key);
            }
            excluded.push(key);
        } else {
            exact_candidates.push(key);
        }
    }

    if exact_candidates.is_empty() {
        return None;
    }

    // `FontdbResolver::select_fallback` 要求 `probe_used[0]` 对应字面与目标候选至少共享
    // style/weight/stretch 之一；优先取已在 excluded 中的兼容字面作探针基底，避免漏掉任一候选。
    let probe_base = used
        .first()
        .copied()
        .filter(|&k| {
            tier.face_for_key(k)
                .is_some_and(|f| face_shares_any_style_axis(f, font))
        })
        .or(compatible_excluded_base);

    if let Some(base) = probe_base {
        let mut probe_used = Vec::with_capacity(excluded.len() + 1);
        probe_used.push(base);
        for key in excluded {
            if key != base {
                probe_used.push(key);
            }
        }
        return tier.resolver.select_fallback(c, font, &probe_used);
    }

    // 极端兜底：全库所有非精确字面均与目标三项全异且精确候选 >= 2 时，互为基底探测。
    if exact_candidates.len() >= 2 {
        let first = exact_candidates[0];
        let mut probe_rest = Vec::with_capacity(excluded.len() + 1);
        probe_rest.push(first);
        probe_rest.extend_from_slice(&excluded);
        if let Some(found) = tier.resolver.select_fallback(c, font, &probe_rest) {
            return Some(found);
        }
        let second = exact_candidates[1];
        let mut probe_first = Vec::with_capacity(excluded.len() + exact_candidates.len());
        probe_first.push(second);
        probe_first.extend_from_slice(&excluded);
        for &cand in &exact_candidates[2..] {
            probe_first.push(cand);
        }
        return tier.resolver.select_fallback(c, font, &probe_first);
    }

    // 极端兜底：全库恰有 1 个精确候选且其他所有字面与目标三项全异时，直接检测该单一候选的字符覆盖。
    if exact_candidates.len() == 1 {
        let only = exact_candidates[0];
        if single_face_covers_char(tier, only, c, font) {
            return Some(only);
        }
    }

    None
}

fn select_fallback_in_tier(
    tier: &FontTier,
    c: char,
    font: &usvg::Font,
    used: &[FontKey],
) -> Option<FontKey> {
    if let Some(exact) = select_exact_fallback(tier, c, font, used) {
        return Some(exact);
    }
    tier.resolver.select_fallback(c, font, used)
}

impl FontResolver for TwoTierFontResolver {
    fn select_font(&self, font: &usvg::Font) -> Option<FontKey> {
        let fast = self.fast();
        if fast.loaded_full_fallback || fast_db_covers_font_precisely(&fast.db, font) {
            if let Some(key) = fast.resolver.select_font(font) {
                debug_assert_eq!(key.0 & FULL_FONT_KEY_BIT, 0);
                return Some(key);
            }
        }
        self.full()
            .resolver
            .select_font(font)
            .map(|key| FontKey(key.0 | FULL_FONT_KEY_BIT))
    }

    fn select_fallback(&self, c: char, font: &usvg::Font, used: &[FontKey]) -> Option<FontKey> {
        let mut fast_used = Vec::new();
        let mut full_used = Vec::new();
        for &key in used {
            if (key.0 & FULL_FONT_KEY_BIT) != 0 {
                full_used.push(FontKey(key.0 & !FULL_FONT_KEY_BIT));
            } else {
                fast_used.push(key);
            }
        }

        // 尚未进入全库回退阶段时，优先在快速核心库内查找精确三项样式匹配的回退字面；
        // 避免主字体字重正确但缺字时被快库近似字重（如 400 顶替 700）截胡。
        if !fast_used.is_empty() && full_used.is_empty() {
            let fast = self.fast();
            if let Some(key) = select_exact_fallback(fast, c, font, &fast_used) {
                debug_assert_eq!(key.0 & FULL_FONT_KEY_BIT, 0);
                return Some(key);
            }
            if fast.loaded_full_fallback {
                return fast.resolver.select_fallback(c, font, &fast_used);
            }
            // 快速库无精确回退：按需惰性升级到全量系统字体库，先求精确三项样式匹配，再近似回退。
            let full = self.full();
            let full_base = full.resolver.select_font(font);
            let full_base_slice = full_base.as_slice();
            if let Some(key) = select_exact_fallback(full, c, font, full_base_slice) {
                return Some(FontKey(key.0 | FULL_FONT_KEY_BIT));
            }
            if !full_base_slice.is_empty() {
                if let Some(key) = full.resolver.select_fallback(c, font, full_base_slice) {
                    return Some(FontKey(key.0 | FULL_FONT_KEY_BIT));
                }
            }
            return fast.resolver.select_fallback(c, font, &fast_used);
        }

        if full_used.is_empty() {
            return None;
        }
        select_fallback_in_tier(self.full(), c, font, &full_used)
            .map(|key| FontKey(key.0 | FULL_FONT_KEY_BIT))
    }

    fn load(&self, key: FontKey) -> Option<FontData> {
        if (key.0 & FULL_FONT_KEY_BIT) != 0 {
            self.full()
                .resolver
                .load(FontKey(key.0 & !FULL_FONT_KEY_BIT))
        } else {
            self.fast().resolver.load(key)
        }
    }
}

/// 光栅化输出。
#[derive(Debug)]
pub struct RenderedSvgRgba {
    /// Premultiplied RGBA8888 字节（与 Flutter `PixelFormat.rgba8888` 布局一致）。
    pub pixels: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub intrinsic_width: f32,
    pub intrinsic_height: f32,
}

/// 渲染错误分类。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SvgRenderError {
    InvalidArgs,
    Unsupported,
    ParseOrRender,
}

fn preload_core_latin_fonts(db: &mut fontdb::Database) {
    // Graphviz 常用 Arial。系统可将各字面放在不同的资源目录中。
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    for name in [
        "ArialMT",
        "Arial-BoldMT",
        "Arial-ItalicMT",
        "Arial-BoldItalicMT",
    ] {
        load_apple_font(db, name);
    }
    #[cfg(target_os = "windows")]
    let candidates = [
        r"C:\Windows\Fonts\segoeui.ttf",
        r"C:\Windows\Fonts\segoeuib.ttf",
        r"C:\Windows\Fonts\arial.ttf",
        r"C:\Windows\Fonts\arialbd.ttf",
        r"C:\Windows\Fonts\consola.ttf",
        r"C:\Windows\Fonts\consolab.ttf",
        r"C:\Windows\Fonts\simsun.ttc",
        r"C:\Windows\Fonts\times.ttf",
    ];

    #[cfg(target_os = "macos")]
    let candidates = [
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/HelveticaNeue.ttc",
        "/System/Library/Fonts/SFNS.ttf",
        "/System/Library/Fonts/Menlo.ttc",
        "/System/Library/Fonts/Times.ttc",
        "/System/Library/Fonts/Supplemental/Songti.ttc",
    ];

    #[cfg(target_os = "ios")]
    let candidates = [
        "/System/Library/Fonts/Core/Helvetica.ttc",
        "/System/Library/Fonts/Core/HelveticaNeue.ttc",
        "/System/Library/Fonts/CoreUI/SFUI.ttf",
        "/System/Library/Fonts/Core/Menlo.ttc",
    ];

    #[cfg(target_os = "android")]
    let candidates = [
        "/system/fonts/Roboto-Regular.ttf",
        "/system/fonts/Roboto-Bold.ttf",
        "/system/fonts/DroidSansMono.ttf",
        "/system/fonts/NotoSerif-Regular.ttf",
    ];

    #[cfg(target_os = "linux")]
    let candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
    ];

    #[cfg(not(any(
        target_os = "windows",
        target_os = "macos",
        target_os = "ios",
        target_os = "android",
        target_os = "linux"
    )))]
    let candidates: [&str; 0] = [];

    for path in candidates {
        load_file_if_exists(db, path);
    }
}

fn load_file_if_exists(db: &mut fontdb::Database, path: &str) {
    let file = Path::new(path);
    if file.is_file() {
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        load_apple_font_file(db, file);
        #[cfg(not(any(target_os = "macos", target_os = "ios")))]
        let _ = db.load_font_file(file);
    }
}

/// 通过系统字体描述符找到本机文件，不扫描系统资源目录，也不接受同名字体缺失时的替代字体。
#[cfg(any(target_os = "macos", target_os = "ios"))]
fn load_apple_font(db: &mut fontdb::Database, name: &str) {
    if let Ok(font) = core_text::font::new_from_name(name, 14.0)
        && font.postscript_name() == name
        && let Some(path) = font.url().and_then(|u| u.to_path())
    {
        load_apple_font_file(db, &path);
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn load_apple_font_file(db: &mut fontdb::Database, path: &Path) {
    let Ok(path) = path.canonicalize() else {
        return;
    };
    let system = path.starts_with("/System/Library/Fonts")
        || path.starts_with("/System/Library/AssetsV2");
    let ids = db.load_font_source(fontdb::Source::File(path));
    if system && let Some(&id) = ids.first() {
        // SAFETY: 只映射系统只读字体和按版本替换的系统资源，不映射用户可修改的文件。
        // 一个 TTC 的所有字面共享映射，避免 usvg 为每个字重重复复制整份字体。
        let _ = unsafe { db.make_shared_face_data(id) };
    }
}

fn preload_priority_cjk_fonts(db: &mut fontdb::Database) {
    // 较新的系统将苹方移入版本化资源目录。一个 TTC 包含各字重和地区字面。
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        load_apple_font(db, "PingFangSC-Regular");
        if has_family(db, "PingFang SC") {
            return;
        }
    }
    #[cfg(target_os = "windows")]
    let candidates = [
        r"C:\Windows\Fonts\msyh.ttc",
        r"C:\Windows\Fonts\msyhbd.ttc",
        r"C:\Windows\Fonts\simhei.ttf",
    ];

    #[cfg(target_os = "macos")]
    let candidates = [
        "/System/Library/Fonts/PingFang.ttc",
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
    ];

    #[cfg(target_os = "ios")]
    let candidates = [
        "/System/Library/Fonts/LanguageSupport/PingFang.ttc",
        "/System/Library/Fonts/CoreAddition/PingFang.ttc",
        "/System/Library/Fonts/Core/PingFang.ttc",
    ];

    #[cfg(target_os = "android")]
    let candidates = [
        "/system/fonts/NotoSansCJK-Regular.ttc",
        "/system/fonts/NotoSansSC-Regular.otf",
        "/system/fonts/DroidSansFallback.ttf",
    ];

    #[cfg(target_os = "linux")]
    let candidates = [
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
        "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
        "/run/host/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
        "/run/host/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
        "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
    ];

    #[cfg(not(any(
        target_os = "windows",
        target_os = "macos",
        target_os = "ios",
        target_os = "android",
        target_os = "linux"
    )))]
    let candidates: [&str; 0] = [];

    for path in candidates {
        load_file_if_exists(db, path);
    }
}

#[cfg(any(
    target_os = "android",
    target_os = "ios",
    target_os = "macos",
    target_os = "linux"
))]
fn load_dir_if_exists(db: &mut fontdb::Database, path: &str) {
    let dir = Path::new(path);
    if dir.is_dir() {
        db.load_fonts_dir(dir);
    }
}

fn load_platform_fallback_fonts(db: &mut fontdb::Database) {
    #[cfg(target_os = "android")]
    {
        // Android 上 fontdb 默认路径可能遗漏产品/厂商目录，补充扫描系统只读字体目录。
        if db.is_empty() {
            load_dir_if_exists(db, "/system/fonts");
        }
        load_dir_if_exists(db, "/system/product/fonts");
        load_dir_if_exists(db, "/product/fonts");
    }

    #[cfg(target_os = "ios")]
    {
        // iOS 沙箱允许只读访问系统字体目录，不向包内打包任何字体文件。
        for dir in [
            "/System/Library/Fonts/Core",
            "/System/Library/Fonts/CoreAddition",
            "/System/Library/Fonts/LanguageSupport",
            "/System/Library/Fonts/CoreUI",
            "/System/Library/Fonts/Supplemental",
        ] {
            load_dir_if_exists(db, dir);
        }
    }

    #[cfg(target_os = "macos")]
    {
        if !has_family(db, "PingFang SC") {
            load_dir_if_exists(db, "/System/Library/Fonts/Supplemental");
        }
    }

    #[cfg(target_os = "linux")]
    {
        // 兼容 Flatpak 沙箱与精简 Linux 发行版：即使容器内已有少量西文字体，
        // 若缺少宿主 CJK 字体仍补充扫描宿主挂载目录。
        if db.is_empty() {
            for dir in [
                "/usr/share/fonts",
                "/usr/local/share/fonts",
                "/run/host/fonts",
                "/run/host/user-fonts",
            ] {
                load_dir_if_exists(db, dir);
            }
        } else if first_available_family(
            db,
            &[
                "Noto Sans CJK SC",
                "Noto Sans SC",
                "Source Han Sans SC",
                "WenQuanYi Micro Hei",
                "WenQuanYi Zen Hei",
            ],
        )
        .is_none()
        {
            for dir in ["/run/host/fonts", "/run/host/user-fonts"] {
                load_dir_if_exists(db, dir);
            }
        }
    }

    #[cfg(not(any(
        target_os = "android",
        target_os = "ios",
        target_os = "macos",
        target_os = "linux"
    )))]
    {
        let _ = db;
    }
}

fn has_family(db: &fontdb::Database, family: &str) -> bool {
    db.faces().any(|face| {
        face.families
            .iter()
            .any(|(name, _)| name.eq_ignore_ascii_case(family))
    })
}

fn first_available_family<'a>(db: &fontdb::Database, candidates: &[&'a str]) -> Option<&'a str> {
    candidates.iter().copied().find(|name| has_family(db, name))
}

fn configure_generic_families(db: &mut fontdb::Database) {
    if db.is_empty() {
        return;
    }

    #[cfg(target_os = "windows")]
    let (sans, serif, mono) = (
        &[
            "Microsoft YaHei",
            "Microsoft YaHei UI",
            "Segoe UI",
            "Arial",
            "SimHei",
        ][..],
        &["SimSun", "Georgia", "Times New Roman"][..],
        &["Consolas", "Courier New"][..],
    );

    #[cfg(target_os = "macos")]
    let (sans, serif, mono) = (
        &[
            "PingFang SC",
            "Hiragino Sans GB",
            "Heiti SC",
            "Helvetica Neue",
            "Helvetica",
            "Arial",
        ][..],
        &["Songti SC", "Georgia", "Times New Roman"][..],
        &["SF Mono", "Menlo", "Monaco", "Courier New"][..],
    );

    #[cfg(target_os = "ios")]
    let (sans, serif, mono) = (
        &[
            "PingFang SC",
            "Hiragino Sans GB",
            "Heiti SC",
            "Helvetica Neue",
            "Helvetica",
            "Arial",
        ][..],
        &["Songti SC", "Georgia", "Times New Roman"][..],
        &["Menlo", "Courier New"][..],
    );

    #[cfg(target_os = "android")]
    let (sans, serif, mono) = (
        &[
            "Noto Sans CJK SC",
            "Noto Sans SC",
            "MiSans",
            "HarmonyOS Sans SC",
            "Droid Sans Fallback",
            "Roboto",
            "Noto Sans",
        ][..],
        &["Noto Serif CJK SC", "Noto Serif", "Droid Serif"][..],
        &["Droid Sans Mono", "Roboto Mono", "Cutive Mono"][..],
    );

    #[cfg(target_os = "linux")]
    let (sans, serif, mono) = (
        &[
            "Noto Sans CJK SC",
            "Noto Sans SC",
            "Source Han Sans SC",
            "WenQuanYi Micro Hei",
            "WenQuanYi Zen Hei",
            "Noto Sans",
            "DejaVu Sans",
            "Liberation Sans",
        ][..],
        &["Noto Serif CJK SC", "Noto Serif", "DejaVu Serif", "Liberation Serif"][..],
        &["Noto Sans Mono", "DejaVu Sans Mono", "Liberation Mono"][..],
    );

    #[cfg(not(any(
        target_os = "windows",
        target_os = "macos",
        target_os = "ios",
        target_os = "android",
        target_os = "linux"
    )))]
    let (sans, serif, mono): (&[&str], &[&str], &[&str]) = (&[], &[], &[]);

    if let Some(name) = first_available_family(db, sans) {
        db.set_sans_serif_family(name);
    }
    if let Some(name) = first_available_family(db, serif) {
        db.set_serif_family(name);
    }
    if let Some(name) = first_available_family(db, mono) {
        db.set_monospace_family(name);
    }
}

/// 扫描 SVG 原始字节中是否包含 `<foreignObject` 标签（忽略 XML 注释与 CDATA，大小写不敏感）。
pub fn contains_foreign_object(bytes: &[u8]) -> bool {
    const TARGET: &[u8] = b"foreignobject";
    let len = bytes.len();
    let mut i = 0;

    while i < len {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        // 跳过 XML 注释 <!-- ... -->
        if i + 4 <= len && &bytes[i..i + 4] == b"<!--" {
            i += 4;
            while i + 3 <= len {
                if &bytes[i..i + 3] == b"-->" {
                    i += 3;
                    break;
                }
                i += 1;
            }
            continue;
        }
        // 跳过 CDATA 区块 <![CDATA[ ... ]]>
        if i + 9 <= len && &bytes[i..i + 9] == b"<![CDATA[" {
            i += 9;
            while i + 3 <= len {
                if &bytes[i..i + 3] == b"]]>" {
                    i += 3;
                    break;
                }
                i += 1;
            }
            continue;
        }
        i += 1;
        // 跳过命名空间前缀（例如 `<svg:foreignObject>`）
        let mut tag_start = i;
        while i < len {
            let b = bytes[i];
            if b == b':' {
                tag_start = i + 1;
            } else if !b.is_ascii_alphanumeric() && b != b'-' && b != b'_' {
                break;
            }
            i += 1;
        }
        let tag = &bytes[tag_start..i];
        if tag.len() == TARGET.len() && tag.eq_ignore_ascii_case(TARGET) {
            return true;
        }
    }
    false
}

/// 根据固有尺寸与最大约束计算最终渲染像素尺寸（保持宽高比并限制总像素数）。
fn compute_target_size(
    intrinsic_w: f32,
    intrinsic_h: f32,
    max_width: u32,
    max_height: u32,
) -> Option<(u32, u32)> {
    if !intrinsic_w.is_finite()
        || !intrinsic_h.is_finite()
        || intrinsic_w <= 0.0
        || intrinsic_h <= 0.0
    {
        return None;
    }

    let max_w = max_width.clamp(1, MAX_DIMENSION) as f64;
    let max_h = max_height.clamp(1, MAX_DIMENSION) as f64;
    let w = intrinsic_w as f64;
    let h = intrinsic_h as f64;

    // 按 max_w / max_h 盒内等比适配（contain），兼顾小 viewBox 在高分屏上高清渲染。
    let scale = (max_w / w).min(max_h / h);
    let mut out_w = (w * scale).round().max(1.0) as u64;
    let mut out_h = (h * scale).round().max(1.0) as u64;

    out_w = out_w.min(MAX_DIMENSION as u64);
    out_h = out_h.min(MAX_DIMENSION as u64);

    if out_w.saturating_mul(out_h) > MAX_TOTAL_PIXELS {
        let down = (MAX_TOTAL_PIXELS as f64 / (out_w * out_h) as f64).sqrt();
        out_w = ((out_w as f64 * down).floor() as u64).max(1);
        out_h = ((out_h as f64 * down).floor() as u64).max(1);
    }

    Some((out_w as u32, out_h as u32))
}

/// 将静态 SVG 字节光栅化为 premultiplied RGBA8888 像素缓冲。
pub fn render_svg_to_rgba(
    svg_bytes: &[u8],
    max_width: u32,
    max_height: u32,
) -> Result<RenderedSvgRgba, SvgRenderError> {
    render_svg_to_rgba_with_resolver(svg_bytes, max_width, max_height, &GLOBAL_FONT_RESOLVER)
}

fn render_svg_to_rgba_with_resolver(
    svg_bytes: &[u8],
    max_width: u32,
    max_height: u32,
    font_resolver: &dyn FontResolver,
) -> Result<RenderedSvgRgba, SvgRenderError> {
    if svg_bytes.is_empty() || svg_bytes.len() > MAX_SVG_INPUT_BYTES {
        return Err(SvgRenderError::InvalidArgs);
    }
    if max_width == 0 || max_height == 0 {
        return Err(SvgRenderError::InvalidArgs);
    }
    if contains_foreign_object(svg_bytes) {
        return Err(SvgRenderError::Unsupported);
    }

    let mut options = usvg::Options::default();
    // 绝不从文件系统解析相对路径或 file:// 外链资源，只允许内联 data: URI。
    options.resources_dir = None;
    // 默认无衬线族（代替 usvg 默认的 Times New Roman），避免无 font-family 中文丢失或退化。
    options.font_family = "sans-serif".to_owned();
    let resolvers = Resolvers {
        image_href: ImageHrefResolver {
            resolve_data: ImageHrefResolver::default_data_resolver(),
            resolve_string: Box::new(|_, _, _| None),
        },
        font: font_resolver,
    };

    let tree = usvg::Tree::from_data(svg_bytes, &options, &resolvers)
        .map_err(|_| SvgRenderError::ParseOrRender)?;

    let size = tree.size();
    let intrinsic_width = size.width();
    let intrinsic_height = size.height();
    let (target_w, target_h) =
        compute_target_size(intrinsic_width, intrinsic_height, max_width, max_height)
            .ok_or(SvgRenderError::ParseOrRender)?;

    let mut pixmap =
        tiny_skia::Pixmap::new(target_w, target_h).ok_or(SvgRenderError::ParseOrRender)?;

    let scale_x = target_w as f32 / intrinsic_width;
    let scale_y = target_h as f32 / intrinsic_height;
    let transform = tiny_skia::Transform::from_scale(scale_x, scale_y);

    resvg::render(&tree, transform, &mut pixmap.as_mut());

    Ok(RenderedSvgRgba {
        pixels: pixmap.take(),
        width: target_w,
        height: target_h,
        intrinsic_width,
        intrinsic_height,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_basic_rect_with_expected_rgba_pixels() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 10" width="20" height="10">
            <rect width="20" height="10" fill="#ff0000"/>
        </svg>"##;
        let out = render_svg_to_rgba(svg, 40, 40).expect("render should succeed");
        assert_eq!(out.width, 40);
        assert_eq!(out.height, 20);
        assert!((out.intrinsic_width - 20.0).abs() < 0.01);
        assert!((out.intrinsic_height - 10.0).abs() < 0.01);
        assert_eq!(out.pixels.len(), (40 * 20 * 4) as usize);
        // 中心像素应为不透明纯红 (255, 0, 0, 255)
        let center = ((10 * 40 + 20) * 4) as usize;
        assert_eq!(&out.pixels[center..center + 4], &[255, 0, 0, 255]);
    }

    #[test]
    fn renders_svg_filter_and_system_font_text() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 80" width="240" height="80">
            <defs>
              <filter id="blur"><feGaussianBlur stdDeviation="2"/></filter>
            </defs>
            <rect x="8" y="8" width="224" height="64" rx="8" fill="#1e88e5" filter="url(#blur)"/>
            <text x="24" y="48" font-size="24" font-family="sans-serif" fill="#ffffff">Hello FluxDO</text>
        </svg>"##;
        let out = render_svg_to_rgba(svg, 480, 160).expect("render with filter & text should succeed");
        assert_eq!(out.width, 480);
        assert_eq!(out.height, 160);
        let visible_pixels = out.pixels.chunks_exact(4).filter(|px| px[3] > 16).count();
        assert!(visible_pixels > 1000, "expected visible rendered pixels, got {visible_pixels}");
    }

    #[test]
    fn rejects_foreign_object_with_unsupported_for_fallback() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50">
            <foreignObject width="100" height="50"><div xmlns="http://www.w3.org/1999/xhtml">hi</div></foreignObject>
        </svg>"##;
        assert_eq!(
            render_svg_to_rgba(svg, 100, 50).unwrap_err(),
            SvgRenderError::Unsupported
        );
    }

    #[test]
    fn ignores_foreign_object_inside_xml_comments() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">
            <!-- <foreignObject>commented out</foreignObject> -->
            <rect width="20" height="20" fill="#00ff00"/>
        </svg>"##;
        let out = render_svg_to_rgba(svg, 20, 20).expect("comment should not trigger unsupported");
        assert_eq!(&out.pixels[0..4], &[0, 255, 0, 255]);
    }

    #[test]
    fn clamps_oversized_dimensions_safely() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" width="10000" height="10000">
            <rect width="10000" height="10000" fill="#123456"/>
        </svg>"##;
        let out = render_svg_to_rgba(svg, 99999, 99999).expect("clamped render should succeed");
        assert!(out.width <= MAX_DIMENSION);
        assert!(out.height <= MAX_DIMENSION);
        assert!((out.width as u64) * (out.height as u64) <= MAX_TOTAL_PIXELS);
    }

    #[test]
    fn rejects_empty_and_invalid_svg() {
        assert_eq!(
            render_svg_to_rgba(b"", 100, 100).unwrap_err(),
            SvgRenderError::InvalidArgs
        );
        assert_eq!(
            render_svg_to_rgba(b"<not-svg>", 100, 100).unwrap_err(),
            SvgRenderError::ParseOrRender
        );
    }

    #[test]
    fn renders_cjk_text_with_system_fonts() {
        let svg = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 60" width="240" height="60">
            <text x="12" y="42" font-size="28" font-family="sans-serif" fill="#000000">中文系统字体测试</text>
        </svg>"##;
        let out = render_svg_to_rgba(svg.as_bytes(), 240, 60).expect("CJK text render should succeed");
        let inked = out.pixels.chunks_exact(4).filter(|px| px[3] > 16).count();
        assert!(inked > 200, "expected CJK glyph pixels via system fonts, got {inked}");
    }

    #[test]
    fn renders_cjk_without_font_family_and_with_latin_or_system_ui_fallback() {
        let no_family = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 50" width="200" height="50">
            <text x="8" y="36" font-size="24" fill="#000000">默认字体岚测</text>
        </svg>"##;
        let out1 = render_svg_to_rgba(no_family.as_bytes(), 200, 50).expect("no-family CJK should succeed");
        let inked1 = out1.pixels.chunks_exact(4).filter(|px| px[3] > 16).count();
        assert!(inked1 > 120, "expected default font CJK glyphs, got {inked1}");

        let mixed = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 60" width="240" height="60">
            <text x="8" y="38" font-size="24" font-family="Bahnschrift, Arial, sans-serif" fill="#000000">CS-07 · 岚</text>
        </svg>"##;
        let out2 = render_svg_to_rgba(mixed.as_bytes(), 240, 60).expect("mixed Latin/CJK should succeed");
        let inked2 = out2.pixels.chunks_exact(4).filter(|px| px[3] > 16).count();
        assert!(inked2 > 120, "expected mixed Latin/CJK glyphs, got {inked2}");

        let system_ui = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 260 60" width="260" height="60">
            <text x="8" y="42" font-size="28" font-weight="900" font-family="system-ui, -apple-system, sans-serif" fill="#000000">雲脊驛遞</text>
        </svg>"##;
        let out3 = render_svg_to_rgba(system_ui.as_bytes(), 260, 60).expect("system-ui TC should succeed");
        let inked3 = out3.pixels.chunks_exact(4).filter(|px| px[3] > 16).count();
        assert!(inked3 > 150, "expected system-ui TC glyphs, got {inked3}");
    }

    #[test]
    fn ignores_foreign_object_inside_cdata() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">
            <style><![CDATA[/* <foreignObject> */]]></style>
            <rect width="20" height="20" fill="#00ff00"/>
        </svg>"##;
        assert!(!contains_foreign_object(svg));
        let out = render_svg_to_rgba(svg, 20, 20).expect("CDATA should not trigger unsupported");
        assert_eq!(&out.pixels[0..4], &[0, 255, 0, 255]);
    }

    #[test]
    fn ignores_external_local_image_href() {
        let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40">
            <rect width="40" height="40" fill="#102030"/>
            <image href="file:///etc/passwd" width="40" height="40"/>
        </svg>"##;
        let out = render_svg_to_rgba(svg, 40, 40).expect("render should succeed without reading local files");
        assert_eq!(&out.pixels[0..4], &[0x10, 0x20, 0x30, 0xff]);
    }

    #[test]
    #[cfg(target_os = "macos")]
    fn diagram_font_families_stay_in_fast_tier() {
        let resolver = TwoTierFontResolver::new();
        for family in ["Arial", "Times,serif", "sans-serif"] {
            let text = format!(
                r#"<svg xmlns="http://www.w3.org/2000/svg" width="220" height="60">
                   <text x="4" y="23" font-family="{family}">编辑 Post</text>
                   <text x="4" y="48" font-family="Arial" font-weight="bold">用户 User</text>
                   </svg>"#
            );
            let out = render_svg_to_rgba_with_resolver(text.as_bytes(), 220, 60, &resolver)
                .expect("diagram labels");
            assert!(out.pixels.chunks_exact(4).any(|p| p[3] != 0));
            assert_eq!(resolver.full_load_count(), 0, "{family}");
        }
        assert_eq!(resolver.fast_load_count(), 1);
    }

    #[test]
    fn two_tier_font_resolver_is_lazy_for_textless_svg_and_upgrades_on_demand() {
        let resolver = TwoTierFontResolver::new();

        // 1. 首张无文本 SVG：零次字体文件打开（快库、全库均不初始化）。
        let textless = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40" width="40" height="40">
            <rect width="40" height="40" fill="#22c55e"/>
        </svg>"##;
        let out_textless =
            render_svg_to_rgba_with_resolver(textless, 40, 40, &resolver).expect("textless ok");
        assert_eq!(out_textless.width, 40);
        assert_eq!(resolver.fast_load_count(), 0);
        assert_eq!(resolver.full_load_count(), 0);

        // 2. 常规中英文无衬线 SVG：只触发快速核心库，不扫描全盘系统字体。
        let common_text = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 220 50" width="220" height="50">
            <text x="8" y="34" font-size="22" font-family="sans-serif" fill="#000000">FluxDO 常规中文</text>
        </svg>"##;
        let before_full =
            render_svg_to_rgba_with_resolver(common_text.as_bytes(), 220, 50, &resolver)
                .expect("common text ok");
        assert!(
            before_full.pixels.chunks_exact(4).filter(|p| p[3] > 16).count() > 120
        );
        assert_eq!(resolver.fast_load_count(), 1);
        assert_eq!(resolver.full_load_count(), 0);

        // 3. 斜体或显式未收录字体：按需惰性升级全量字体库，且不破坏常规图渲染确定性。
        let italic_or_custom = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 220 50" width="220" height="50">
            <text x="8" y="34" font-size="22" font-style="italic" font-family="Georgia, serif" fill="#000000">Italic Check</text>
        </svg>"##;
        let italic_out =
            render_svg_to_rgba_with_resolver(italic_or_custom.as_bytes(), 220, 50, &resolver)
                .expect("italic text ok");
        assert!(
            italic_out.pixels.chunks_exact(4).filter(|p| p[3] > 16).count() > 80
        );
        assert_eq!(resolver.full_load_count(), 1);

        // 4. 全库加载后重新渲染同一张常规图文，像素字节与触发全库前必须完全一致。
        let after_full =
            render_svg_to_rgba_with_resolver(common_text.as_bytes(), 220, 50, &resolver)
                .expect("common text deterministic ok");
        assert_eq!(before_full.pixels, after_full.pixels);
    }

    #[test]
    fn two_tier_font_resolver_upgrades_on_fallback_missing_glyph() {
        // 构造固定字体集：快库仅载入西文字体（不含中文），全库载入系统字体（含中文）。
        let mut latin_only_db = fontdb::Database::new();
        preload_core_latin_fonts(&mut latin_only_db);
        // 移除可能带 CJK 字形的衬线文件，确保快库纯粹不含汉字。
        let cjk_ids: Vec<fontdb::ID> = latin_only_db
            .faces()
            .filter(|f| {
                f.families.iter().any(|(n, _)| {
                    n.eq_ignore_ascii_case("SimSun")
                        || n.eq_ignore_ascii_case("NSimSun")
                        || n.eq_ignore_ascii_case("Songti SC")
                })
            })
            .map(|f| f.id)
            .collect();
        for id in cjk_ids {
            latin_only_db.remove_face(id);
        }
        configure_generic_families(&mut latin_only_db);

        let mut full_db = fontdb::Database::new();
        preload_priority_cjk_fonts(&mut full_db);
        full_db.load_system_fonts();
        load_platform_fallback_fonts(&mut full_db);
        configure_generic_families(&mut full_db);

        let resolver = TwoTierFontResolver::from_dbs_for_test(latin_only_db, full_db);

        // 1. 仅含单个汉字（不含 ASCII）：若回退未触发全库，则整幅图非透明像素必为 0。
        let cjk_only = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 60" width="80" height="60">
            <text x="12" y="44" font-size="32" font-family="sans-serif" fill="#000000">汉</text>
        </svg>"##;
        let out = render_svg_to_rgba_with_resolver(cjk_only.as_bytes(), 80, 60, &resolver)
            .expect("cjk fallback render ok");
        let inked = out.pixels.chunks_exact(4).filter(|p| p[3] > 16).count();
        assert!(inked > 50, "expected fallback CJK glyph pixels, got {inked}");

        // 2. 主字体精确字重校验（无条件执行）：从快库显式剔除任何 weight=600 face，
        // 断言请求 font-weight="600" 时绝不用邻近 700 顶替，必须路由至全量字体库。
        let mut fast_weight_db = fontdb::Database::new();
        preload_core_latin_fonts(&mut fast_weight_db);
        let weight_600_ids: Vec<fontdb::ID> = fast_weight_db
            .faces()
            .filter(|f| f.weight == fontdb::Weight(600))
            .map(|f| f.id)
            .collect();
        for id in weight_600_ids {
            fast_weight_db.remove_face(id);
        }
        configure_generic_families(&mut fast_weight_db);
        let mut full_weight_db = fontdb::Database::new();
        preload_priority_cjk_fonts(&mut full_weight_db);
        full_weight_db.load_system_fonts();
        load_platform_fallback_fonts(&mut full_weight_db);
        configure_generic_families(&mut full_weight_db);

        let weight_resolver =
            TwoTierFontResolver::from_dbs_for_test(fast_weight_db, full_weight_db);
        let mut opts = usvg::Options::default();
        opts.font_family = "sans-serif".to_owned();
        let weight_svg = r##"<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">
            <text x="4" y="24" font-size="16" font-weight="600" font-family="sans-serif">Hi</text>
        </svg>"##;
        let tree = usvg::Tree::from_str(
            weight_svg,
            &opts,
            &Resolvers {
                image_href: ImageHrefResolver::default(),
                font: &weight_resolver,
            },
        )
        .expect("parse weight svg");
        let mut checked_primary = false;
        for node in tree.root().children() {
            if let usvg::Node::Text(text) = node {
                for chunk in text.chunks() {
                    for span in chunk.spans() {
                        let key = weight_resolver
                            .select_font(span.font())
                            .expect("font key");
                        assert_ne!(
                            key.0 & FULL_FONT_KEY_BIT,
                            0,
                            "快库缺失精确字重 600 时必须路由至全量字体库"
                        );
                        checked_primary = true;
                    }
                }
            }
        }
        assert!(checked_primary, "should inspect at least one text span");
    }

    #[test]
    fn two_tier_font_resolver_exact_fallback_with_memory_fixtures() {
        // 纯内存 TTF 夹具独立验证（零宿主系统字体依赖，适用于任意精简 CI 容器）：
        // 1. 全库中 400 排在 700 之前时，请求 700 回退必须精确命中 FixtureCjkBold(700)；
        // 2. 全库恰有 1 个精确候选且与已用主字体三项样式（style/stretch/weight）全异时仍可命中不漏字；
        // 3. 全库无精确字重（600）时安全降级近似回退不返回 None。
        let latin_bold = build_minimal_ttf(
            "FixtureLatin",
            700,
            fontdb::Style::Normal,
            fontdb::Stretch::Normal,
            Some('A' as u32),
        );
        let cjk_regular = build_minimal_ttf(
            "FixtureCjkReg",
            400,
            fontdb::Style::Normal,
            fontdb::Stretch::Normal,
            Some('汉' as u32),
        );
        let cjk_bold = build_minimal_ttf(
            "FixtureCjkBold",
            700,
            fontdb::Style::Normal,
            fontdb::Stretch::Normal,
            Some('汉' as u32),
        );

        let mut fast_fb_db = fontdb::Database::new();
        fast_fb_db.load_font_data(latin_bold.clone());
        fast_fb_db.load_font_data(cjk_regular.clone());
        assert_eq!(fast_fb_db.len(), 2, "fast fixture db should load 2 TTF faces");
        fast_fb_db.set_sans_serif_family("FixtureLatin");
        fast_fb_db.set_serif_family("FixtureLatin");

        let mut full_fb_db = fontdb::Database::new();
        // 刻意将 400 字面排在 700 字面之前，验证全库回退必须优先精确命中 700 而非首个 400。
        full_fb_db.load_font_data(cjk_regular);
        full_fb_db.load_font_data(cjk_bold.clone());
        full_fb_db.load_font_data(latin_bold);
        assert_eq!(full_fb_db.len(), 3, "full fixture db should load 3 TTF faces");
        full_fb_db.set_sans_serif_family("FixtureLatin");
        full_fb_db.set_serif_family("FixtureLatin");

        let fb_resolver = TwoTierFontResolver::from_dbs_for_test(fast_fb_db, full_fb_db);
        let mut opts = usvg::Options::default();
        opts.font_family = "FixtureLatin".to_owned();
        let fb_svg = r##"<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">
            <text x="4" y="24" font-size="16" font-weight="700" font-family="FixtureLatin">A</text>
            <text x="4" y="36" font-size="16" font-weight="600" font-family="FixtureLatin">A</text>
        </svg>"##;
        let fb_tree = usvg::Tree::from_str(
            fb_svg,
            &opts,
            &Resolvers {
                image_href: ImageHrefResolver::default(),
                font: &fb_resolver,
            },
        )
        .expect("parse fallback fixture svg");
        let mut checked_exact_700 = false;
        let mut checked_approx_600 = false;
        for node in fb_tree.root().children() {
            if let usvg::Node::Text(text) = node {
                for chunk in text.chunks() {
                    for span in chunk.spans() {
                        if span.font().weight() == 700 {
                            let base_key = fb_resolver
                                .select_font(span.font())
                                .expect("primary 700 key");
                            assert_eq!(
                                base_key.0 & FULL_FONT_KEY_BIT,
                                0,
                                "快库已含 FixtureLatin 700，主字体应命中快库"
                            );
                            let fb_key = fb_resolver
                                .select_fallback('汉', span.font(), &[base_key])
                                .expect("fallback key for CJK bold");
                            assert_ne!(
                                fb_key.0 & FULL_FONT_KEY_BIT,
                                0,
                                "快库仅含 CJK 400 时必须升级全量字体库"
                            );
                            let chosen = fb_resolver
                                .face_for_key_for_test(fb_key)
                                .expect("chosen fallback face info");
                            assert_eq!(chosen.weight, fontdb::Weight(700));
                            assert_eq!(chosen.style, fontdb::Style::Normal);
                            assert_eq!(chosen.stretch, fontdb::Stretch::Normal);
                            assert!(
                                chosen
                                    .families
                                    .iter()
                                    .any(|(name, _)| name == "FixtureCjkBold"),
                                "全库中 400 排在 700 之前时仍必须选中精确匹配 700 的 FixtureCjkBold，实际: {:?}",
                                chosen.families
                            );
                            checked_exact_700 = true;

                            // 2. 全库恰有 1 个精确候选且与已用主字体三项全异（Italic/Condensed/400 vs Normal/Normal/700）：
                            let disjoint_base = build_minimal_ttf(
                                "DisjointPrimary",
                                400,
                                fontdb::Style::Italic,
                                fontdb::Stretch::Condensed,
                                Some('A' as u32),
                            );
                            let mut fast_single_db = fontdb::Database::new();
                            fast_single_db.load_font_data(disjoint_base.clone());
                            fast_single_db.set_sans_serif_family("DisjointPrimary");
                            fast_single_db.set_serif_family("DisjointPrimary");

                            let mut full_single_db = fontdb::Database::new();
                            full_single_db.load_font_data(disjoint_base);
                            full_single_db.load_font_data(cjk_bold.clone());
                            full_single_db.set_sans_serif_family("DisjointPrimary");
                            full_single_db.set_serif_family("DisjointPrimary");
                            assert_eq!(full_single_db.len(), 2);

                            let single_resolver = TwoTierFontResolver::from_dbs_for_test(
                                fast_single_db,
                                full_single_db,
                            );
                            let full_disjoint_key = FontKey(0 | FULL_FONT_KEY_BIT);
                            let only_fb = single_resolver
                                .select_fallback('汉', span.font(), &[full_disjoint_key])
                                .expect("唯一与主字体三项全异的精确候选必须命中而非漏字");
                            let only_face = single_resolver
                                .face_for_key_for_test(only_fb)
                                .expect("single exact fallback face");
                            assert_eq!(only_face.weight, fontdb::Weight(700));
                            assert_eq!(only_face.style, fontdb::Style::Normal);
                            assert_eq!(only_face.stretch, fontdb::Stretch::Normal);
                            assert!(
                                only_face
                                    .families
                                    .iter()
                                    .any(|(name, _)| name == "FixtureCjkBold")
                            );
                            // 确实不覆盖的字符应返回 None，避免假阳性。
                            assert!(
                                single_resolver
                                    .select_fallback('字', span.font(), &[full_disjoint_key])
                                    .is_none()
                            );
                        } else if span.font().weight() == 600 {
                            // 3. 全库无 600 字面时，应路由全库并安全降级到近似字面，不返回 None。
                            let base_key = fb_resolver
                                .select_font(span.font())
                                .expect("primary 600 fallback key");
                            assert_ne!(base_key.0 & FULL_FONT_KEY_BIT, 0);
                            let fb_key = fb_resolver
                                .select_fallback('汉', span.font(), &[base_key])
                                .expect("approx fallback key for 600");
                            assert_ne!(fb_key.0 & FULL_FONT_KEY_BIT, 0);
                            checked_approx_600 = true;
                        }
                    }
                }
            }
        }
        assert!(checked_exact_700, "should verify exact 700 & single disjoint fallback face");
        assert!(checked_approx_600, "should verify approx 600 fallback");
    }
}
