// 校验离线资源来源和图表运行时。此处只依赖 Node，DOM 排版另在 WebView 验证。
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { gunzipSync } from "node:zlib";
import vm from "node:vm";

const dir = new URL("../../../assets/diagrams/", import.meta.url);
function load(name, expected) {
  const js = gunzipSync(readFileSync(new URL(name + ".js.gz", dir)));
  assert.equal(createHash("sha256").update(js).digest("hex"), expected);
  return js.toString();
}

// mermaid@11.15.0 的 dist/mermaid.min.js。两个资产均由 gzip -n -9 -c 压缩。
const mermaid = load("mermaid-11.15.0", "70137e77bb273bb2ef972b86e8b0400cca8be53cb25bfc45911a186dc98665de");
const context = vm.createContext({ console, TextDecoder, TextEncoder, URL, setTimeout, clearTimeout });
vm.runInContext(mermaid, context);
assert.equal(typeof context.mermaid.render, "function");
context.mermaid.initialize({ startOnLoad: false, securityLevel: "strict" });
assert.equal(context.mermaid.detectType("flowchart LR\n A --> B"), "flowchart-v2");

// discourse@7ef75abb25 的 plugins/discourse-graphviz/public/javascripts/viz-3.0.1.js。
const viz = load("viz-3.0.1", "bdf1c5edcab4adb139f3fd8ca42790147ff438841040e9d09bb2c12a00779b18");
vm.runInContext(viz, context);
for (const engine of ["dot", "neato", "circo", "fdp", "osage", "twopi"]) {
  const svg = context.vizRenderStringSync("digraph G { A -> B }", { engine, format: "svg" });
  assert.match(svg, /<svg /);
  assert.match(svg, /<title>A&#45;&gt;B<\/title>/);
}
console.log("✓ 本地图表资源与固定版本匹配，Mermaid 和 Graphviz 六种布局可用");
