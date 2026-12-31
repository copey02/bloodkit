        // A pressed selection samples the same pyramid as its track. Displace the
        // sample through a rounded edge and leave the type above it undistorted.
        if (in.params4.x > 0.5) {
            if (coverage <= 0.001) discard_fragment();
            float lift = in.params4.z;
            float depth = max(-dPt, 0.0);
            float rim = 1.0 - smoothstep(0.0, min(14.0, halfPt.y * 0.68), depth);
            float2 bend = (nrm * rim * (10.0 + lift * 5.0) + pPt * (0.08 + 0.09 * lift)) * in.params4.y;
            float sigma = max(0.4, in.params2.y * (0.36 - 0.23 * rim));
            float2 uv = in.sampleUV - bend * backing * in.invRes;
            float3 glass = frostedBackdrop(glassMipTex, uv, float2(0.0005), max(in.uvScale - float2(0.0005), float2(0.002)),
                                           in.invRes, sigma * backing, 1.0, in.borderColor.rgb);
            float milk = 0.52 + in.fillColor.a * 0.42 - rim * 0.39 - lift * 0.14;
            float spec = powr(abs(dot(nrm, normalize(float2(0.55, 0.84)))), 3.0);
            float edge = saturate(0.5 + (dPt + max(0.55, 0.9 / backing)) / aaPt);
            float glint = edge * (0.24 + 0.67 * spec) + rim * rim * (0.07 + 0.13 * spec);
            float bevel = exp(-abs(depth - 1.55) * 0.9) * 0.105;
            float3 face = mix(glass, in.fillColor.rgb, milk) * (1.0 - bevel);
            return float4(saturate(mix(face, float3(1.0), glint)), coverage * opacity);
        }
