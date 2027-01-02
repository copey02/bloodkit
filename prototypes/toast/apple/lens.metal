// The pyramid starts at quarter resolution. Crossfade from the actual
// scene below its first footprint. Between the first two scales, four
// offset taps soften the block edges that survive trilinear filtering.
static float3 lensSample(UIVertexOut in, texture2d<float> scene, texture2d<float> pyramid,
                         float2 uv, float sigma, float lod, float2 delta) {
    constexpr sampler s(address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 lo = in.invRes * 0.5, hi = max(lo, in.uvScale - lo);
    float4 value;
    if (delta.x > 0.0) {
        float2 other = float2(delta.x, -delta.y);
        value = 0.25 * (pyramid.sample(s, clamp(uv + delta, lo, hi), level(lod))
                      + pyramid.sample(s, clamp(uv - delta, lo, hi), level(lod))
                      + pyramid.sample(s, clamp(uv + other, lo, hi), level(lod))
                      + pyramid.sample(s, clamp(uv - other, lo, hi), level(lod)));
    } else {
        uv = clamp(uv, lo, hi);
        value = pyramid.sample(s, uv, level(lod));
        if (sigma < 1.7) value = mix(scene.sample(s, uv, level(0.0)), value, sigma / 1.7);
    }
    return value.rgb + in.borderColor.rgb * saturate(1.0 - value.a);
}

static float3 lensBackdrop(UIVertexOut in, texture2d<float> scene, texture2d<float> pyramid,
                           float2 n, float4 ray) {
    float2 stepUV = n * in.params1.w * in.invRes;
    float2 uv = in.sampleUV - stepUV * ray.x;
    float sigma = in.params4.z * in.params1.w;
    float lod = min(4.0, glassMipLevel(sigma));
    float hop = 0.75 * sqrt(max(0.0, sigma * sigma - 2.89)) * (1.0 - smoothstep(3.0, 9.0, sigma));
    float2 delta = in.invRes * hop;
    float3 rgb = lensSample(in, scene, pyramid, uv, sigma, lod, delta);
    if (ray.y > 0.005) {
        float2 split = stepUV * ray.y;
        rgb.r = lensSample(in, scene, pyramid, uv + split, sigma, lod, delta).r;
        rgb.b = lensSample(in, scene, pyramid, uv - split, sigma, lod, delta).b;
    }
    return rgb;
}

static float4 toastPixel(UIVertexOut in, texture2d<float> scene, texture2d<float> pyramid) {
    float2 flip = float2(in.params1.y, 1.0);
    float pixel = 1.0 / in.params1.w;
    float2 p = in.localPos * flip * pixel;
    float3 q = lensSurface(p, in.params2, in.params3);
    float alpha = saturate(0.5 - q.x / pixel);
    float4 result = lensShadow(q, in.params2.w, p / pixel);
    if (alpha > 0.0) {
        float3 rgb = in.fillColor.rgb;
        if (in.params1.z > 0.5) {
            rgb = mix(rgb, 1.0 - rgb, saturate(0.5 + (q.x + 1.5) / pixel));
        } else {
            float4 optics = float4(in.params4.y, in.params1.x, in.params4.zw);
            float4 ray = lensRay(max(0.0, -q.x), in.params2, optics.x);
            float3 raw = lensBackdrop(in, scene, pyramid, q.yz * flip, ray);
            rgb = lensFinish(raw, p, q, ray, in.params2, optics, in.fillColor, pixel);
        }
        result = mix(result, float4(rgb, 1.0), alpha);
    }
    // This pass consumes straight alpha. WebGPU consumes premultiplied.
    return float4(result.rgb / max(0.0001, result.a), result.a * in.params0.w);
}
