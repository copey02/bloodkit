// Shared with Metal. Units are points, colors are encoded sRGB. The
// only animated quantity in the lens is its radius, never its center.
fn irisHue(t:f32) -> vec3f {
    let h = t * 6.0;
    return clamp(vec3f(abs(h-3.0)-1.0, 2.0-abs(h-2.0), 2.0-abs(h-4.0)), vec3f(0.0), vec3f(1.0));
}

fn irisColor(p:vec2f, box:vec4f, hsv:vec4f) -> vec3f {
    let uv = clamp(p / box.xy, vec2f(0.0), vec2f(1.0));
    if (box.w < 0.5) {
        return (1.0-uv.y) * mix(vec3f(1.0), irisHue(hsv.x), uv.x);
    }
    if (box.w < 1.5) { return irisHue(uv.x); }
    let ink = hsv.z * mix(vec3f(1.0), irisHue(hsv.x), hsv.y);
    let tile = fract(0.5 * (floor(p.x*0.2) + floor(p.y*0.2)));
    return mix(vec3f(0.74 + tile*0.49), ink, uv.x);
}

// Return premultiplied color. Use the same local point for the gradient,
// the curved ray and the bright caustic around the glass perimeter.
fn irisPixel(p:vec2f, box:vec4f, hsv:vec4f, lens:vec4f, pixel:f32) -> vec4f {
    let edge = abs(p - box.xy*0.5) - box.xy*0.5 + vec2f(box.z);
    let sd = length(max(edge,vec2f(0.0))) + min(max(edge.x,edge.y),0.0) - box.z;
    let coverage = clamp(0.5-sd/pixel,0.0,1.0);
    let delta = p - lens.xy;
    let radial = length(delta);
    let dist = radial - lens.z;
    var result = vec4f(0.0);
    if (coverage > 0.0) {
        let base = irisColor(p,box,hsv);
        // Stationary, sub-byte dither prevents moving bands in the shadows.
        let noise = fract(52.982 * fract(dot(floor(p/pixel),vec2f(0.06711056,0.00583715)))) - 0.5;
        let rgb = clamp(base + vec3f(noise/255.0),vec3f(0.0),vec3f(1.0));
        result = vec4f(rgb * coverage, coverage);
    }
    if (dist > 14.0) { return result; }
    let reach = max(0.0,length(delta-vec2f(0.0,2.1))-lens.z);
    let shadow = 0.25*exp(-0.055*reach*reach) + 0.16*exp(-0.9*abs(dist));
    result = result * (1.0-shadow) + vec4f(0.0,0.0,0.0,shadow);
    let mask = clamp(0.5-dist/pixel,0.0,1.0);
    if (mask <= 0.0) { return result; }
    let u = radial/lens.z;
    let u2 = u*u;
    let bend = u2*u2*u2;
    let ray = 1.0/lens.w - 1.78*bend;
    let split = 0.071*bend;
    let center = irisColor(lens.xy + delta*ray,box,hsv);
    let red = irisColor(lens.xy + delta*(ray+split),box,hsv);
    let blue = irisColor(lens.xy + delta*(ray-split),box,hsv);
    let facing = dot(delta/max(radial,0.01),vec2f(-0.47,-0.883));
    let rim = smoothstep(0.48,0.98,u);
    let glint = pow(abs(facing),5.0)*rim;
    var rgb = vec3f(red.r,center.g,blue.b) * (1.0 - rim*0.32);
    rgb = mix(rgb,vec3f(1.0),glint*0.75 + 0.18*bend);
    let line = smoothstep(-2.5-pixel*0.5,-2.5+pixel*0.5,dist);
    let key = smoothstep(-0.45-pixel*0.5,-0.45+pixel*0.5,dist);
    rgb = mix(rgb,vec3f(1.0),line*(0.92+0.08*facing*facing));
    rgb = rgb * (1.0-0.34*key);
    return mix(result,vec4f(rgb,1.0),mask);
}
