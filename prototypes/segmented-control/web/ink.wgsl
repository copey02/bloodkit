struct Lens {
  center: vec2f,
  halfSize: vec2f,
  color: vec4f,
  // Mask size, refraction gain, active flag.
  mask: vec4f,
}
@group(0) @binding(0) var<uniform> lens: Lens;
@group(0) @binding(1) var labels: texture_2d<f32>;
@group(0) @binding(2) var linearSampler: sampler;

@vertex fn vertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
  return vec4f(array(vec2f(-1,-1),vec2f(3,-1),vec2f(-1,3))[i],0,1);
}

@fragment fn ink(@builtin(position) pixel:vec4f) -> @location(0) vec4f {
  let ray = prismRay(pixel.xy - lens.center, lens.halfSize, lens.mask.z);
  let uv = (pixel.xy + ray.xy) / lens.mask.xy;
  let coverage = textureSampleLevel(labels,linearSampler,uv,0.0).a;
  let inside = lens.mask.w * saturate(0.5-ray.z);
  let rgb = mix(lens.color.rgb,vec3f(1.0)-lens.color.rgb,inside);
  return vec4f(rgb,1.0) * coverage;
}
