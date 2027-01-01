// Same point-space sampler as WebGPU. BloodKit's blend state wants straight alpha.
static float4 irisSurface(UIVertexOut in) {
    float pixel = 1.0 / max(in.params1.w, 1.0);
    float2 p = in.localPos * float2(in.params1.y, 1.0) * pixel + in.params2.xy * 0.5;
    float4 color = irisPixel(p, in.params2, in.fillColor, in.params3, pixel);
    return float4(color.rgb / max(0.0001, color.a), color.a);
}

// The chip always represents the selected color, even when it is transparent.
static float4 irisChip(UIVertexOut in) {
    float pixel = 1.0 / max(in.params1.w, 1.0);
    float2 p = in.localPos * pixel;
    float distance = length(p) - in.params2.x;
    float edge = saturate(0.5 - distance / pixel);
    float tile = fract(0.5 * (floor(p.x * 0.2) + floor(p.y * 0.2)));
    float3 rgb = mix(float3(0.74 + tile * 0.49), in.fillColor.rgb, in.fillColor.a);
    rgb = mix(rgb, float3(1.0), 0.36 * saturate(1.5 + distance / pixel));
    float shadow = 0.2 * exp(-max(distance, 0.0) * 0.92);
    float alpha = edge + (1.0 - edge) * shadow;
    return float4(rgb * edge / max(0.0001, alpha), alpha);
}
