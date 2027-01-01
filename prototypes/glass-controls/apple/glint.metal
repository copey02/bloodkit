// Convert between the web shader's premultiplied output and the native
// straight-alpha pass. Flip only geometry in RTL, never the photograph.
static float4 glintPixel(UIVertexOut in, texture2d<float> scene, texture2d<float> pyramid) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float mode = in.params1.x;
    float4 grade = in.fillColorBottom;
    if (mode >= 4.0) {
        float4 photo = scene.sample(s, in.sampleUV, level(0.0));
        // Fade behind the iPhone clock even when the user pushes exposure.
        float top = in.params0.x * in.params1.w;
        float shade = top > 0.0 ? 0.49 * (1.0 - smoothstep(top * 0.50, top * 1.43, in.localTopLeft.y)) : 0.0;
        return float4(glintGrade(photo.rgb, grade) * (1.0 - shade), photo.a);
    }
    float2 flip = float2(in.params1.y, 1.0);
    float pixel = 1.0 / in.params1.w;
    float2 p = in.localPos * flip * pixel;
    float4 body = in.params3;
    float4 optics = float4(in.params4.y, in.params2.z, in.params2.y, in.params4.w);
    float4 result;
    if (mode >= 2.0) {
        float4 rail = float4(in.params0.xy, in.params2.x, in.params2.w);
        float4 drop = float4(body.xy, body.z, mode == 3.0 ? 1.0 : 0.0);
        float2 r = p - float2(rail.z, 0.0);
        body.z = min(body.x, body.y);
        float3 q = lensSurface(r, body, float4(0.0));
        float2 shift = glintOffset(r, q, body, optics.x);
        float3 raw = float3(0.0);
        if (in.params1.z < 0.5 && q.x < pixel) {
            float2 uv = in.sampleUV - shift * flip * in.params1.w * in.invRes;
            raw = glintGrade(scene.sample(s, clamp(uv, in.invRes * 0.5, in.uvScale - in.invRes * 0.5), level(0.0)).rgb, grade);
        }
        result = glintDrop(p, q, shift, raw, rail, drop, in.borderColor.rgb, body.w, pixel, in.params1.z);
    } else {
        float3 q = lensSurface(p, body, float4(0.0));
        float alpha = saturate(0.5 - q.x / pixel);
        result = lensShadow(q, body.w, p / pixel);
        if (alpha > 0.0) {
            float3 rgb = in.fillColor.rgb;
            if (in.params1.z > 0.5) {
                rgb = mix(rgb, 1.0 - rgb, saturate(0.5 + (q.x + 1.5) / pixel));
            } else {
                float4 ray = lensRay(max(0.0, -q.x), body, optics.x);
                in.params4.z = optics.z;
                in.borderColor = float4(0.02, 0.04, 0.06, 1.0);
                float3 raw = glintGrade(lensBackdrop(in, scene, pyramid, q.yz * flip, ray), grade);
                rgb = lensFinish(raw, p, q, ray, body, optics, in.fillColor, pixel);
            }
            result = mix(result, float4(rgb, 1.0), alpha);
        }
    }
    return float4(result.rgb / max(0.0001, result.a), result.a * in.params0.w);
}
