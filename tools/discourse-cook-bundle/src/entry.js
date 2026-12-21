// Bundle 入口：封装 Discourse 官方阅读 cook 与独立编辑 token 解析。
//
//   __fluxdoCook.init(optJsonString) -> "ok"        （站点数据注入，建 engine）
//   __fluxdoCook.cook(rawMarkdown)   -> cooked HTML  （与服务端一致的输出）
//   __fluxdoCook.parseForEditor(raw) -> DTO v1 JSON（原文直接 parse）
//
// 数据流对齐 discourse 服务端 lib/pretty_text.rb 的 MiniRacer 上下文：
// 同一份 discourse-markdown-it + pretty-text 源码 + 官方插件 markdown
// features，只是 optInput 由 app 侧从 PreloadedDataService 提供。
import "./globals-setup.js";
import { serializeEditorTokens } from "./editor-token-dto.js";

import { extractTokenInfo } from "discourse-markdown-it/features/code";
import DiscourseMarkdownIt from "discourse-markdown-it";
import {
  emojiReplacementRegex,
  replacements as emojiReplacements,
} from "pretty-text/emoji/data";
import { applyCachedInlineOnebox } from "pretty-text/inline-oneboxer";
import { setLocalCache as setOneboxCache } from "pretty-text/oneboxer-cache";

// footnote 插件依赖 vendored UMD 全局（footnotes.js 检查
// window.markdownitFootnote）。esbuild 把 UMD 当 CJS 处理会走
// module.exports 分支、跳过全局挂载，所以这里显式挂回去。
import markdownitFootnote from "$discourse/plugins/footnote/assets/vendor/javascripts/markdown-it-footnote.js";

// 官方插件的 markdown features（全部纯 markdown-it、无 DOM）。
// 是否生效由 siteSettings 的对应开关决定（spoiler_enabled、poll_enabled、
// discourse_math_enabled…），与服务端行为一致——打包进来不会误开。
import * as spoilerAlert from "$discourse/plugins/spoiler-alert/assets/javascripts/lib/discourse-markdown/spoiler-alert.js";
import * as details from "$discourse/plugins/discourse-details/assets/javascripts/lib/discourse-markdown/details.js";
import * as footnotes from "$discourse/plugins/footnote/assets/javascripts/lib/discourse-markdown/footnotes.js";
import * as discourseMath from "$discourse/plugins/discourse-math/assets/javascripts/lib/discourse-markdown/discourse-math.js";
import * as poll from "$discourse/plugins/poll/assets/javascripts/lib/discourse-markdown/poll.js";
import * as calendar from "$discourse/plugins/discourse-events/assets/javascripts/discourse/lib/discourse-markdown/discourse-calendar.js";
import * as postEvent from "$discourse/plugins/discourse-events/assets/javascripts/discourse/lib/discourse-markdown/discourse-post-event-block.js";
import * as graphviz from "$discourse/plugins/discourse-graphviz/assets/javascripts/discourse-markdown/discourse-graphviz.js";
import * as policy from "$discourse/plugins/discourse-policy/assets/javascripts/lib/discourse-markdown/policy.js";
import * as checklist from "$discourse/plugins/checklist/assets/javascripts/lib/discourse-markdown/checklist.js";
import * as localDates from "$discourse/plugins/discourse-local-dates/assets/javascripts/lib/discourse-markdown/discourse-local-dates.js";
import * as chatTranscript from "$discourse/plugins/chat/assets/javascripts/lib/discourse-markdown/chat-transcript.js";
import * as chatHtmlInline from "$discourse/plugins/chat/assets/javascripts/lib/discourse-markdown/chat-html-inline.js";

globalThis.markdownitFootnote = markdownitFootnote;

// 对齐 discourse/app/static/markdown-it/features.js 的 loadPluginFeatures：
// { id, setup, priority }
function feature(id, mod) {
  return { id, setup: mod.setup, priority: mod.priority ?? 0 };
}

const PLUGIN_FEATURES = [
  feature("spoiler-alert", spoilerAlert),
  feature("details", details),
  feature("footnotes", footnotes),
  feature("discourse-math", discourseMath),
  feature("poll", poll),
  feature("policy", policy),
  feature("discourse-calendar", calendar),
  feature("discourse-post-event", postEvent),
  feature("discourse-graphviz", graphviz),
  feature("checklist", checklist),
  feature("discourse-local-dates", localDates),
  feature("chat-transcript", chatTranscript),
  feature("chat-html-inline", chatHtmlInline),
];

// ---------------------------------------------------------------------------
// hashtagLookup：客户端本地实现（服务端是 Ruby helper 查库）。
// 数据源 = /site 预加载里的 categories + top_tags，覆盖预览常用面；
// 查不到时返回 undefined → cook 输出 span.hashtag-raw（与 web 预览
// 未验证 hashtag 的降级一致）。
// 支持 `slug`、`parent:child`（分类层级）、`slug::type`（显式类型后缀）。
// ---------------------------------------------------------------------------
function buildHashtagLookup({ categories, tagNames, baseUri }) {
  const bySlug = new Map();
  const byId = new Map();
  for (const c of categories) {
    if (!c || typeof c.slug !== "string") {
      continue;
    }
    bySlug.set(c.slug.toLowerCase(), c);
    byId.set(c.id, c);
  }
  const tags = new Set(tagNames.map((t) => String(t).toLowerCase()));

  function categoryResult(cat, ref) {
    const parent = cat.parent_category_id
      ? byId.get(cat.parent_category_id)
      : null;
    const slugPath = parent
      ? `${encodeURIComponent(parent.slug)}/${encodeURIComponent(cat.slug)}`
      : encodeURIComponent(cat.slug);
    const result = {
      type: "category",
      id: cat.id,
      slug: cat.slug,
      ref,
      text: cat.name ?? cat.slug,
      relative_url: `${baseUri}/c/${slugPath}/${cat.id}`,
    };
    // style_type/emoji/icon 是较新版本 discourse 的分类字段，有则透传。
    if (cat.style_type) {
      result.style_type = cat.style_type;
      if (cat.emoji) {
        result.emoji = cat.emoji;
      }
      if (cat.icon) {
        result.icon = cat.icon;
      }
    }
    return result;
  }

  function lookupCategory(ref) {
    // parent:child → 在 parent 下找 child
    if (ref.includes(":")) {
      const [parentSlug, childSlug] = ref.split(":");
      const parent = bySlug.get(parentSlug);
      if (!parent) {
        return undefined;
      }
      for (const c of bySlug.values()) {
        if (c.slug.toLowerCase() === childSlug && c.parent_category_id === parent.id) {
          return categoryResult(c, ref);
        }
      }
      return undefined;
    }
    const cat = bySlug.get(ref);
    return cat ? categoryResult(cat, ref) : undefined;
  }

  function lookupTag(ref) {
    if (!tags.has(ref)) {
      return undefined;
    }
    return {
      type: "tag",
      id: ref,
      slug: ref,
      ref,
      text: ref,
      relative_url: `${baseUri}/tag/${encodeURIComponent(ref)}`,
    };
  }

  return function hashtagLookup(slug, _userId, typesInPriorityOrder) {
    if (typeof slug !== "string" || !slug.length) {
      return undefined;
    }
    let ref = slug.toLowerCase();
    let forcedType = null;
    const typeSep = ref.indexOf("::");
    if (typeSep >= 0) {
      forcedType = ref.slice(typeSep + 2);
      ref = ref.slice(0, typeSep);
    }

    const order = forcedType
      ? [forcedType]
      : Array.isArray(typesInPriorityOrder) && typesInPriorityOrder.length
        ? typesInPriorityOrder
        : ["category", "tag"];

    for (const type of order) {
      let result;
      if (type === "category") {
        result = lookupCategory(ref);
      } else if (type === "tag") {
        result = lookupTag(ref);
      }
      if (result) {
        if (forcedType) {
          result.ref = slug.toLowerCase();
        }
        return result;
      }
    }
    return undefined;
  };
}

// ---------------------------------------------------------------------------
// unicode emoji → :name:（进而被 emoji feature 转成 <img class="emoji">）。
// 算法逐行照抄服务端 lib/pretty_text/shims.js 的 __setUnicode，保证与
// 服务端 cooked 一致（web composer 预览没这一步，我们比它更贴近服务端）。
// replacements / regex 数据来自 pretty-text/emoji/data（与服务端同源生成）。
// ---------------------------------------------------------------------------
function buildEmojiUnicodeReplacer() {
  const regexp = new RegExp(emojiReplacementRegex, "g");

  return function (text) {
    regexp.lastIndex = 0;

    let m;
    while ((m = regexp.exec(text)) !== null) {
      let match = m[0];

      let replacement = emojiReplacements[match];

      if (!replacement) {
        // if we can't find replacement for an emoji match
        // attempts to look for the same without trailing variation selector
        match = match.replace(/\ufe0f$/g, "");
        replacement = emojiReplacements[match];
      }

      if (!replacement) {
        continue;
      }

      replacement = ":" + replacement + ":";
      const before = text.charAt(m.index - 1);
      if (!/\B/.test(before)) {
        replacement = "\u200b" + replacement;
      }
      text = text.replace(match, replacement);
    }

    // fixes Safari VARIATION SELECTOR-16 issue with some emojis
    text = text.replace(/\ufe0f/g, "");

    return text;
  };
}

// ---------------------------------------------------------------------------
// init / cook
// ---------------------------------------------------------------------------
let engine = null;
let editorEngine = null;

function normalizeCustomEmoji(customEmoji) {
  // 接受 [{name, url}] 或 {name: url} 两种形态，输出 pretty-text/emoji
  // 期望的 map（opts.customEmoji[code].url || opts.customEmoji[code]）。
  if (Array.isArray(customEmoji)) {
    const map = {};
    for (const e of customEmoji) {
      if (e && typeof e.name === "string" && typeof e.url === "string") {
        map[e.name] = e.url;
      }
    }
    return map;
  }
  return customEmoji ?? {};
}

function init(optJsonString) {
  const d = JSON.parse(optJsonString);
  const siteSettings = d.siteSettings ?? {};
  // 日历插件更名后沿用旧站点已下发的开关，显式关闭优先。
  siteSettings.discourse_events_enabled ??= siteSettings.calendar_enabled;
  const site = d.site ?? {};
  const baseUri = typeof d.baseUri === "string" ? d.baseUri : "";

  const getURL = (url) =>
    baseUri && typeof url === "string" && url.startsWith("/")
      ? baseUri + url
      : url;

  const hashtagConfigurations = site.hashtag_configurations ?? {};

  // 每次独立构造选项，官方 setup 会修改 options，不能共享引擎或 renderer。
  // 编辑器解析对齐 Discourse 官方 prosemirror/lib/markdown-it.js：
  // - 关闭 enable_markdown_typographer，避免把 `--`/`...`/`""` 烘焙进源码；
  // - 不注入 hashtagLookup，所有 #标签/#分类 统一产出 span.hashtag-raw，
  //   避免展开为带 svg icon 的 hashtag-cooked 破坏编辑器 token 解析。
  const createOptions = ({ forEditor = false } = {}) => ({
    siteSettings: forEditor
      ? { ...siteSettings, enable_markdown_typographer: false }
      : siteSettings,
    getURL,
    formatUsername: (username) => username,
    customEmoji: normalizeCustomEmoji(d.customEmoji),
    customEmojiTranslation: site.custom_emoji_translation ?? {},
    emojiDenyList: site.denied_emojis ?? [],
    censoredRegexp: site.censored_regexp ?? [],
    watchedWordsReplace: site.watched_words_replace ?? null,
    watchedWordsLink: site.watched_words_link ?? null,
    additionalOptions: site.markdown_additional_options ?? {},
    emojiUnicodeReplacer: buildEmojiUnicodeReplacer(),
    previewing: true,
    hashtagTypesInPriorityOrder:
      hashtagConfigurations["topic-composer"] ?? ["category", "tag"],
    hashtagIcons: site.hashtag_icons ?? null,
    ...(forEditor
      ? {}
      : {
          hashtagLookup: buildHashtagLookup({
            categories: Array.isArray(site.categories) ? site.categories : [],
            tagNames: Array.isArray(d.tagNames) ? d.tagNames : [],
            baseUri,
          }),
        }),
  });

  engine = DiscourseMarkdownIt.withCustomFeatures(PLUGIN_FEATURES)
    .withOptions(createOptions());
  installInlineImagePreview(engine.options.engine);
  editorEngine = DiscourseMarkdownIt.withCustomFeatures(
    PLUGIN_FEATURES, ["onebox", "watched-words", "censored"]
  ).withOptions(createOptions({ forEditor: true }));
  installEditorSourceRanges(editorEngine.options.engine);

  return "ok";
}

// 仅预览的图片规则可识别更多内嵌格式。普通链接和富文本编辑器继续用原校验，
// 图片的实际类型和大小由宿主加载器检查。沿用原规则处理转义、标题和尺寸。
function installInlineImagePreview(md) {
  const ruler = md.inline.ruler;
  const rule = ruler.__rules__.find((entry) => entry.name === "image");
  if (!rule) throw new Error("官方 image rule 不存在");
  const original = rule.fn;
  const imageMd = Object.create(md);
  imageMd.validateLink = (url) =>
    /^data:image\/[\w.+-]+(?:;[^;,=]+=[^;,]*)*;base64,/i.test(url) ||
    md.validateLink(url);
  ruler.at("image", (state, silent) => {
    if (!state.src.startsWith("![", state.pos)) return false;
    const previous = state.md;
    state.md = imageMd;
    try {
      return original(state, silent);
    } finally {
      state.md = previous;
    }
  }, { alt: rule.alt });
}

// 锁定上游版本的 bbcode rule 观测：state.line 是官方找到关闭标签后
// 真正消费的末行（exclusive），不把原 map 擅自 +1，也不扫描原文猜边界。
function installEditorSourceRanges(md) {
  const ruler = md.block.ruler;
  const rule = ruler.__rules__.find((entry) => entry.name === "bbcode");
  if (!rule) throw new Error("官方 bbcode rule 不存在");
  const original = rule.fn;
  ruler.at("bbcode", (state, startLine, endLine, silent) => {
    const tokenStart = state.tokens.length;
    const root = state.level === 0 && state.blkIndent === 0;
    const matched = original(state, startLine, endLine, silent);
    if (matched && !silent && state.tokens.length > tokenStart) {
      const token = state.tokens[tokenStart];
      if (token.meta != null && (typeof token.meta !== "object" ||
          Array.isArray(token.meta) || "fluxdoSource" in token.meta)) {
        throw new Error("编辑源码范围与插件元数据冲突");
      }
      token.meta ??= {};
      token.meta.fluxdoSource = {
        startLine, endLine: state.line,
        tokenCount: state.tokens.length - tokenStart,
        root,
      };
    }
    return matched;
  }, { alt: rule.alt });
}

// 官方编辑器直接解析原文，不走 cook 的替换、渲染、sanitize 或 HTML 逆向。
function parseForEditor(raw) {
  if (!editorEngine) throw new Error("__fluxdoCook.init() must be called first");
  if (typeof raw !== "string") throw new Error("编辑器原文必须是字符串");
  const parsed = editorEngine.parse(raw);
  const tokens = [];
  let lines;
  for (let i = 0; i < parsed.length; i++) {
    const token = parsed[i];
    const source = token.meta?.fluxdoSource;
    // 图表使用规范化后的引擎预览，回写保留原始参数（包括 svg）。
    if (source?.root && token.type === "graphviz") {
      lines ??= raw.replace(/\r\n?/g, "\n").split("\n");
      token.attrSet("rawMarkdown", lines.slice(source.startLine, source.endLine).join("\n"));
    }
    // 这些扩展没有可无损回写的可视节点。按官方规则实际消费的顶层范围
    // 保留整段源码，由现有源码块承载。日历缺省时区会产生非 JSON 的 undefined。
    if (source?.root && (
      token.type === "div_calendar_wrap" ||
      token.type === "div_group_timezones" ||
      (token.type === "wrap_bbcode" && (
        token.attrGet("class") === "policy" ||
        token.attrGet("class") === "discourse-post-event"
      ))
    )) {
      const { startLine, endLine, tokenCount } = source;
      lines ??= raw.replace(/\r\n?/g, "\n").split("\n");
      tokens.push({
        type: "html_block", tag: "", nesting: 0, block: true, hidden: false,
        content: lines.slice(startLine, endLine).join("\n"),
        map: [startLine, endLine], markup: "", info: "",
      });
      i += tokenCount - 1;
      continue;
    }
    tokens.push(token);
    if (token.type !== "fence") continue;
    const info = extractTokenInfo(token.info, editorEngine.options.engine);
    if (info?.attributes.ai === "true") {
      token.attrSet("aiFenceOptions", info.options);
    }
  }
  return JSON.stringify(serializeEditorTokens(tokens));
}

function cook(raw) {
  if (!engine) {
    throw new Error("__fluxdoCook.init() must be called first");
  }
  return engine.cook(raw);
}

// ---------------------------------------------------------------------------
// onebox seed：Dart 侧请求 /onebox 与 /inline-onebox 后把结果灌进
// pretty-text 的缓存，下一次 cook 时 onebox feature 直接命中——
// 与 Discourse web 预览「异步取回后再渲染」同一套缓存机制。
// ---------------------------------------------------------------------------

// 块级 onebox：/onebox 返回的 HTML 片段（aside.onebox…）。
// oneboxer-cache 的 lookupCache 读 `.outerHTML`，Discourse web 里存的是
// DOM 元素，这里裸引擎没有 DOM，用同形对象即可。
function seedOnebox(url, html) {
  // 首个标签注入 data-fluxdo-onebox-url 标记:站内话题的 onebox HTML
  // 是 aside.quote(与真引用卡同形),Dart 解析层靠此标记区分「onebox
  // 展开物(raw=裸 URL)」与「用户手写引用(raw=[quote])」——序列化
  // 写错即毁帖。标记只存在于编辑器预览 cook,服务端 cooked 永远没有。
  const cleanUrl = url.replace(/\/$/, "");
  const marked = String(html).replace(
    /<([a-zA-Z][\w-]*)/,
    (m, tag) =>
      `<${tag} data-fluxdo-onebox-url="${cleanUrl.replace(/"/g, "&quot;")}"`
  );
  setOneboxCache(cleanUrl, { outerHTML: marked });
  return "ok";
}

// 行内 onebox：/inline-onebox 返回的 {url, title, css_class}。
function seedInlineOnebox(url, title, cssClass) {
  applyCachedInlineOnebox(url, {
    url,
    title: title || null,
    css_class: cssClass || null,
  });
  return "ok";
}

globalThis.__fluxdoCook = {
  init,
  cook,
  parseForEditor,
  seedOnebox,
  seedInlineOnebox,
  isReady: () => engine != null,
};
