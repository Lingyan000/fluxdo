#version 460 core
#include <flutter/runtime_effect.glsl>

precision highp float;

// 输入纹理尺寸由引擎写入。其余距离均为物理像素。
uniform vec2 uSize;
uniform vec4 uKernel; // 峰值标准差、渐变跨度、终点、阶段
uniform vec3 uGrid; // 宽度、是否组合滤镜、半径曲线系数
uniform vec4 uSpans; // 步长为 16、8、3 的完整行间隔数，以及细节恢复区高度
uniform float uOpacity;
uniform sampler2D uSource;
out vec4 fragColor;

vec4 readSource(vec2 uv) {
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  uv.y = 1.0 - uv.y;
#endif
  return texture(uSource, uv);
}

vec4 convolve(vec2 p, float row, float stepX, float columns) {
  bool horizontal = uKernel.w > 0.5;
  // 整个背景共用一条连续的半径曲线，分辨率仅改变卷积的采样间距。
  float t = clamp((uKernel.z - row) / uKernel.y, 0.0, 1.0);
  float r = t * mix(uGrid.z, 1.0, t);
  float u = r * (2.0 - r);
  float sigma = uKernel.x * smoothstep(0.0, 1.0, u);
  // 靠近正文时让半径逐行收小，避免清晰原图叠在大半径的光晕上。
  float distancePx = max(uKernel.z - row, 0.0);
  float blend = smoothstep(0.5 * uSpans.w, 1.25 * uSpans.w, distancePx);
  sigma = mix(min(sigma, distancePx * 0.098), sigma, blend);
  vec2 lower = vec2(0.5) / uSize;
  vec2 upper = vec2(1.0) - lower;
  vec2 center = vec2(p.x * stepX - (stepX - 1.0), row);
  vec2 axis = vec2(0.0, 1.0 / uSize.y);
  if (horizontal) {
    center = p;
    upper.x = (columns - 0.5) / uSize.x;
    axis = vec2(1.0 / uSize.x, 0.0);
    // 两列预滤波和线性重建分别贡献 0.25 和 0.75 的方差。
    if (stepX > 1.0) sigma = sqrt(max(sigma * sigma - 1.0, 0.0)) * 0.5;
  }
  vec2 uv = clamp(center / uSize, lower, upper);
  vec4 sum = readSource(uv);
  if (sigma <= 0.25) return sum;
  float total = 1.0;
  float inv = -0.5 / (sigma * sigma);
  float limit = 2.75 * sigma;
  float a = exp(inv);
  float stepRatio = exp(2.0 * inv);
  float ratio = a * stepRatio;
  // 相邻两点合并为一次线性采样，最外侧点按小数权重平滑加入。
  // 顶部翻折回画面内，防止首行像素被复制成大片阴影。
  for (float x = 1.0; x <= 88.0; x += 2.0) {
    float remaining = limit + 1.0 - x;
    if (remaining <= 0.0) break;
    float b = a * ratio;
    ratio *= stepRatio;
    float wb = b * clamp(remaining - 1.0, 0.0, 1.0);
    float w = a * min(remaining, 1.0) + wb;
    a = b * ratio;
    ratio *= stepRatio;
    vec2 d = axis * (x + wb / max(w, 1e-8));
    vec2 neg = uv - d;
    neg.y = abs(neg.y);
    sum += w * (readSource(min(uv + d, upper)) + readSource(max(neg, lower)));
    total += 2.0 * w;
  }
  // 与透明平台层重叠时，预乘颜色和不透明度按同一组权重卷积。
  return sum / total;
}

void main() {
  bool restore = uKernel.w > 1.5;
  // compose 的外层输入可能在四周各多出一个透明像素。
  float pad = restore && uGrid.y > 0.5
      ? clamp((uSize.x - uGrid.x) * 0.5, 0.0, 1.0) : 0.0;
  vec2 p = floor(FlutterFragCoord().xy) + vec2(0.5 - pad);
  float y = p.y - 0.5;
  float h16 = 16.0 * uSpans.x;
  float h8 = h16 + 1.0 + 8.0 * uSpans.y;
  float h3 = h8 + 1.0 + 3.0 * uSpans.z;
  // 竖向和横向共用同一份压缩布局。还原时用逆映射一次双线性插值取回结果。
  if (uKernel.w > 2.5) {
    // 根层只提供共享背景。透明输出保留原始画面，不重复遮色。
    fragColor = vec4(0.0);
  } else if (restore) {
    float packedY = p.y - 15.0 * min(y / 16.0, uSpans.x)
        - 7.0 * clamp((y - h16 - 1.0) / 8.0, 0.0, uSpans.y)
        - 2.0 * clamp((y - h8 - 1.0) / 3.0, 0.0, uSpans.z);
    float packedX = y <= h3 ? (p.x + 1.0) * 0.5 : p.x;
    vec2 uv = (vec2(packedX, packedY) + vec2(pad)) / uSize;
    vec4 color = readSource(uv);
    // 小半径处逐渐补回背景高频细节，保持原生视图上方的透明度。
    float detail = smoothstep(uKernel.z - 0.25 * uSpans.w, uKernel.z, p.y);
    // 标题区不能透出清晰原文。仅下沿随滚动进度恢复细节。
    float body = smoothstep(1.25 * uSpans.w, 1.5 * uSpans.w, uKernel.z - p.y);
    fragColor = color * ((1.0 - detail * detail) * mix(uOpacity, 1.0, body));
  } else {
    y += 15.0 * min(y, uSpans.x);
    y += 7.0 * clamp(y - h16 - 1.0, 0.0, uSpans.y);
    y += 2.0 * clamp(y - h8 - 1.0, 0.0, uSpans.z);
    float row = y + 0.5;
    float stepX = y <= h3 ? 2.0 : 1.0;
    float columns = ceil(uGrid.x / stepX) + stepX - 1.0;
    fragColor = vec4(0.0);
    if (y < ceil(uKernel.z) && p.x <= columns) {
      fragColor = convolve(p, row, stepX, columns);
    }
  }
}
