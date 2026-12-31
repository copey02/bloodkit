// One Metal quad per slider. Evaluate the same rail at the pixel and at
// the refracted point so that both the filled track and ticks bend under glass.
// All geometry is in points. params3 and fillColorBottom hold the two lenses.
static float sliderStripe(float2 p, float start, float end, float radius, float scale) {
    float2 delta = p - float2(clamp(p.x, min(start, end), max(start, end)), 0.0);
    return saturate(0.5 - (length(delta) - radius) * scale);
}

static float4 sliderTrack(UIVertexOut in, float2 p) {
    float scale = in.params1.w, dark = in.params4.w;
    float3 ink = mix(float3(0.07, 0.12, 0.19), float3(0.97, 0.99, 1.0), dark);
    float left = in.params2.x, right = in.params2.z, steps = in.params2.w;
    float radius = in.params4.z * 0.5;
    if (steps > 0.0) {
        float t = (p.x - left) / max(1.0, right - left);
        float k = clamp(round(t * steps), 0.0, steps);
        bool major = int(k) % 5 == 0;
        float dx = abs(p.x - mix(left, right, k / steps)) - (major ? 1.05 : 0.68);
        float dy = abs(p.y + 2.0) - (major ? 10.0 : 6.0);
        float a = saturate(0.5 - max(dx, dy) * scale) * (major ? 0.84 : 0.54);
        float b = sliderStripe(p - float2(0.0, 13.0), left, right, max(1.0, radius * 0.5), scale);
        float3 hue = mix(float3(0.06, 0.47, 1.0), float3(1.0, 0.59, 0.08), saturate(t));
        return float4(ink * a + hue * b, a + b);
    }
    bool range = in.fillColorBottom.y > 0.0;
    float total = sliderStripe(p, left, right, radius, scale);
    float filled = sliderStripe(p, range ? in.params3.x : left,
                                range ? in.fillColorBottom.x : in.params3.x, radius, scale);
    float alpha = in.params1.z > 0.5 ? 1.0 : 0.37 + 0.13 * dark;
    float rest = max(0.0, total - filled) * alpha;
    return float4(ink * rest + in.fillColor.rgb * filled, rest + filled);
}

static float3 sliderSurface(float2 p, float2 size) {
    float radius = min(size.x, size.y) * 0.5;
    float2 extent = size * 0.5 - radius;
    float2 local = p - clamp(p, -extent, extent);
    float len = length(local);
    return float3(len - radius, local / max(0.0001, len));
}

static float4 sliderLens(UIVertexOut in, texture2d<float> pyramid, float2 p, float4 lens, float4 below) {
    float scale = in.params1.w, lift = lens.w, dark = in.params4.w;
    float2 xy = p - float2(lens.x, 0.0);
    float3 q = sliderSurface(xy, lens.yz);
    float sd = sliderSurface(xy - float2(0.0, 1.5 + 1.9 * lift), lens.yz).x;
    float shadow = exp(-max(0.0, sd) * 0.36) * (0.25 + 0.11 * lift);
    shadow *= 1.0 - smoothstep(26.0, 31.0, abs(p.y));
    float4 base = mix(below, float4(0.02, 0.05, 0.12, 1.0), shadow);
    float alpha = saturate(0.5 - q.x * scale);
    if (alpha <= 0.0) return base;
    float3 color;
    if (in.params1.z > 0.5) {
        float face = mix(1.0, 0.12, dark);
        color = float3(mix(face, 1.0 - face, saturate(0.5 + (q.x + 1.5) * scale)));
    } else {
        float depth = max(0.0, -q.x);
        float rim = 1.0 - smoothstep(0.0, min(lens.y, lens.z) * 0.35, depth);
        float2 bend = (q.yz * rim * (4.8 + 2.7 * lift) + xy * (0.15 + 0.09 * lift)) * in.params4.y;
        float2 uv = in.sampleUV - bend * float2(in.params1.y, 1.0) * scale * in.invRes;
        float sigma = max(0.45, in.params2.y * (0.49 - 0.27 * rim));
        float3 glass = frostedBackdrop(pyramid, uv, float2(0.0005), max(in.uvScale - 0.0005, float2(0.002)),
                                      in.invRes, sigma * scale, 1.0, in.borderColor.rgb);
        float4 detail = sliderTrack(in, p - bend);
        glass = mix(glass, glass * (1.0 - detail.a) + detail.rgb, 0.72);
        float milk = clamp(0.50 + 0.48 * in.fillColor.a - 0.31 * rim - 0.29 * lift, 0.06, 0.99);
        float lights = powr(abs(dot(q.yz, normalize(float2(0.48, 0.88)))), 3.0);
        float edge = saturate(0.5 + (q.x + max(0.65, 1.0 / scale)) * scale);
        float shine = edge * (0.32 + 0.66 * lights) + rim * rim * 0.23 * lights;
        float bevel = exp(-abs(depth - 1.45) * 1.15) * 0.14;
        float3 face = mix(float3(1.0), float3(0.61, 0.68, 0.75), dark);
        color = mix(glass, face, milk) * (1.0 - bevel) + 0.05 * (1.0 - rim);
        color = mix(color, float3(1.0), saturate(shine));
    }
    if (in.params2.w > 0.0) {
        float needle = saturate(0.5 - max(abs(xy.x) - 1.0, abs(xy.y) - lens.z * 0.27) * scale);
        color = mix(color, mix(float3(0.09, 0.12, 0.16), float3(1.0), dark), needle);
    }
    return mix(base, float4(saturate(color), 1.0), alpha);
}

static float4 sliderPixel(UIVertexOut in, texture2d<float> pyramid) {
    float2 p = in.localPos / in.params1.w;
    p.x = p.x * in.params1.y + 0.5 * in.rect.z / in.params1.w - 24.0;
    float4 c = sliderLens(in, pyramid, p, in.params3, sliderTrack(in, p));
    if (in.fillColorBottom.y > 0.0) c = sliderLens(in, pyramid, p, in.fillColorBottom, c);
    // BloodKit's UI pass blends straight alpha. The lens math uses premultiplied colour.
    return float4(c.rgb / max(c.a, 0.0001), c.a * in.params0.w);
}
