#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// ConceptBackgroundView mesh: interior rows of the artwork move vertically; edges stay fixed.
[[ stitchable ]] float2 conceptWave(float2 position, float2 size, float top, float phase) {
    float height = size.y - top;
    if (position.y < top || height <= 0) return position;
    float t = phase * 2.0 * M_PI_F;
    float p = position.x / size.x * 24.0 * 0.61;
    float displacement = height * 0.026 * (sin(2.0 * t + p) - sin(p) + 0.4 * (sin(3.0 * t - p * 1.7) + sin(p * 1.7)));
    float v = (position.y - top) / height;
    return float2(position.x, position.y - displacement * 4.0 * v * (1.0 - v));
}
