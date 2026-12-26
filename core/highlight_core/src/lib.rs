//! FluxDO 高性能语法高亮核心。
//!
//! 基于 `syntect` + `two-face`（`fancy-regex` 纯 Rust 后端，零 C 依赖）：
//! - 进程级 `OnceLock` 懒加载预编译语法集，多线程/多 Isolate 共享同一份只读数据；
//! - 将 TextMate scope 直接折叠为固定的语义槽枚举 [`HighlightSlot`] 并合并相邻同槽区间；
//! - 输出紧凑的 UTF-16 偏移三元组 `[utf16_start, utf16_len, slot_id]`，省略纯文本区间，
//!   供 Dart 侧直接切片并查定长主题样式表，实现零 Map/JSON 序列化开销；
//! - `auto` / 无语言标注时对齐 highlight.js 的 `highlightAuto` 原理：先走首行特征，
//!   再在有界前缀上用 `syntect` 真实语法对高频候选集做相关性打分，无硬编码特征词表。

use std::sync::OnceLock;

use syntect::parsing::{ParseState, Scope, ScopeStack, SyntaxReference, SyntaxSet};
use syntect::util::LinesWithEndings;

/// 单行超过该字节数时跳过该行着色（防 minified JS/JSON 等极端单行触发正则回溯）。
pub const MAX_LINE_BYTES: usize = 4096;

/// 单次高亮允许的最大源码字节数。
pub const MAX_CODE_BYTES: usize = 200_000;

/// 自动检测（`auto`）试解析的最大字节数与行数上限（防大文件耗时）。
const AUTO_DETECT_MAX_BYTES: usize = 3072;
const AUTO_DETECT_MAX_LINES: usize = 80;

/// 自动检测候选语言集（对齐原 highlight.js / Discourse 高频语言子集）。
/// 顺序兼顾超集消歧：`js` 在 `ts` 前、`c` 在 `cpp` 前，同分时优先更基础语言。
const AUTO_CANDIDATE_TOKENS: &[&str] = &[
    "json",
    "diff",
    "js",
    "ts",
    "py",
    "rs",
    "go",
    "dart",
    "java",
    "kt",
    "c",
    "cpp",
    "cs",
    "php",
    "rb",
    "sh",
    "sql",
    "yaml",
    "toml",
    "xml",
    "html",
    "css",
    "Dockerfile",
    "nginx",
    "ps1",
    "lua",
    "swift",
    "m",
    "md",
];

/// 固定语义色槽，数值与 Dart 侧 `HighlightSlot` 严格一一对应。
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HighlightSlot {
    /// 普通正文（不输出到结果数组，Dart 侧走默认样式）
    Plain = 0,
    /// 关键字 / 存储修饰符 / 语言内建变量（if, fn, return, this, self）
    Keyword = 1,
    /// 类型 / 类 / 接口 / 结构体 / 枚举名
    Type = 2,
    /// 内建类型、内建函数、命名空间、宏
    Builtin = 3,
    /// 函数与方法名
    Function = 4,
    /// 字符串与正则字面量
    String = 5,
    /// 数字、布尔、常量与字符字面量
    Number = 6,
    /// 注释
    Comment = 7,
    /// 属性、对象键、装饰器、运算符、预处理指令
    Attr = 8,
    /// HTML/XML/CSS 标签名
    Tag = 9,
    /// Markdown 标题 / 章节
    Section = 10,
    /// 斜体强调
    Emphasis = 11,
    /// 加粗强调
    Strong = 12,
    /// Diff 新增行
    Addition = 13,
    /// Diff 删除行
    Deletion = 14,
}

// 加载异常由 FFI 捕获。未完成初始化时保留重试机会，不发布半成品。
fn syntax_set() -> &'static SyntaxSet {
    static SYNTAX_SET: OnceLock<SyntaxSet> = OnceLock::new();
    SYNTAX_SET.get_or_init(two_face::syntax::extra_newlines)
}

/// 预编译的 TextMate scope 前缀表。`Scope::is_prefix_of` 为纯整数位运算，零分配。
struct ScopeMatchers {
    comment: Scope,
    inserted: Scope,
    deleted: Scope,
    heading: Scope,
    section: Scope,
    bold: Scope,
    italic: Scope,
    quote: Scope,
    mapping_key: Scope,
    dict_key: Scope,
    property_name: Scope,
    string: Scope,
    interpolation_meta: Scope,
    interpolation_embedded: Scope,
    interpolation_punct: Scope,
    constant_numeric: Scope,
    constant_language: Scope,
    constant_char: Scope,
    constant_other: Scope,
    variable_language: Scope,
    variable_constant: Scope,
    variable_function: Scope,
    variable_annotation: Scope,
    keyword_operator: Scope,
    keyword: Scope,
    storage_type_primitive: Scope,
    storage_type_numeric: Scope,
    storage_type_builtin: Scope,
    storage_type_core: Scope,
    storage: Scope,
    entity_function: Scope,
    entity_macro: Scope,
    entity_tag: Scope,
    entity_attr: Scope,
    entity_namespace: Scope,
    entity_inherited: Scope,
    entity_type: Scope,
    entity_class: Scope,
    entity_struct: Scope,
    entity_enum: Scope,
    entity_trait: Scope,
    entity_interface: Scope,
    entity_section: Scope,
    support_function: Scope,
    support_type: Scope,
    support_class: Scope,
    support_constant: Scope,
    support_macro: Scope,
    meta_annotation: Scope,
    meta_decorator: Scope,
    meta_preprocessor: Scope,
    meta_attribute: Scope,
    meta_tag_doctype: Scope,
    invalid_illegal: Scope,
    meta_diff_range: Scope,
    markup_link: Scope,
    markup_raw: Scope,
}

impl ScopeMatchers {
    fn new() -> Self {
        let s = |name: &str| Scope::new(name).expect("valid static TextMate scope");
        Self {
            comment: s("comment"),
            inserted: s("markup.inserted"),
            deleted: s("markup.deleted"),
            heading: s("markup.heading"),
            section: s("markup.heading.setext"),
            bold: s("markup.bold"),
            italic: s("markup.italic"),
            quote: s("markup.quote"),
            mapping_key: s("meta.mapping.key"),
            dict_key: s("meta.structure.dictionary.key"),
            property_name: s("support.type.property-name"),
            string: s("string"),
            interpolation_meta: s("meta.interpolation"),
            interpolation_embedded: s("source.embedded"),
            interpolation_punct: s("punctuation.section.interpolation"),
            constant_numeric: s("constant.numeric"),
            constant_language: s("constant.language"),
            constant_char: s("constant.character"),
            constant_other: s("constant.other"),
            variable_language: s("variable.language"),
            variable_constant: s("variable.other.constant"),
            variable_function: s("variable.function"),
            variable_annotation: s("variable.annotation"),
            keyword_operator: s("keyword.operator"),
            keyword: s("keyword"),
            storage_type_primitive: s("storage.type.primitive"),
            storage_type_numeric: s("storage.type.numeric"),
            storage_type_builtin: s("storage.type.built-in"),
            storage_type_core: s("storage.type.core"),
            storage: s("storage"),
            entity_function: s("entity.name.function"),
            entity_macro: s("entity.name.macro"),
            entity_tag: s("entity.name.tag"),
            entity_attr: s("entity.other.attribute-name"),
            entity_namespace: s("entity.name.namespace"),
            entity_inherited: s("entity.other.inherited-class"),
            entity_type: s("entity.name.type"),
            entity_class: s("entity.name.class"),
            entity_struct: s("entity.name.struct"),
            entity_enum: s("entity.name.enum"),
            entity_trait: s("entity.name.trait"),
            entity_interface: s("entity.name.interface"),
            entity_section: s("entity.name.section"),
            support_function: s("support.function"),
            support_type: s("support.type"),
            support_class: s("support.class"),
            support_constant: s("support.constant"),
            support_macro: s("support.macro"),
            meta_annotation: s("meta.annotation"),
            meta_decorator: s("meta.decorator"),
            meta_preprocessor: s("meta.preprocessor"),
            meta_attribute: s("meta.attribute"),
            meta_tag_doctype: s("meta.tag.sgml.doctype"),
            invalid_illegal: s("invalid.illegal"),
            meta_diff_range: s("meta.diff.range"),
            markup_link: s("markup.underline.link"),
            markup_raw: s("markup.raw"),
        }
    }

    #[inline]
    fn classify_stack(&self, stack: &ScopeStack) -> HighlightSlot {
        let scopes = stack.as_slice();
        if scopes.is_empty() {
            return HighlightSlot::Plain;
        }

        // 第一遍：最高优先级上下文（diff 增删、注释）。
        for &sc in scopes {
            if self.inserted.is_prefix_of(sc) {
                return HighlightSlot::Addition;
            }
            if self.deleted.is_prefix_of(sc) {
                return HighlightSlot::Deletion;
            }
            if self.comment.is_prefix_of(sc) {
                return HighlightSlot::Comment;
            }
        }

        // JSON / YAML 键名需要在 string 之前识别，让键名与值颜色区分开。
        let mut is_mapping_key = false;
        for &sc in scopes {
            if self.mapping_key.is_prefix_of(sc)
                || self.dict_key.is_prefix_of(sc)
                || self.property_name.is_prefix_of(sc)
            {
                is_mapping_key = true;
                break;
            }
        }

        // 第二遍：从最内层向最外层匹配具体语义（保留模板字符串插值内层高亮）。
        for &sc in scopes.iter().rev() {
            if self.property_name.is_prefix_of(sc) {
                return HighlightSlot::Attr;
            }
            if self.string.is_prefix_of(sc) {
                return if is_mapping_key {
                    HighlightSlot::Attr
                } else {
                    HighlightSlot::String
                };
            }
            if self.interpolation_meta.is_prefix_of(sc)
                || self.interpolation_embedded.is_prefix_of(sc)
            {
                return HighlightSlot::Plain;
            }
            if self.interpolation_punct.is_prefix_of(sc) {
                return HighlightSlot::Keyword;
            }

            if self.constant_numeric.is_prefix_of(sc)
                || self.constant_language.is_prefix_of(sc)
                || self.constant_char.is_prefix_of(sc)
                || self.constant_other.is_prefix_of(sc)
                || self.variable_constant.is_prefix_of(sc)
            {
                return HighlightSlot::Number;
            }

            if self.entity_function.is_prefix_of(sc) || self.variable_function.is_prefix_of(sc) {
                return HighlightSlot::Function;
            }
            if self.entity_tag.is_prefix_of(sc) || self.meta_tag_doctype.is_prefix_of(sc) {
                return HighlightSlot::Tag;
            }
            if self.entity_attr.is_prefix_of(sc) || self.variable_annotation.is_prefix_of(sc) {
                return HighlightSlot::Attr;
            }
            if self.entity_macro.is_prefix_of(sc)
                || self.support_macro.is_prefix_of(sc)
                || self.support_function.is_prefix_of(sc)
                || self.support_constant.is_prefix_of(sc)
                || self.entity_namespace.is_prefix_of(sc)
            {
                return HighlightSlot::Builtin;
            }
            if self.entity_type.is_prefix_of(sc)
                || self.entity_class.is_prefix_of(sc)
                || self.entity_struct.is_prefix_of(sc)
                || self.entity_enum.is_prefix_of(sc)
                || self.entity_trait.is_prefix_of(sc)
                || self.entity_interface.is_prefix_of(sc)
                || self.entity_inherited.is_prefix_of(sc)
                || self.support_type.is_prefix_of(sc)
                || self.support_class.is_prefix_of(sc)
                || self.storage_type_primitive.is_prefix_of(sc)
                || self.storage_type_numeric.is_prefix_of(sc)
                || self.storage_type_builtin.is_prefix_of(sc)
                || self.storage_type_core.is_prefix_of(sc)
            {
                return HighlightSlot::Type;
            }
            if self.variable_language.is_prefix_of(sc) {
                return HighlightSlot::Keyword;
            }
            if self.keyword_operator.is_prefix_of(sc) {
                return HighlightSlot::Attr;
            }
            if self.keyword.is_prefix_of(sc) || self.storage.is_prefix_of(sc) {
                return HighlightSlot::Keyword;
            }
            if self.heading.is_prefix_of(sc)
                || self.section.is_prefix_of(sc)
                || self.entity_section.is_prefix_of(sc)
            {
                return HighlightSlot::Section;
            }
            if self.bold.is_prefix_of(sc) {
                return HighlightSlot::Strong;
            }
            if self.italic.is_prefix_of(sc) {
                return HighlightSlot::Emphasis;
            }
            if self.quote.is_prefix_of(sc) {
                return HighlightSlot::Comment;
            }
            if self.meta_annotation.is_prefix_of(sc)
                || self.meta_decorator.is_prefix_of(sc)
                || self.meta_preprocessor.is_prefix_of(sc)
                || self.meta_attribute.is_prefix_of(sc)
            {
                return HighlightSlot::Attr;
            }
        }

        if is_mapping_key {
            return HighlightSlot::Attr;
        }
        HighlightSlot::Plain
    }

    /// 供 `auto` 语法相关性打分使用：返回 `(类别桶 0..10, 权重, 是否非法)`。
    /// 仅依赖 `syntect` 真实语法输出的 TextMate scope，零手写语言词表。
    #[inline]
    fn score_stack(&self, stack: &ScopeStack) -> (usize, i32, bool) {
        let scopes = stack.as_slice();
        if scopes.is_empty() {
            return (0, 0, false);
        }

        for &sc in scopes {
            if self.invalid_illegal.is_prefix_of(sc) {
                return (0, -8, true);
            }
        }
        for &sc in scopes {
            if self.inserted.is_prefix_of(sc)
                || self.deleted.is_prefix_of(sc)
                || self.meta_diff_range.is_prefix_of(sc)
            {
                return (1, 4, false);
            }
            if self.comment.is_prefix_of(sc) {
                return (2, 1, false);
            }
        }

        for &sc in scopes.iter().rev() {
            if self.mapping_key.is_prefix_of(sc)
                || self.dict_key.is_prefix_of(sc)
                || self.property_name.is_prefix_of(sc)
            {
                return (3, 3, false);
            }
            if self.storage.is_prefix_of(sc) {
                return (4, 3, false);
            }
            if self.entity_function.is_prefix_of(sc)
                || self.entity_class.is_prefix_of(sc)
                || self.entity_struct.is_prefix_of(sc)
                || self.entity_enum.is_prefix_of(sc)
                || self.entity_trait.is_prefix_of(sc)
                || self.entity_interface.is_prefix_of(sc)
                || self.entity_type.is_prefix_of(sc)
                || self.entity_macro.is_prefix_of(sc)
                || self.entity_tag.is_prefix_of(sc)
                || self.meta_tag_doctype.is_prefix_of(sc)
                || self.meta_preprocessor.is_prefix_of(sc)
            {
                return (5, 3, false);
            }
            if self.keyword_operator.is_prefix_of(sc) {
                return (6, 1, false);
            }
            if self.keyword.is_prefix_of(sc) || self.variable_language.is_prefix_of(sc) {
                return (6, 2, false);
            }
            if self.support_function.is_prefix_of(sc)
                || self.support_type.is_prefix_of(sc)
                || self.support_class.is_prefix_of(sc)
                || self.support_constant.is_prefix_of(sc)
                || self.support_macro.is_prefix_of(sc)
                || self.entity_attr.is_prefix_of(sc)
                || self.meta_annotation.is_prefix_of(sc)
                || self.meta_decorator.is_prefix_of(sc)
            {
                return (7, 2, false);
            }
            if self.string.is_prefix_of(sc) {
                return (8, 1, false);
            }
            if self.constant_numeric.is_prefix_of(sc) || self.constant_language.is_prefix_of(sc) {
                return (9, 1, false);
            }
            if self.heading.is_prefix_of(sc)
                || self.bold.is_prefix_of(sc)
                || self.italic.is_prefix_of(sc)
                || self.markup_link.is_prefix_of(sc)
                || self.markup_raw.is_prefix_of(sc)
            {
                return (10, 2, false);
            }
        }
        (0, 0, false)
    }
}

fn scope_matchers() -> &'static ScopeMatchers {
    static MATCHERS: OnceLock<ScopeMatchers> = OnceLock::new();
    MATCHERS.get_or_init(ScopeMatchers::new)
}

/// 预解析后的候选语法引用列表（进程级只查找一次）。
fn auto_candidates() -> &'static [&'static SyntaxReference] {
    static CANDIDATES: OnceLock<Vec<&'static SyntaxReference>> = OnceLock::new();
    CANDIDATES.get_or_init(|| {
        let ss = syntax_set();
        let mut list: Vec<&SyntaxReference> = Vec::with_capacity(AUTO_CANDIDATE_TOKENS.len());
        for &tok in AUTO_CANDIDATE_TOKENS {
            if let Some(s) = ss.find_syntax_by_token(tok)
                && !list.iter().any(|existing| existing.name == s.name)
            {
                list.push(s);
            }
        }
        list
    })
}

/// 预热语法集与 scope 匹配器（可由后台线程提前触发）。
pub fn warm_up() {
    syntax_set();
    scope_matchers();
    auto_candidates();
}

#[inline]
fn utf16_len(s: &str) -> u32 {
    if s.is_ascii() {
        s.len() as u32
    } else {
        s.encode_utf16().count() as u32
    }
}

/// 标准化语言标识：剥离围栏附带选项（如 `dart ai`）、统一小写并处理常见别名。
fn normalize_language_token(raw: Option<&str>) -> Option<String> {
    let raw = raw?.trim();
    if raw.is_empty() {
        return None;
    }
    let first = raw.split_whitespace().next()?;
    let lower = first.to_ascii_lowercase();
    let lower = lower.strip_prefix("lang-").unwrap_or(&lower);
    let lower = lower.strip_prefix("language-").unwrap_or(lower);
    if lower.is_empty() || lower == "auto" {
        return None;
    }
    Some(lower.to_string())
}

fn is_explicit_plain(token: &str) -> bool {
    matches!(token, "plaintext" | "plain" | "text" | "txt" | "nohighlight" | "none")
}

/// 将常见社区围栏别名映射到 `two-face` 语法集里能命中的 token。
fn alias_candidates(token: &str) -> &'static [&'static str] {
    match token {
        "js" | "mjs" | "cjs" => &["js", "JavaScript"],
        "jsx" => &["jsx", "JavaScript (Babel)", "js"],
        "ts" | "mts" | "cts" => &["ts", "TypeScript"],
        "tsx" => &["tsx", "TypeScriptReact", "ts"],
        "py" | "py3" | "python3" => &["py", "Python"],
        "rb" => &["rb", "Ruby"],
        "rs" => &["rs", "Rust"],
        "golang" => &["go", "Go"],
        "kt" | "kts" => &["kt", "Kotlin"],
        "cs" | "csharp" | "c#" => &["cs", "C#"],
        "c++" | "cc" | "cxx" | "hpp" | "hxx" => &["cpp", "C++"],
        "objc" | "obj-c" | "objective-c" | "objectivec" => &["m", "Objective-C"],
        "sh" | "shell" | "zsh" | "bash" | "console" | "shellsession" => &["sh", "Bourne Again Shell (bash)"],
        "ps" | "ps1" | "pwsh" | "powershell" => &["ps1", "PowerShell"],
        "bat" | "cmd" | "dos" => &["bat", "Batch File"],
        "yml" => &["yaml", "YAML"],
        "md" | "markdown" => &["md", "Markdown"],
        "dockerfile" | "docker" => &["Dockerfile", "dockerfile"],
        "makefile" | "make" | "mk" => &["Makefile", "makefile"],
        "nginx" | "nginxconf" => &["nginx", "NGINX"],
        "jsonc" | "json5" | "jsonl" => &["json", "JSON"],
        "mysql" | "postgres" | "postgresql" | "pgsql" | "sqlite" | "tsql" | "plsql" => &["sql", "SQL"],
        "htm" | "xhtml" => &["html", "HTML"],
        "svg" | "plist" | "xaml" => &["xml", "XML"],
        "patch" => &["diff", "Diff"],
        "proto" | "protobuf" => &["proto", "Protocol Buffer"],
        "tf" | "terraform" | "hcl" => &["tf", "Terraform", "hcl"],
        "ex" | "exs" | "elixir" => &["ex", "Elixir"],
        "hs" | "haskell" => &["hs", "Haskell"],
        "ml" | "ocaml" => &["ml", "OCaml"],
        "clj" | "cljs" | "clojure" => &["clj", "Clojure"],
        "tex" | "latex" => &["tex", "LaTeX"],
        "conf" | "cfg" | "properties" => &["ini", "INI"],
        _ => &[],
    }
}

/// 抽取用于 `auto` 语法相关性打分的有界样本行（上限字节数与行数）。
fn collect_sample_lines(code: &str) -> Vec<&str> {
    let mut lines = Vec::with_capacity(32);
    let mut bytes = 0usize;
    for line in LinesWithEndings::from(code) {
        if lines.len() >= AUTO_DETECT_MAX_LINES || bytes >= AUTO_DETECT_MAX_BYTES {
            break;
        }
        if line.len() > MAX_LINE_BYTES {
            continue;
        }
        bytes += line.len();
        lines.push(line);
    }
    lines
}

/// 用单门语法试解析样本并计算相关性得分（对齐 highlight.js relevance 思路）。
///
/// - 按语义类别桶分别累加并封顶（防单个高频 token 刷分）；
/// - 命中越多不同语义类别获得多样性加分；
/// - `invalid.illegal` 扣重分，快速淘汰不匹配语法；
/// - 要求存在至少 1 个结构性语义命中（非纯注释/数字），避免纯自然语言误判。
fn score_syntax_relevance(
    ss: &SyntaxSet,
    matchers: &ScopeMatchers,
    syntax: &SyntaxReference,
    sample_lines: &[&str],
) -> i32 {
    const BUCKET_CAP: i32 = 24;
    let mut bucket_scores = [0i32; 11];
    let mut illegal_penalty = 0i32;
    let mut structural_hits = 0u32;

    let mut parse_state = ParseState::new(syntax);
    let mut scope_stack = ScopeStack::new();

    for &line in sample_lines {
        let Ok(ops) = parse_state.parse_line(line, ss) else {
            return i32::MIN;
        };
        let mut prev_byte = 0usize;
        for (byte_offset, op) in ops {
            if byte_offset > prev_byte && byte_offset <= line.len() {
                let slice = &line[prev_byte..byte_offset];
                if !slice.trim().is_empty() {
                    let (bucket, weight, illegal) = matchers.score_stack(&scope_stack);
                    if illegal {
                        illegal_penalty += weight;
                    } else if bucket > 0 && weight > 0 {
                        if bucket != 2 && bucket != 8 && bucket != 9 {
                            structural_hits += 1;
                        }
                        bucket_scores[bucket] = (bucket_scores[bucket] + weight).min(BUCKET_CAP);
                    }
                }
                prev_byte = byte_offset;
            }
            let _ = scope_stack.apply(&op);
        }
        if prev_byte < line.len() {
            let slice = &line[prev_byte..];
            if !slice.trim().is_empty() {
                let (bucket, weight, illegal) = matchers.score_stack(&scope_stack);
                if illegal {
                    illegal_penalty += weight;
                } else if bucket > 0 && weight > 0 {
                    if bucket != 2 && bucket != 8 && bucket != 9 {
                        structural_hits += 1;
                    }
                    bucket_scores[bucket] = (bucket_scores[bucket] + weight).min(BUCKET_CAP);
                }
            }
        }
    }

    if structural_hits == 0 {
        return 0;
    }

    let mut total = illegal_penalty;
    let mut distinct_buckets = 0i32;
    for &b in &bucket_scores[1..] {
        if b > 0 {
            total += b;
            distinct_buckets += 1;
        }
    }
    // 语义类别多样性加分（关键字+函数+字符串+注释同时命中比单一类别更可信）
    total += distinct_buckets * 3;
    total
}

/// 对齐 highlight.js `highlightAuto`：先走首行特征，再用 `syntect` 候选语法相关性打分。
fn detect_syntax_auto<'a>(ss: &'a SyntaxSet, code: &str) -> Option<&'a SyntaxReference> {
    if let Some(first_line) = LinesWithEndings::from(code).next()
        && let Some(s) = ss.find_syntax_by_first_line(first_line)
    {
        return Some(s);
    }

    let sample_lines = collect_sample_lines(code);
    if sample_lines.is_empty() {
        return None;
    }

    let matchers = scope_matchers();
    let mut best: Option<&'static SyntaxReference> = None;
    // 最低相关性阈值，避免普通纯文本偶然命中 1~2 个词被强行上色
    let mut best_score = 5;

    for &syntax in auto_candidates() {
        let score = score_syntax_relevance(ss, matchers, syntax, &sample_lines);
        if score > best_score {
            best_score = score;
            best = Some(syntax);
        }
    }
    best
}

fn resolve_syntax<'a>(
    ss: &'a SyntaxSet,
    code: &str,
    language: Option<&str>,
) -> Option<&'a SyntaxReference> {
    if let Some(token) = normalize_language_token(language) {
        if is_explicit_plain(&token) {
            return None;
        }
        if let Some(s) = ss.find_syntax_by_token(&token) {
            return Some(s);
        }
        for &alias in alias_candidates(&token) {
            if let Some(s) = ss.find_syntax_by_token(alias) {
                return Some(s);
            }
        }
        return None;
    }

    detect_syntax_auto(ss, code)
}

/// 高亮结果：紧凑 UTF-16 区间数组 + 实际命中的静态语言显示名。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HighlightOutput {
    pub spans: Vec<u32>,
    pub language: Option<&'static str>,
}

/// 将 `two-face` / Sublime 语法名整理为简洁的界面展示名（保持 `'static` 零分配）。
fn display_language_name(syntax_name: &'static str) -> Option<&'static str> {
    match syntax_name {
        "Plain Text" => None,
        "Bourne Again Shell (bash)" => Some("Bash"),
        "JavaScript (Babel)" => Some("JavaScript"),
        "TypeScriptReact" => Some("TSX"),
        "Batch File" => Some("Batch"),
        "Protocol Buffer" => Some("Protobuf"),
        "Objective-C++" => Some("Objective-C++"),
        other => Some(other),
    }
}

/// 对源码进行语法高亮，同时返回紧凑区间与实际命中的语言显示名。
pub fn highlight_with_language(code: &str, language: Option<&str>) -> HighlightOutput {
    if code.is_empty() || code.len() > MAX_CODE_BYTES {
        return HighlightOutput {
            spans: Vec::new(),
            language: None,
        };
    }

    let ss = syntax_set();
    let Some(syntax) = resolve_syntax(ss, code, language) else {
        return HighlightOutput {
            spans: Vec::new(),
            language: None,
        };
    };
    let Some(display_name) = display_language_name(syntax.name.as_str()) else {
        return HighlightOutput {
            spans: Vec::new(),
            language: None,
        };
    };

    let matchers = scope_matchers();
    let mut parse_state = ParseState::new(syntax);
    let mut scope_stack = ScopeStack::new();
    let mut out: Vec<u32> = Vec::with_capacity((code.len() / 8).min(4096) * 3);

    let mut utf16_cursor: u32 = 0;

    for line in LinesWithEndings::from(code) {
        if line.len() > MAX_LINE_BYTES {
            utf16_cursor = utf16_cursor.saturating_add(utf16_len(line));
            continue;
        }

        let ops = match parse_state.parse_line(line, ss) {
            Ok(ops) => ops,
            Err(_) => {
                utf16_cursor = utf16_cursor.saturating_add(utf16_len(line));
                continue;
            }
        };

        let mut prev_byte: usize = 0;
        for (byte_offset, op) in ops {
            if byte_offset > prev_byte && byte_offset <= line.len() {
                let slice = &line[prev_byte..byte_offset];
                let len16 = utf16_len(slice);
                if len16 > 0 {
                    let slot = matchers.classify_stack(&scope_stack);
                    push_span(&mut out, utf16_cursor, len16, slot);
                    utf16_cursor = utf16_cursor.saturating_add(len16);
                }
                prev_byte = byte_offset;
            }
            let _ = scope_stack.apply(&op);
        }

        if prev_byte < line.len() {
            let slice = &line[prev_byte..];
            let len16 = utf16_len(slice);
            if len16 > 0 {
                let slot = matchers.classify_stack(&scope_stack);
                push_span(&mut out, utf16_cursor, len16, slot);
                utf16_cursor = utf16_cursor.saturating_add(len16);
            }
        }
    }

    HighlightOutput {
        spans: out,
        language: Some(display_name),
    }
}

/// 对源码进行语法高亮，返回扁平的 `[utf16_start, utf16_len, slot_id, ...]` 数组。
///
/// 仅包含非 `Plain` 区间；纯文本或未知语言返回空 `Vec`（零额外分配）。
/// 保证所有区间严格有序、不重叠且 `start + len <= utf16_len(code)`。
pub fn highlight_to_spans(code: &str, language: Option<&str>) -> Vec<u32> {
    highlight_with_language(code, language).spans
}

#[inline]
fn push_span(out: &mut Vec<u32>, start: u32, len: u32, slot: HighlightSlot) {
    if slot == HighlightSlot::Plain || len == 0 {
        return;
    }
    let slot_id = slot as u32;
    let n = out.len();
    // 合并紧邻的同槽区间
    if n >= 3 && out[n - 1] == slot_id && out[n - 3] + out[n - 2] == start {
        out[n - 2] += len;
        return;
    }
    out.push(start);
    out.push(len);
    out.push(slot_id);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn decode_spans(code: &str, raw: &[u32]) -> Vec<(String, u32)> {
        let u16s: Vec<u16> = code.encode_utf16().collect();
        assert_eq!(raw.len() % 3, 0);
        let mut res = Vec::new();
        let mut prev_end = 0u32;
        for chunk in raw.chunks_exact(3) {
            let (start, len, slot) = (chunk[0], chunk[1], chunk[2]);
            assert!(len > 0);
            assert!(start >= prev_end, "spans must be ordered and non-overlapping");
            let end = start + len;
            assert!((end as usize) <= u16s.len(), "span out of UTF-16 bounds");
            prev_end = end;
            let text = String::from_utf16(&u16s[start as usize..end as usize]).unwrap();
            res.push((text, slot));
        }
        res
    }

    #[test]
    fn highlights_rust_with_unicode_and_emoji_utf16_alignment() {
        let code = "// 中文注释 🚀\npub fn hello(name: &str) -> usize {\n    let s = \"你好🎉\";\n    42\n}\n";
        let raw = highlight_to_spans(code, Some("rust"));
        assert!(!raw.is_empty());
        let spans = decode_spans(code, &raw);

        assert!(
            spans.iter().any(|(t, s)| t.contains("中文注释 🚀") && *s == HighlightSlot::Comment as u32),
            "expected comment span with emoji: {spans:?}"
        );
        assert!(
            spans.iter().any(|(t, s)| t == "fn" && *s == HighlightSlot::Keyword as u32),
            "expected fn keyword: {spans:?}"
        );
        assert!(
            spans.iter().any(|(t, s)| t == "hello" && *s == HighlightSlot::Function as u32),
            "expected function name: {spans:?}"
        );
        assert!(
            spans.iter().any(|(t, s)| t.contains("你好🎉") && *s == HighlightSlot::String as u32),
            "expected unicode string: {spans:?}"
        );
        assert!(
            spans.iter().any(|(t, s)| t == "42" && *s == HighlightSlot::Number as u32),
            "expected number literal: {spans:?}"
        );
    }

    #[test]
    fn distinguishes_json_keys_from_string_values() {
        let code = "{\n  \"name\": \"fluxdo\",\n  \"count\": 123,\n  \"ok\": true\n}";
        let raw = highlight_to_spans(code, Some("json"));
        let spans = decode_spans(code, &raw);

        assert!(
            spans.iter().any(|(t, s)| t.contains("name") && *s == HighlightSlot::Attr as u32),
            "expected JSON key as Attr: {spans:?}"
        );
        assert!(
            spans.iter().any(|(t, s)| t.contains("fluxdo") && *s == HighlightSlot::String as u32),
            "expected JSON string value as String: {spans:?}"
        );
        assert!(
            spans.iter().any(|(t, s)| t == "123" && *s == HighlightSlot::Number as u32),
            "expected JSON number: {spans:?}"
        );
    }

    #[test]
    fn highlights_diff_additions_and_deletions() {
        let code = "--- a/foo.rs\n+++ b/foo.rs\n@@ -1,2 +1,2 @@\n-let old = 1;\n+let new = 2;\n";
        let raw = highlight_to_spans(code, Some("diff"));
        let spans = decode_spans(code, &raw);

        assert!(
            spans.iter().any(|(t, s)| t.contains("let old = 1;") && *s == HighlightSlot::Deletion as u32),
            "expected deletion span: {spans:?}"
        );
        assert!(
            spans.iter().any(|(t, s)| t.contains("let new = 2;") && *s == HighlightSlot::Addition as u32),
            "expected addition span: {spans:?}"
        );
    }

    #[test]
    fn highlights_common_forum_languages() {
        let samples = [
            ("dart", "import 'package:flutter/material.dart';\nclass Foo { int bar() => 1; }"),
            ("python", "def greet(name):\n    return f'hi {name}'\n"),
            ("ts", "export interface User { id: number; name: string; }"),
            ("bash", "#!/usr/bin/env bash\necho \"hello\" && exit 0"),
            ("yaml", "services:\n  web:\n    port: 8080\n"),
            ("sql", "SELECT id, name FROM users WHERE active = true;"),
            ("html", "<div class=\"card\">Hello</div>"),
            ("dockerfile", "FROM rust:1.96\nRUN cargo build --release\n"),
            ("nginx", "server {\n  listen 443 ssl;\n}\n"),
            ("dart ai", "void main() { print('ok'); }"),
        ];
        for (lang, code) in samples {
            let raw = highlight_to_spans(code, Some(lang));
            let spans = decode_spans(code, &raw);
            assert!(!spans.is_empty(), "expected highlights for {lang}");
        }
    }

    #[test]
    fn skips_explicit_plaintext_and_oversized_lines() {
        assert!(highlight_to_spans("fn main() {}", Some("plaintext")).is_empty());
        assert!(highlight_to_spans("fn main() {}", Some("text")).is_empty());

        let long_line = format!("let x = \"{}\";\nlet y = 1;\n", "a".repeat(MAX_LINE_BYTES + 100));
        let raw = highlight_to_spans(&long_line, Some("rust"));
        let spans = decode_spans(&long_line, &raw);
        assert!(
            spans.iter().any(|(t, s)| t == "1" && *s == HighlightSlot::Number as u32),
            "expected line after skipped long line to still highlight: {spans:?}"
        );
    }

    #[test]
    fn detects_auto_language_by_syntax_relevance() {
        let ss = syntax_set();

        // Shebang 首行直出
        let py = "#!/usr/bin/env python3\ndef f(): return 1\n";
        assert!(!highlight_to_spans(py, None).is_empty());

        // 油猴脚本（大段 // 注释头 + IIFE + 'use strict' + 内嵌 CSS/HTML）
        let userscript = r#"// ==UserScript==
// @name         Linuxdo 搜索优化
// @namespace    linuxdo.search-optimizer
// @version      1.0.0
// @match        https://linux.do/*
// @grant        GM_setValue
// @grant        GM_getValue
// ==/UserScript==

(function () {
  'use strict';
  var LOG = '[LDO Search]';
  function loadSettings() {
    var defaults = { enabled: true, scope: 'any' };
    try {
      var raw = localStorage.getItem('k');
      if (raw) return JSON.parse(raw);
    } catch (e) {}
    return defaults;
  }
  console.log(LOG, loadSettings());
})();
"#;
        let detected = detect_syntax_auto(ss, userscript).map(|s| s.name.as_str());
        assert!(
            matches!(detected, Some("JavaScript") | Some("TypeScript")),
            "expected JS/TS for userscript, got {detected:?}"
        );
        let spans = decode_spans(userscript, &highlight_to_spans(userscript, Some("auto")));
        assert!(
            spans.iter().any(|(t, s)| t == "function" && *s == HighlightSlot::Keyword as u32),
            "expected userscript JS keyword highlight: {spans:?}"
        );

        // 其他常见带注释代码均能经语法相关性打分命中并产出高亮
        let cases = [
            ("json", "{\n  \"name\": \"fluxdo\",\n  \"count\": 123,\n  \"ok\": true\n}"),
            ("rust", "// demo\npub fn add(a: usize, b: usize) -> usize {\n    let mut sum = a + b;\n    sum\n}\n"),
            ("python", "# helper\nfrom pathlib import Path\ndef run(self, name):\n    return f'hello {name}'\n"),
            ("sql", "-- fetch\nSELECT id, name FROM users WHERE active = true ORDER BY id DESC;\n"),
            ("cpp", "// cpp\n#include <iostream>\nint main() { std::cout << \"hi\" << std::endl; return 0; }\n"),
            ("diff", "--- a/foo.rs\n+++ b/foo.rs\n@@ -1,2 +1,2 @@\n-let old = 1;\n+let new = 2;\n"),
            ("html", "<div class=\"card\"><a href=\"https://linux.do\">Hello</a></div>\n"),
        ];
        for (label, code) in cases {
            let found = detect_syntax_auto(ss, code);
            assert!(found.is_some(), "expected auto detection for {label}");
            let spans = decode_spans(code, &highlight_to_spans(code, Some("auto")));
            assert!(!spans.is_empty(), "expected non-empty spans for {label}");
        }

        // 普通自然语言纯文本不应误判高亮
        let prose = "这是一段普通说明文字，没有代码结构。\n第二行也是纯文本。";
        assert!(
            detect_syntax_auto(ss, prose).is_none(),
            "expected None for plain prose, got {:?}",
            detect_syntax_auto(ss, prose).map(|s| &s.name)
        );
    }
}
