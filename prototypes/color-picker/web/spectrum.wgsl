struct IrisUniforms {
    screen: vec4f,
    hsv: vec4f,
    field: vec4f,
    hue: vec4f,
    alpha: vec4f,
    loupe: vec4f,
    knobs: vec4f,
}
@group(0) @binding(0) var<uniform> iris: IrisUniforms;

@vertex fn triangle(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
    let x = f32((i << 1u) & 2u);
    let y = f32(i & 2u);
    return vec4f(2.0*x-1.0,2.0*y-1.0,0.0,1.0);
}

@fragment fn spectrum(@builtin(position) pos:vec4f) -> @location(0) vec4f {
    let pixel = iris.screen.x;
    let at = pos.xy * pixel - vec2f(iris.screen.y);
    let hsv = iris.hsv;
    let hue = iris.hue;
    let alpha = iris.alpha;
    let field = iris.field;
    var result = vec4f(0.0);
    if (abs(at.y-hue.y-hue.w*0.5) < 35.0) {
        let knob = vec4f(hsv.x*hue.z,hue.w*0.5,iris.knobs.x,2.75);
        result = irisPixel(at-hue.xy,vec4f(hue.zw,hue.w*0.5,1.0),hsv,knob,pixel);
    }
    if (abs(at.y-alpha.y-alpha.w*0.5) < 35.0) {
        let knob = vec4f(hsv.w*alpha.z,alpha.w*0.5,iris.knobs.y,2.75);
        let color = irisPixel(at-alpha.xy,vec4f(alpha.zw,alpha.w*0.5,2.0),hsv,knob,pixel);
        result = color + (1.0-color.a)*result;
    }
    if (iris.screen.w < 0.5) {
        let color = irisPixel(at-field.xy,vec4f(field.zw,iris.screen.z,0.0),hsv,iris.loupe,pixel);
        result = color + (1.0-color.a)*result;
    }
    return result;
}
