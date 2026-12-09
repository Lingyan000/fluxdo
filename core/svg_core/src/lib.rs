//! FluxDO 复杂静态 SVG 后台光栅化核心（基于 `resvg`）。
//!
//! 职责：
//! - 将复杂静态 SVG 字节在原生线程光栅化为 premultiplied RGBA8888 像素缓冲，
//!   直接喂给 Flutter `ui.decodeImageFromPixels(PixelFormat.rgba8888)`；
//! - 复用平台系统字体（通过 `fontdb` 懒加载一次并跨调用共享），不在安装包内嵌字体；
//! - 禁止读取外部本地文件/网络资源，对 `<foreignObject>` 等不支持特性返回显式错误，
//!   由宿主自动回退到矢量管线。

use std::path::Path;
use std::sync::OnceLock;

use resvg::tiny_skia;
use resvg::usvg::{self, FontdbResolver, ImageHrefResolver, Resolvers, fontdb};

/// 单次 SVG 输入最大字节数（16 MB）。
const MAX_SVG_INPUT_BYTES: usize = 16 * 1024 * 1024;
/// 输出单边最大像素。
const MAX_DIMENSION: u32 = 4096;
/// 输出最大像素总数（64 MB RGBA）。
const MAX_TOTAL_PIXELS: u64 = 16 * 1024 * 1024;

/// 进程级懒初始化系统字体解析器（首次渲染含 `<text>` 的 SVG 时才触发一次扫描，
/// memmap-fonts 避免将大字体整体拷入堆内存）。
static FONT_RESOLVER: OnceLock<FontdbResolver> = OnceLock::new();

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

fn system_font_resolver() -> &'static FontdbResolver {
    FONT_RESOLVER.get_or_init(|| {
        FontdbResolver::new(|| {
            let mut db = fontdb::Database::new();
            // 先置入平台首选无衬线 CJK 系统字体，使 fontdb 在西文字体缺汉字回退时
            // 首个遍历即 O(1) 命中高质量系统 CJK 字体，避免全库扫描上百个字体或落入冷门字体。
            preload_priority_cjk_fonts(&mut db);
            db.load_system_fonts();
            load_platform_fallback_fonts(&mut db);
            configure_generic_families(&mut db);
            db
        })
    })
}

fn load_file_if_exists(db: &mut fontdb::Database, path: &str) {
    let file = Path::new(path);
    if file.is_file() {
        let _ = db.load_font_file(file);
    }
}

fn preload_priority_cjk_fonts(db: &mut fontdb::Database) {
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
        font: system_font_resolver(),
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
}
