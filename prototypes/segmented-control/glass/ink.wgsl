// Shared by Metal and WebGPU. Inverse map, in the caller's pixel units.
// The face magnifies gently. A stronger radial shift follows each rounded
// end and goes to zero at the rim, where the uncovered ink must join it.
// xy = offset of source texel, z = signed distance for the ink transition.
fn prismRay(p: vec2f, halfSize: vec2f, gain: f32) -> vec3f {
  let r = max(0.01, min(halfSize.x, halfSize.y));
  let q = sign(p) * max(abs(p) - (halfSize - vec2f(r)), vec2f(0.0));
  let d = length(q);
  let t = d / r;
  let falloff = 1.0 - smoothstep(0.84, 1.0, t);
  let face = min(0.071, 0.16 * r / max(r, max(halfSize.x, halfSize.y)));
  let edge = 0.17 * smoothstep(0.42, 0.94, t);
  return vec3f(-(p * face + q * edge) * (gain * falloff), d - r);
}
