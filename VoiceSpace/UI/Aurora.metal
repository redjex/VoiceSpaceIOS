#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Port of the Android AGSL aurora: soft, domain-warped light curtains in the lower half.
static float ribbon(float distance, float width) {
    float q = distance / width;
    float q2 = q * q;
    return 1.0 / (1.0 + q2 * (1.0 + 0.48 * q2));
}

[[ stitchable ]] half4 aurora(float2 position, half4 color, float2 resolution, float time, float reveal) {
    float2 uv = position / resolution;
    float x = uv.x;
    float y = uv.y - (1.0 - reveal) * 0.66;
    float t = time;
    float lift = smoothstep(0.48, 1.03, y);
    float bend = x + 0.19 * sin(y * 4.0 + t * 2.0);
    float w = sin(bend * 3.8 + t);
    float v = sin(bend * 7.1 - t * 2.0);
    float ridge1 = 0.85 + 0.11 * w + 0.045 * v;
    float ridge2 = 1.00 - 0.11 * w + 0.055 * v;
    float ridge3 = 0.77 + 0.085 * v;
    // Broad, feathered ribbons, not sharp lines or solid circles.
    float a = ribbon(y - ridge1, 0.19);
    float b = ribbon(y - ridge2, 0.26);
    float c = ribbon(y - ridge3, 0.14);
    // Folds within the curtains drift at different rates and disappear upwards.
    float fold = 0.64 + 0.36 * sin(bend * 11.0 + w * 1.6 - t * 3.0);
    float side = 0.7 + 0.3 * w;
    float haze = smoothstep(0.48, 1.2, y);
    float3 light = float3(0.035, 0.17, 0.37) * haze * 0.65;
    light += float3(0.055, 0.26, 0.48) * a * fold * 0.58;
    light += float3(0.025, 0.10, 0.40) * b * (1.0 - fold * 0.4) * 0.66;
    light += float3(0.15, 0.38, 0.49) * c * side * fold * 0.40;
    float3 base = float3(29.0 / 255.0);
    float3 result = base + light * lift * reveal * 0.90;
    // Sub-pixel dither avoids visible bands in the large, dark gradients.
    float3 hash = fract(float3(position.x, position.y, position.x) * 0.1031);
    hash += dot(hash, hash.yzx + 33.33);
    float grain = fract((hash.x + hash.y) * hash.z);
    result += (grain - 0.5) / 255.0 * smoothstep(0.48, 0.85, y) * reveal;
    return half4(half3(result), 1.0h);
}
