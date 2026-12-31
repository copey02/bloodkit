// The scene and its prefiltered pyramid are already bound by BloodKit.
// Level zero of the pyramid has a ~1.7 px footprint, so fade back to the
// original scene at the bevel and whenever the requested blur is smaller.
static float3 lensBackdrop(UIVertexOut in, texture2d<float> scene, texture2d<float> pyramid,
                           float2 n, float4 ray) {
    constexpr sampler s(address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 stepUV = n * in.params1.w * in.invRes;
    float2 lo = in.invRes * 0.5, hi = max(lo, in.uvScale - lo);
    float2 uv = clamp(in.sampleUV - stepUV * ray.x, lo, hi);
    float sigma = in.params4.z * in.params1.w * (1.0 - ray.w);
    float4 value;
    if (sigma < 1.7) {
        value = scene.sample(s, uv, level(0.0));
        if (sigma > 0.001) value = mix(value, pyramid.sample(s, uv, level(0.0)), sigma / 1.7);
    } else {
        float lod = sigma < 7.8 ? (sigma - 1.7) / 6.1 :
            sigma < 17.1 ? 1.0 + (sigma - 7.8) / 9.3 :
            sigma < 35.0 ? 2.0 + (sigma - 17.1) / 17.9 : 3.0 + saturate((sigma - 35.0) / 35.0);
        value = pyramid.sample(s, uv, level(lod));
    }
    float3 rgb = value.rgb + in.borderColor.rgb * saturate(1.0 - value.a);
    if (ray.y > 0.005) {
        float2 split = stepUV * ray.y;
        float4 red = scene.sample(s, clamp(uv + split, lo, hi), level(0.0));
        float4 blue = scene.sample(s, clamp(uv - split, lo, hi), level(0.0));
        float sharp = saturate(1.0 - sigma / 4.0);
        rgb.r = mix(rgb.r, red.r + in.borderColor.r * (1.0 - red.a), sharp);
        rgb.b = mix(rgb.b, blue.b + in.borderColor.b * (1.0 - blue.a), sharp);
    }
    return rgb;
}

static float4 toastPixel(UIVertexOut in, texture2d<float> scene, texture2d<float> pyramid) {
    float2 flip = float2(in.params1.y, 1.0);
    float pixel = 1.0 / in.params1.w;
    float2 p = in.localPos * flip * pixel;
    float3 q = lensSurface(p, in.params2, in.params3);
    float alpha = saturate(0.5 - q.x / pixel);
    float4 result = lensShadow(q, in.params2.w);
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
