//! 帖子与编辑器的本地 DOT 排版。只输出 SVG，由宿主的静态光栅化服务消费。

pub use graphviz_pure::CancelToken;
use graphviz_pure::{Limits, render_dot};
use std::borrow::Cow;
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use unicode_width::UnicodeWidthChar;

static DISABLE_FILES: OnceLock<()> = OnceLock::new();

/// 解析器按 UTF-8 字节计数，兼容编辑器最多 50000 个 UTF-16 码元。
pub const MAX_INPUT_BYTES: usize = 150_000;

// 当前上游的 estimate_text_width_1pt 对每个非 ASCII 字节按一个空格计宽。
// 默认 Times 的空格是 1/4 em，三个字节的汉字会丢失 1/4 em，长标签直接越界。
// 仅排版期间把这些宽字符一一映射到四字节的补充私用区，保持节点引用、HTML
// 表格和端口关系不变。原文已使用该区时不转换。上游支持字体度量后可移除。
const PRIVATE_PLANE: u32 = 0xf0000;

fn is_wide(c: char) -> bool {
    c.len_utf8() == 3 && c.width() == Some(2)
}

fn layout_text(source: &str) -> Cow<'_, str> {
    if source.is_ascii()
        || !source.chars().any(is_wide)
        || source.contains(|c| matches!(c, '\u{f0000}'..='\u{ffffd}'))
    {
        return Cow::Borrowed(source);
    }
    Cow::Owned(
        source
            .chars()
            .map(|c| {
                if is_wide(c) {
                    char::from_u32(PRIVATE_PLANE + c as u32).unwrap_or(c)
                } else {
                    c
                }
            })
            .collect(),
    )
}

fn restore_text(text: String, projected: bool) -> String {
    if !projected {
        return text;
    }
    text.chars()
        .map(|c| match c {
            '\u{f0000}'..='\u{ffffd}' => char::from_u32(c as u32 - PRIVATE_PLANE)
                .filter(|&original| is_wide(original))
                .unwrap_or(c),
            _ => c,
        })
        .collect()
}

/// 通过库内建的检查点限制解析、布局和输出，避免仅在 Dart 侧丢弃超时结果。
pub fn render(source: &str, engine: &str, cancel: &CancelToken) -> Result<String, String> {
    if source.len() > MAX_INPUT_BYTES {
        return Err(String::new());
    }
    DISABLE_FILES.get_or_init(|| {
        // 禁用 image、shapefile 和 HTML IMG 等本地文件探测。只影响此库，不改进程环境。
        graphviz_pure_core::usershape::set_server_name(Some("fluxdo"));
    });
    let source = layout_text(source);
    let projected = matches!(source, Cow::Owned(_));
    let result = Limits::new()
        .max_input_bytes((MAX_INPUT_BYTES / 3 * 4) as u64)
        .max_nodes(1024)
        .max_edges(4096)
        .max_steps(10_000_000)
        .max_allocation(32 << 20)
        .deadline(Instant::now() + Duration::from_secs(10))
        .cancel_token(cancel.clone())
        .run(|| render_dot(&source, engine, "svg"))
        .map_err(|err| restore_text(err.to_string().chars().take(320).collect(), projected))?;
    let svg = result.into_output();
    if svg.len() > 8 << 20 {
        return Err(String::new());
    }
    Ok(restore_text(svg, projected))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wide_labels_fit_without_changing_ids_text_or_table_markup() {
        let label = "先保存到我的草稿箱里再预览效果";
        let source = format!(r#"digraph {{ "{label}" [shape=box] }}"#);
        let svg = render(&source, "dot", &CancelToken::new()).unwrap();
        let width: f64 = svg
            .split_once("viewBox=\"")
            .unwrap()
            .1
            .split_whitespace()
            .nth(2)
            .unwrap()
            .parse()
            .unwrap();
        assert!(width >= label.chars().count() as f64 * 14.0 + 16.0);
        assert!(svg.contains(&format!(">{label}</text>")));
        let table = r#"digraph { 草稿 [label=<<TABLE><TR><TD PORT="作者">用户 User</TD></TR></TABLE>>]; 草稿:作者 -> "发布🚀" }"#;
        let svg = render(table, "dot", &CancelToken::new()).unwrap();
        for s in ["草稿", "用户 User", "发布🚀", r#"class="edge""#] {
            assert!(svg.contains(s), "{s}");
        }
        assert_eq!(layout_text("中文\u{f1234}"), "中文\u{f1234}");
    }

    #[test]
    fn discourse_layouts_and_labels() {
        let source = r#"digraph { a [label="草稿"]; a -> b [label="通过"]; }"#;
        for engine in ["dot", "neato", "circo", "fdp", "osage", "twopi"] {
            let svg = render(source, engine, &CancelToken::new()).unwrap();
            assert!(
                svg.contains("<svg") && svg.contains("草稿") && svg.contains("通过"),
                "{engine}"
            );
            assert_eq!(svg.matches(r#"class="node""#).count(), 2);
            assert_eq!(svg.matches(r#"class="edge""#).count(), 1);
        }
    }

    #[test]
    fn does_not_load_local_files() {
        let svg = render(
            r#"digraph { a [image="Cargo.toml"]; }"#,
            "dot",
            &CancelToken::new(),
        )
        .unwrap();
        assert!(!svg.contains("<image"));
        assert!(graphviz_pure_core::usershape::safefile("Cargo.toml").is_none());
    }

    #[test]
    fn rejects_invalid_cancelled_and_expanded_graphs() {
        let cancel = CancelToken::new();
        let err = render("digraph {\n a -> ;\n}", "dot", &cancel).unwrap_err();
        assert!(err.contains("line 2"), "{err}");
        let group = (0..70).map(|i| format!(" n{i}")).collect::<String>();
        let many_edges = format!("digraph {{ {{ {group} }} -> {{ {group} }} }}");
        assert!(render(&many_edges, "dot", &cancel).is_err());
        cancel.cancel();
        assert!(render("digraph {a->b}", "dot", &cancel).is_err());
        assert!(render("digraph {a->b}", "dot", &CancelToken::new()).is_ok());
    }
}
