// Draw all the visible surfaces in one ordered pass, including both
// magnified axes and any checkerboard-backed swatches.
struct Strip {
    area: vec4f,
    shape: vec4f,
    lens: vec4f,
    color: vec4f,
}
struct Scene {
    screen: vec4f,
    strips: array<Strip, 64>,
}
struct Vertex {
    @builtin(position) position: vec4f,
    @location(0) local: vec2f,
    @location(1) @interpolate(flat) index: u32,
}
@group(0) @binding(0) var<uniform> scene: Scene;

@vertex fn samplePoint(@builtin(vertex_index) i: u32, @builtin(instance_index) index: u32) -> Vertex {
    let uv = vec2f(f32(i & 1u), f32(i >> 1u));
    let strip = scene.strips[index];
    let pad = strip.shape.z;
    let p = mix(vec2f(-pad), strip.area.zw + vec2f(pad), uv);
    let unit = (strip.area.xy + p) / scene.screen.xy;
    return Vertex(vec4f(2.0 * unit.x - 1.0, 1.0 - 2.0 * unit.y, 0.0, 1.0), p, index);
}

@fragment fn sampleColor(v: Vertex) -> @location(0) vec4f {
    let strip = scene.strips[v.index];
    return irisPixel(v.local, vec4f(strip.area.zw, strip.shape.xy), strip.color, strip.lens, scene.screen.z);
}
