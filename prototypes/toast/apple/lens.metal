// Coordinates in points relative to the body centre. Blend the SDF gradients
// along with the distances to carry the specular highlight across the neck.
static float3 toastSurface(float2 p, float4 body, float4 bead) {
    float2 q = abs(p) - body.xy + body.z;
    float2 edge = max(q, float2(0.0));
    float len = length(edge);
    float sd = len + min(0.0, max(q.x, q.y)) - body.z;
    float2 normal = sign(p) * (len > 0.001 ? edge / len :
        (q.x > q.y ? float2(1.0, 0.0) : float2(0.0, 1.0)));
    if (bead.z < 0.05) return float3(sd, normal);
    float2 tail = p - bead.xy;
    float l = length(tail);
    float k = min(bead.z * 1.8, 8.0 + body.w * 13.0);
    float weight = saturate(0.5 + 0.5 * (sd - l + bead.z) / k);
    float2 dir = mix(normal, tail / max(l, 0.001), weight);
    return float3(mix(sd, l - bead.z, weight) - k * weight * (1.0 - weight), dir / max(length(dir), 0.01));
}

static float4 toastPixel(UIVertexOut in, texture2d<float> pyramid) {
    float scale = in.params1.w, dark = in.params4.w, pull = in.params2.w;
    float2 flip = float2(in.params1.y, 1.0);
    float2 p = in.localPos * flip / scale;
    float3 q = toastSurface(p, in.params2, in.params3);
    float2 n = q.yz;
    float d = max(0.0, -q.x);
    float alpha = saturate(0.5 - q.x * scale);
    float shadowDist = max(0.0, q.x - n.y * (4.0 + 2.0 * pull));
    float a = (0.16 * exp(-shadowDist * 0.12) + 0.12 * exp(-abs(q.x) * 0.56)) * (1.0 - smoothstep(23.0, 32.0, q.x));
    float4 shadow = float4(0.018, 0.036, 0.085, 1.0) * a;
    float4 result = shadow;
    if (alpha > 0.0) {
        float3 face = mix(float3(1.0), float3(0.052, 0.062, 0.082), dark);
        float3 color;
        if (in.params1.z > 0.5) {
            color = mix(face, 1.0 - face, saturate(0.5 + (q.x + 1.5) * scale));
        } else {
            float rim = 1.0 - smoothstep(0.0, min(13.0, in.params2.y * 0.55), d);
            float2 bend = (n * rim * (9.5 + 7.0 * pull) + p * (0.075 + 0.06 * pull)) * in.params4.y;
            float2 uv = in.sampleUV - bend * flip * scale * in.invRes;
            float sigma = max(0.45, in.params4.z * (1.0 - 0.86 * rim));
            float3 frost = frostedBackdrop(pyramid, uv, float2(0.0005), max(in.uvScale - 0.0005, float2(0.002)),
                in.invRes, sigma * scale, 1.48, in.borderColor.rgb);
            float tint = clamp(0.44 + 0.51 * in.fillColor.a - rim * 0.40 - pull * 0.075, 0.05, 0.98);
            color = mix(frost, face, tint);
            float light = powr(abs(dot(n, normalize(float2(0.44, 0.898)))), 3.0);
            float edge = saturate(0.5 + (q.x + max(0.75, 1.0 / scale)) * scale);
            float glint = edge * (0.24 + 0.73 * light) + rim * rim * (0.08 + 0.20 * pull) * light;
            float caustic = exp(-abs(d - 3.2 - pull * 2.0) * 0.73) * (0.09 + 0.18 * pull) * light;
            color *= 1.0 - 0.12 * exp(-abs(d - 1.65) * 1.18);
            color = mix(color, float3(1.0), saturate(glint + caustic));
        }
        result = mix(shadow, float4(saturate(color), 1.0), alpha);
    }
    // The BloodKit pass expects straight alpha. WebGPU uses premultiplied.
    return float4(result.rgb / max(0.0001, result.a), result.a * in.params0.w);
}
