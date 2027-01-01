// Keep the tag flat across the enlarged quad. Only the staged Prism glyphs
// use this path. The badge and its number must use the very same ray.
static float3 prismSample(float2 pixel, float4 tag) {
    if (tag.z >= -2.0) return float3(0.0, 0.0, 1.0);
    float2 halfSize = float2(-tag.z, floor(tag.w) / 16.0);
    return prismRay(pixel - tag.xy, halfSize, fract(tag.w) * 2.0);
}

static float4 prismBadge(UIVertexOut in) {
    float3 ray = prismSample(in.position.xy, in.params2);
    float2 radius = in.params1.zw * 0.5;
    float2 p = in.position.xy + ray.xy - in.params1.xy - radius;
    float2 q = max(abs(p) - (radius - radius.y), 0.0);
    float coverage = saturate(0.5 + radius.y - length(q));
    float3 color = mix(in.fillColor.rgb, 1.0 - in.fillColor.rgb, saturate(0.5 - ray.z));
    return float4(color, in.fillColor.a * coverage);
}
