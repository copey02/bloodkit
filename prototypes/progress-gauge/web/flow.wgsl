fn fillGlass(local:vec2f) -> vec4f {
  let flip = vec2f(u.accent.w,1.0);
  let p = local*flip;
  let q = haloSurface(p,u.body,u.flow);
  if (q.x>16.0) { return vec4f(0.0); }
  let line = haloLevel(p,q,u.body,u.flow,u.motion.x);
  var raw = vec3f(0.0);
  if (u.bead.w<0.5 && q.x<u.screen.z) {
    let shift = haloBend(p,q,line,u.body,u.flow,u.optics.x);
    let uv = u.crop.xy+(local-shift*flip)*u.crop.zw;
    raw = textureSampleLevel(photo,lensSampler,uv,0.0).rgb;
  }
  return haloShade(p,q,line,raw,u.body,u.flow,u.accent.xyz,u.motion.y,u.screen.z,u.bead.w)*u.screen.w;
}
