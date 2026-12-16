// 参数由 WebView 按值传入。仅在隔离的本地页面排版，导出静态位图。
let xml;
try {
  if (engine) {
    xml = vizRenderStringSync(source, { engine, format: "svg" });
  } else {
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: "strict",
      suppressErrorRendering: true,
      theme: dark ? "dark" : "default",
      htmlLabels: false,
      flowchart: { htmlLabels: false },
      secure: [
        "secure", "securityLevel", "startOnLoad", "maxTextSize", "maxEdges",
        "suppressErrorRendering", "htmlLabels", "flowchart", "dompurifyConfig",
      ],
    });
    xml = (await mermaid.render("diagram", source)).svg;
  }
  const doc = new DOMParser().parseFromString(xml, "image/svg+xml");
  const svg = doc.documentElement;
  if (svg.localName !== "svg") throw new Error("SVG");
  svg.querySelectorAll("script,image,iframe,object,embed").forEach(el => el.remove());
  // 少数图类型始终输出 HTML 标签。保留文字，避免含 foreignObject 的画布禁止导出。
  for (const el of svg.querySelectorAll("foreignObject")) {
    const label = doc.createElementNS(svg.namespaceURI, "text");
    label.setAttribute("x", el.getAttribute("x") || "0");
    label.setAttribute("y", String((parseFloat(el.getAttribute("y")) || 0) + 14));
    label.textContent = el.textContent;
    el.replaceWith(label);
  }
  const box = svg.viewBox.baseVal;
  const width = box.width || parseFloat(svg.getAttribute("width"));
  const height = box.height || parseFloat(svg.getAttribute("height"));
  if (!(width > 0 && height > 0)) throw new Error("SVG");
  const scale = Math.min(3, 4096 / Math.max(width, height),
                         Math.sqrt(6000000 / (width * height)));
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(width * scale));
  canvas.height = Math.max(1, Math.round(height * scale));
  svg.style.maxWidth = "none";
  svg.setAttribute("width", canvas.width);
  svg.setAttribute("height", canvas.height);
  const image = new Image();
  await new Promise((resolve, reject) => {
    image.onload = resolve;
    image.onerror = () => reject(new Error("SVG"));
    image.src = "data:image/svg+xml;charset=utf-8," +
        encodeURIComponent(new XMLSerializer().serializeToString(svg));
  });
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = dark && !engine ? "#333" : "#fff";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.drawImage(image, 0, 0);
  return { png: canvas.toDataURL("image/png").split(",")[1] };
} catch (error) {
  return { error: String(error.message || error).trim().slice(0, 320) };
} finally {
  document.body.replaceChildren();
}
