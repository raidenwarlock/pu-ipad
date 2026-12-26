#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// hum: slow rings from the middle. splash: a wave around `touch`.
[[ stitchable ]] half4 puRipple(float2 p, SwiftUI::Layer layer, float2 size, float2 touch, float time, float hum, float splash) {
    float r0 = size.x * 0.5;
    float2 a = p - size * 0.5;
    float ra = length(a) / r0;
    float w1 = sin(ra * 20.0 - time * 4.0) * (1.0 - smoothstep(0.6, 1.0, ra)) * smoothstep(0.1, 0.35, ra);
    float2 b = p - touch;
    float rb = length(b) / r0;
    float w2 = sin(rb * 22.0 - time * 12.0) * exp(-rb * 2.2) * smoothstep(0.0, 0.08, rb);
    float2 off = a / (length(a) + 0.001) * w1 * hum + b / (length(b) + 0.001) * w2 * splash;
    half4 col = layer.sample(p + off);
    float light = w1 * min(hum, 4.0) * 0.022 + w2 * min(splash, 14.0) * 0.018;
    col.rgb += half(max(light, 0.0)) * col.a;
    return col;
}
