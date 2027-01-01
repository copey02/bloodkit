// A bright edge and a short, soft inner reflection. d is in points,
// so the rim stays the same width at every display density.
fn quillRim(rgb: vec3f, d: f32, focus: vec4f, pixel: f32) -> vec3f {
  let line = saturate(0.5+(1.85-d)/pixel);
  let light = 0.26*exp(-d*0.32);
  return mix(rgb,focus.xyz,focus.w*saturate(0.86*line+light));
}
