        // A negative dim field tags the prototype photo and carries its black point.
        if (in.params4.z <= -1.0 && texS.a > 0.001) {
            float3 c = texS.rgb / texS.a;
            float luminance = dot(c, float3(0.2126, 0.7152, 0.0722));
            float warm = in.tintColor.z;
            float3 white = float3(1.0 + 0.27 * warm, 1.0 - 0.045 * abs(warm), 1.0 - 0.33 * warm);
            float3 rgb = mix(float3(luminance), c, in.tintColor.y) * white * in.tintColor.x;
            texS.rgb = saturate(rgb + (in.params4.z + 1.0)) * texS.a;
        }
