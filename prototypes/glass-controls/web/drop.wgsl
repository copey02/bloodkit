fn droplet(local:vec2f) -> vec4f {
  let flip = vec2f(u.accent.w,1.0);
  let p = local*flip;
  let r = p-vec2f(u.rail.z,0.0);
  let body = vec4f(u.drop.xy,min(u.drop.x,u.drop.y),u.body.w);
  let q = lensSurface(r,body,vec4f(0.0));
  let shift = glintOffset(r,q,body,u.optics.x);
  var raw = vec3f(0.0);
  if (u.bead.w<0.5 && q.x<u.screen.z) {
    let uv = u.crop.xy+(local-shift*flip)*u.crop.zw;
    raw = glintGrade(textureSampleLevel(photo,lensSampler,uv,0.0).rgb,u.grade);
  }
  return glintDrop(p,q,shift,raw,u.rail,u.drop,u.accent.xyz,u.body.w,u.screen.z,u.bead.w)*u.screen.w;
}
