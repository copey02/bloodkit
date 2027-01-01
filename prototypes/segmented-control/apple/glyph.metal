    if (in.prismLens.z < -2.0) {
        float3 ray = prismSample(in.position.xy, in.prismLens);
        float2 unit = (in.position.xy + ray.xy - in.prismRect.xy) / max(in.prismRect.zw, 0.01);
        if (any(unit < 0.0) || any(unit >= 1.0)) discard_fragment();
        float2 uv = mix(in.prismUV.xy, in.prismUV.zw, unit);
        float4 glyph = atlasTex.sample(s, uv, level(0.0));
        float3 color = mix(in.color.rgb, 1.0 - in.color.rgb, saturate(0.5 - ray.z));
        float coverage = in.isR8Mono > 0.5 ? glyph.r : glyph.a;
        float gamma = mix(1.0, 0.8, smoothstep(0.20, 0.82, color.g));
        return float4(color, pow(saturate(coverage), gamma) * in.color.a);
    }
