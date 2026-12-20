#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The Round 3 ripple, drawn live on the phone (backend/factcheck/background.py, _ripple and build).
// field: the thumbnail's shape, 0..1, the hills the rings follow. The rings are bands of
// cos(2*pi*rings*u + phase): raising phase rolls them outward. st: 8 stops of [position, r, g, b].
static float sstep(float a, float b, float x) {
    float t = clamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

[[ stitchable ]] half4 limboWrap(float2 pos, half4 color, float2 size, texture2d<half> field,
                                 device const float *st, int n, float phase, float expo, float calm,
                                 float ceiling, float rings, float grain, float seed) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = pos / size;
    float u = float(field.sample(s, uv).r);
    float band = pow(0.5 - 0.5 * cos(6.2831853 * rings * u + phase), 1.3);
    float T = band * (0.25 + 0.75 * u) * sstep(0.0, 0.3, u);
    T *= 1.0 - calm * sstep(0.12, 0.3, uv.y) * sstep(0.78, 0.6, uv.y);
    float x = clamp(T * ceiling, 0.0, 1.0);
    int k = n / 4;
    float3 base = float3(st[1], st[2], st[3]);
    float3 c = base;
    for (int i = 0; i < k - 1; i++) {
        float p0 = st[i * 4], p1 = st[(i + 1) * 4];
        if (x >= p0 && x <= p1) {
            float f = (x - p0) / max(p1 - p0, 1e-4);
            f = f * f * (3.0 - 2.0 * f);
            c = mix(float3(st[i * 4 + 1], st[i * 4 + 2], st[i * 4 + 3]),
                    float3(st[(i + 1) * 4 + 1], st[(i + 1) * 4 + 2], st[(i + 1) * 4 + 3]), f);
        }
    }
    float3 rgb = base + (c - base) * expo;
    // Bright hues (greens, yellows) read far brighter than the rest: past a soft knee, scale the color
    // down (hue and saturation kept) so no glow outshines the text on it.
    float l = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    const float knee = 0.30;
    if (l > knee) rgb *= (knee + (l - knee) * 0.35) / l;
    float g = fract(sin(dot(floor(pos) + seed, float2(12.9898, 78.233))) * 43758.5453) - 0.5;
    rgb += g * grain * 1.6;
    return half4(half3(clamp(rgb, 0.0, 1.0)), 1.0);
}
