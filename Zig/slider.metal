#include <metal_stdlib>
using namespace metal;

// Same packed float4 layout as slider.zig. All positions are in view points.
struct Slider {
    float4 rail;       // width, height, track height, inset
    float4 thumb;      // left, size, highlight, gradient stop count
    float4 ticks[11];  // centre X, centre Y, half width, half height
    float4 edges[15];  // outward normals and offsets of the convex thumb
    float4 stops[8];
};

struct Vertex { float4 position [[position]]; float2 uv; };

vertex Vertex sliderVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
}

float4 over(float4 base, float3 rgb, float alpha) {
    return float4(rgb * alpha, alpha) + base * (1 - alpha);
}

float coverage(float distance, float aa) {
    return 1 - smoothstep(-aa, aa, distance);
}

fragment float4 sliderFragment(Vertex in [[stage_in]], constant Slider &s [[buffer(0)]]) {
    float2 p = in.uv * s.rail.xy;
    p.y -= s.rail.y * 0.5f;
    float aa = max(fwidth(p.x), fwidth(p.y)) * 0.6f;
    float4 color = 0;
    for (uint i = 0; i < 11; ++i) {
        float2 d = abs(p - s.ticks[i].xy) - s.ticks[i].zw;
        color = over(color, 0, 0.42f * coverage(max(d.x, d.y), aa));
    }
    float r = s.rail.z * 0.5f;
    float x = max(abs(p.x - s.rail.x * 0.5f) - (s.rail.x * 0.5f - r), 0.0f);
    float track = length(float2(x, p.y)) - r;
    color = over(color, 1, 0.13f * coverage(length(float2(x, p.y - 0.5f)) - r, aa));
    color = over(color, 0, 0.62f * coverage(track, aa));
    float u = saturate((p.x - s.rail.w) / max(1.0f, s.rail.x - 2 * s.rail.w)) * (s.thumb.w - 1);
    uint i = min(uint(u), uint(s.thumb.w) - 2);
    float4 stop = mix(s.stops[i], s.stops[i+1], u - float(i));
    color = over(color, stop.rgb, stop.a * coverage(track + s.rail.w, aa));

    float2 q = p - float2(s.thumb.x, -s.thumb.y * 0.5f);
    if (abs(q.x - s.thumb.y * 0.5f) < s.thumb.y * 0.5f + 5) {
        float edge = -100, shadow = -100;
        for (uint j = 0; j < 15; ++j) {
            float d = dot(float3(q, 1), s.edges[j].xyz);
            edge = max(edge, d);
            shadow = max(shadow, d - s.edges[j].y);
        }
        color = over(color, 0, 0.55f * coverage(shadow - 0.5f, 2.0f));
        color = over(color, 0, coverage(edge - 0.5f, aa));
        float t = saturate(q.y / s.thumb.y);
        float luminance = t < 0.5f ? mix(0.84f, 0.58f, t * 2) : mix(0.58f, 0.34f, 2 * t - 1);
        color = over(color, float3(luminance + s.thumb.z), coverage(edge + 0.5f, aa));
    }
    return color;
}
