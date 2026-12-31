struct Material {
  body: vec4f,     // half size, corner radius, tension
  bead: vec4f,     // trailing bead offset, radius, opaque
  optics: vec4f,   // refraction, saturation, blur in points, dark ink
  face: vec4f,     // sRGB, amount
  crop: vec4f,     // centre UV, UV per point
  screen: vec4f,   // canvas centre in pixels, points per pixel, opacity
}
@group(0) @binding(0) var<uniform> u: Material;
@group(0) @binding(1) var photo: texture_2d<f32>;
@group(0) @binding(2) var lensSampler: sampler;

@vertex fn vertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
  return vec4f(array(vec2f(-1,-1),vec2f(3,-1),vec2f(-1,3))[i],0,1);
}

fn backdrop(p:vec2f, n:vec2f, ray:vec4f) -> vec3f {
  let uv = u.crop.xy+(p-n*ray.x)*u.crop.zw;
  let px = f32(textureDimensions(photo).x)*u.crop.z;
  let radius = u.optics.z*(1.0-ray.w);
  let lod = clamp(log2(max(1.0,px*radius*1.8)),0.0,f32(textureNumLevels(photo)-1u));
  var rgb = textureSampleLevel(photo,lensSampler,uv,lod).rgb;
  if (ray.y>0.005) {
    let split = n*ray.y*u.crop.zw;
    rgb.r = textureSampleLevel(photo,lensSampler,uv+split,lod).r;
    rgb.b = textureSampleLevel(photo,lensSampler,uv-split,lod).b;
  }
  return rgb;
}

@fragment fn glass(@builtin(position) pixel:vec4f) -> @location(0) vec4f {
  let p = (pixel.xy-u.screen.xy)*u.screen.z;
  let q = lensSurface(p,u.body,u.bead);
  let alpha = saturate(0.5-q.x/u.screen.z);
  let shadow = lensShadow(q,u.body.w);
  if (alpha<=0.0) { return shadow*u.screen.w; }
  var rgb = u.face.rgb;
  if (u.bead.w>0.5) {
    rgb = mix(rgb,vec3f(1.0)-rgb,saturate(0.5+(q.x+1.5)/u.screen.z));
  } else {
    let ray = lensRay(max(0.0,-q.x),u.body,u.optics.x);
    rgb = lensFinish(backdrop(p,q.yz,ray),p,q,ray,u.body,u.optics,u.face,u.screen.z);
  }
  return mix(shadow,vec4f(rgb,1.0),alpha)*u.screen.w;
}
