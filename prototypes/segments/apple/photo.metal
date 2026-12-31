        // Only the preview photograph has a negative dim value. Match the CSS
        // and WGSL treatment on straight colour, then restore premultiplied alpha.
        if (in.params4.z < -0.5 && texS.a > 0.001) {
            float3 c = texS.rgb / texS.a;
            float3 y = float3(dot(c, float3(0.2126, 0.7152, 0.0722)));
            c = in.params4.z < -1.5 ? (y - 0.5) * 1.13 + 0.5 : (mix(y, c, 1.86) - 0.5) * 1.12 + 0.5;
            texS.rgb = saturate(c) * texS.a;
        }
