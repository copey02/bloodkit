// All lengths are in points. The canvas is centred at the moving body's centre.
struct Material {
  body: vec4f,     // half size, corner radius, tension
  bead: vec4f,     // trailing bead offset, radius, opaque
  optics: vec4f,   // refraction, tint, blur, dark
  crop: vec4f,     // centre UV, UV per point
  screen: vec4f,   // canvas centre in pixels, points per pixel, opacity
}
@group(0) @binding(0) var<uniform> u: Material;
@group(0) @binding(1) var photo: texture_2d<f32>;
@group(0) @binding(2) var lensSampler: sampler;

@vertex fn vertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
  return vec4f(array(vec2f(-1,-1),vec2f(3,-1),vec2f(-1,3))[i],0,1);
}

// The polynomial smooth minimum also provides the blend for the two normals.
// This preserves a continuous highlight as a drop breaks off or rejoins.
fn surface(p:vec2f) -> vec3f {
  let r = u.body.z;
  let q = abs(p) - u.body.xy + r;
  let edge = max(q,vec2f(0));
  let len = length(edge);
  let sd = len + min(0.,max(q.x,q.y)) - r;
  let normal = sign(p) * select(select(vec2f(0,1),vec2f(1,0),q.x>q.y),edge/max(.001,len),len>.001);
  if (u.bead.z < .05) { return vec3f(sd,normal); }
  let tail = p-u.bead.xy;
  let l = length(tail);
  let k = min(u.bead.z*1.8, 8.+u.body.w*13.);
  let weight = saturate(.5+.5*(sd-l+u.bead.z)/k);
  let dir = mix(normal,tail/max(l,.001),weight);
  return vec3f(mix(sd,l-u.bead.z,weight)-k*weight*(1.-weight),dir/max(.01,length(dir)));
}

fn backdrop(p:vec2f, blur:f32) -> vec3f {
  let uv = u.crop.xy+p*u.crop.zw;
  let px = f32(textureDimensions(photo).x)*u.crop.z;
  let lod = clamp(log2(max(1.,px*blur)),0.,f32(textureNumLevels(photo)-1u));
  let stepUV = u.crop.zw*blur*.75;
  var rgb = textureSampleLevel(photo,lensSampler,uv,lod).rgb*.4;
  for (var i=0; i<4; i++) {
    let dir = array(vec2f(.4,1),vec2f(-1,.4),vec2f(-.4,-1),vec2f(1,-.4))[i];
    rgb += textureSampleLevel(photo,lensSampler,uv+stepUV*dir,lod).rgb*.15;
  }
  return rgb;
}

@fragment fn glass(@builtin(position) pixel:vec4f) -> @location(0) vec4f {
  let p = (pixel.xy-u.screen.xy)*u.screen.z;
  let q = surface(p);
  let n = q.yz;
  let d = max(0.,-q.x);
  let dark = u.optics.w;
  let pull = u.body.w;
  let alpha = saturate(.5-q.x/u.screen.z);
  let shadowDist = max(0.,q.x-n.y*(4.+2.*pull));
  let a = (.16*exp(-shadowDist*.12)+.12*exp(-abs(q.x)*.56))*(1.-smoothstep(23.,32.,q.x));
  let shadow = vec4f(.018,.036,.085,1)*a;
  if (alpha<=0.) { return shadow*u.screen.w; }
  let face = mix(vec3f(1),vec3f(.052,.062,.082),dark);
  if (u.bead.w>.5) {
    return mix(shadow,vec4f(mix(face,vec3f(1)-face,saturate(.5+(q.x+1.5)/u.screen.z)),1),alpha)*u.screen.w;
  }

  let rim = 1.-smoothstep(0.,min(13.,u.body.y*.55),d);
  let bend = (n*rim*(9.5+7.*pull)+p*(.075+.06*pull))*u.optics.x;
  let frosted = backdrop(p-bend,u.optics.z*(1.-.86*rim));
  let lum = dot(frosted,vec3f(.213,.715,.072));
  let tint = clamp(.44+.51*u.optics.y-rim*.40-pull*.075,.05,.98);
  var color = mix(mix(vec3f(lum),frosted,1.48),face,tint);
  let light = pow(abs(dot(n,normalize(vec2f(.44,.898)))),3.);
  let edge = saturate(.5+(q.x+max(.75,u.screen.z))/u.screen.z);
  let glint = edge*(.24+.73*light)+rim*rim*(.08+.20*pull)*light;
  let caustic = exp(-abs(d-3.2-pull*2.)*.73)*(.09+.18*pull)*light;
  color *= 1.-.12*exp(-abs(d-1.65)*1.18);
  color = mix(color,vec3f(1.),saturate(glint+caustic));
  return mix(shadow,vec4f(saturate(color),1),alpha)*u.screen.w;
}
