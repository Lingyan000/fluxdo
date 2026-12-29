#version 460 core
#include <flutter/runtime_effect.glsl>

// Copyright 2026, compose-miuix-ui contributors
// SPDX-License-Identifier: Apache-2.0
// 动态背景的来源及许可见 assets/licenses/miuix.txt。
precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform float uDay;
uniform float uBend;
uniform float uLightStrength;
uniform vec3 uBase;
uniform vec3 uLight;
uniform vec2 uLightAt;
uniform vec2 uPoint0;
uniform vec3 uColor0;
uniform vec2 uPoint1;
uniform vec3 uColor1;
uniform vec2 uPoint2;
uniform vec3 uColor2;
uniform vec2 uPoint3;
uniform vec3 uColor3;
out vec4 fragColor;

// 固定在屏幕坐标的弱抖动，压低深色渐变的色带，不随时间闪烁。
float grain(vec2 p) {
    vec3 a = fract(p.xyx * 0.1031);
    a += dot(a, a.yzx + 33.33);
    return fract((a.x + a.y) * a.z) - 0.5;
}

float glow(vec2 p) {
    return exp2(-dot(p, p));
}

// 在相邻网格间平滑插值，缓慢改变雾的浓淡。
float mist(vec2 p) {
    vec2 cell = floor(p);
    vec2 f = smoothstep(vec2(0.0), vec2(1.0), fract(p));
    float a = mix(grain(cell), grain(cell + vec2(1.0, 0.0)), f.x);
    float b = mix(grain(cell + vec2(0.0, 1.0)), grain(cell + 1.0), f.x);
    return mix(a, b, f.y);
}

// 固定星位，由雾的浓淡改变可见度。
float stars(vec2 p) {
    vec2 cell = floor(p);
    float n = grain(cell + 0.65) + 0.5;
    vec2 center = vec2(grain(cell + 0.2), grain(cell + 45.72)) * 0.78 + 0.5;
    vec2 d = fract(p) - center;
    return smoothstep(0.56, 0.99, n) * (0.83 * glow(d * 38.0) + 0.17 * glow(d * 12.0));
}

float coverage(vec2 p, vec2 center) {
    return 1.0 - smoothstep(0.0, 1.0, length(p - center));
}

void main() {
    vec2 px = FlutterFragCoord().xy;
    vec2 uv = px / uSize;
    vec2 p = vec2(uv.x, 1.0 - uv.y / 0.88);

    // 同一片光在中间与边缘的移动速度略有不同，避免看见几个独立的圆斑。
    float cloud = mist(uv * 1.5 - uTime * vec2(0.48, 0.52));
    p += 0.054 * vec2(cloud, mist(uv * 1.5 + 0.33 * uTime));
    vec2 delta = uv - 0.5;
    float arc = uBend * (1.0 - 2.0 * dot(delta, delta));
    float s = sin(arc);
    float c = cos(arc);
    p = 0.5 + mat2(c, s, -s, c) * (p - 0.5);

    // 四个色心依次覆盖，雾只调整局部的饱和度和明度。
    vec3 rgb = mix(uBase, uColor0, coverage(p, uPoint0));
    rgb = mix(rgb, uColor1, coverage(p, uPoint1));
    rgb = mix(rgb, uColor2, coverage(p, uPoint2));
    rgb = mix(rgb, uColor3, coverage(p, uPoint3));
    float peak = max(rgb.r, max(rgb.g, rgb.b));
    rgb = mix(rgb, vec3(peak), 0.14 * (cloud + 0.5));
    rgb += 0.073 * uDay * (cloud + 0.5);
    float light = 1.0 - smoothstep(0.0, 0.57, length(p - uLightAt));
    rgb = mix(rgb, uLight, uLightStrength * light);

    // 底部保留流动，降低透过半透明列表的色差。
    float lower = (uv.y - 0.88) * 3.4;
    rgb = mix(rgb, uBase, 0.31 * exp2(-lower * lower) * (1.0 - 0.43 * uDay));
    float dust = stars(px / 22.0) * (0.055 + 0.12 * light + 0.07 * cloud);
    rgb = mix(rgb, uLight, dust);
    fragColor = vec4(rgb + grain(px) * (3.8 / 255.0), 1.0);
}
