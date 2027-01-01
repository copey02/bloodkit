// Point units. These scalar/vector functions also compile into the Metal
// pass. Each host supplies only the backdrop sampler and the output format.
fn lensSurface(p:vec2f, body:vec4f, bead:vec4f) -> vec3f {
  let q = abs(p) - body.xy + body.z;
  let edge = max(q,vec2f(0.0));
  let len = length(edge);
  let sd = len + min(0.0,max(q.x,q.y)) - body.z;
  var n = vec2f(0.0,1.0);
  if (q.x>q.y) { n=vec2f(1.0,0.0); }
  if (len>0.001) { n=edge/len; }
  n = n*sign(p);
  if (bead.z<0.05) { return vec3f(sd,n); }
  // The derivative of the smooth minimum blends the normals at the neck.
  let tail = p-bead.xy;
  let l = length(tail);
  let k = min(bead.z*1.8,8.0+body.w*13.0);
  let weight = saturate(0.5+0.5*(sd-l+bead.z)/k);
  let dir = mix(n,tail/max(l,0.001),weight);
  return vec3f(mix(sd,l-bead.z,weight)-k*weight*(1.0-weight),dir/max(0.01,length(dir)));
}

// A vertical incident ray passes through a rounded bevel and travels to
// the photo. tan(i-t) is evaluated directly to avoid inverse trig. No zoom
// or channel splitting on the flat face. z is Schlick reflectance.
fn lensRay(d:f32, body:vec4f, strength:f32) -> vec4f {
  let radius = min(body.x,body.y);
  let edge = 11.0+5.0*smoothstep(22.0,64.0,radius);
  let bevel = 1.0-smoothstep(0.0,max(0.01,min(edge,radius*0.44)),d);
  let si = 0.988*bevel;
  let ci = sqrt(1.0-si*si);
  let st = si/1.46;
  let ct = sqrt(1.0-st*st);
  let depth = min(edge,radius*0.46)*(1.0+0.30*body.w);
  let shift = strength*depth*(si*ct-ci*st)/(ci*ct+si*st);
  let grazing = 1.0-ci;
  let g2 = grazing*grazing;
  return vec4f(shift,min(0.55,shift*0.052),0.035+0.965*g2*g2*grazing,bevel);
}

// One code value peak to peak. Local pixels keep the grain attached to
// moving glass. A transparent shadow tail must stay exactly transparent.
fn lensNoise(px:vec2f) -> f32 {
  return (fract(52.9829189*fract(dot(px,vec2f(0.06711056,0.00583715))))-0.5)/255.0;
}

fn lensShadow(q:vec3f, pull:f32, px:vec2f) -> vec4f {
  let reach = max(0.0,q.x-q.z*(2.7+1.8*pull));
  let a = (0.15*exp(-reach*0.17)+0.055*exp(-abs(q.x)*0.91))*(1.0-smoothstep(23.0,32.0,q.x));
  return vec4f(0.01,0.02,0.04,1.0)*(a+lensNoise(px)*saturate(a*255.0));
}

// Use one continuous transfer over the whole material, including the bevel.
// The distance to the ink's opposite pole is x/(1+k*x), whose derivative
// is positive throughout the range. Scale RGB together to preserve hue.
fn lensFinish(raw:vec3f, p:vec2f, q:vec3f, ray:vec4f, body:vec4f, optics:vec4f, face:vec4f, pixel:f32) -> vec3f {
  let luma = vec3f(0.2126,0.7152,0.0722);
  let vivid = mix(vec3f(dot(raw,luma)),raw,optics.y);
  let base = mix(vivid,face.rgb,face.a);
  let frost = smoothstep(1.5,9.0,optics.z);
  let card = smoothstep(22.0,64.0,min(body.x,body.y));
  let y = dot(base,luma);
  let chroma = base-y;
  var color = base;
  if (optics.w>0.5) {
    let lit = mix(base,vec3f(0.61+0.35*y)+0.48*chroma,frost);
    color = vec3f(1.0)-(vec3f(1.0)-lit)/(1.0+mix(1.12,0.22,frost)*(1.0-dot(lit,luma)));
  } else {
    let dim = mix(vec3f(0.035)+0.965*base,vec3f(0.12+0.034*card+1.06*y)+0.72*chroma,frost);
    color = dim/(1.0+(1.39+0.84*card*frost)*sqrt(dot(dim*dim,luma)));
  }

  // One directional reflection confined to the outer contour.
  let d = max(0.0,-q.x);
  let light = dot(q.yz,normalize(vec2f(-0.54+0.36*body.w,-0.84)));
  let key = pow(max(0.0,light),6.0);
  let fill = pow(max(0.0,-light),8.0);
  let rim = saturate(0.5+(max(0.64,0.8*pixel)-d)/pixel);
  let shine = rim*(0.07+0.36*key+0.22*fill+0.22*ray.z);
  return saturate(mix(color,vec3f(1.0),shine)+lensNoise(p/pixel));
}
