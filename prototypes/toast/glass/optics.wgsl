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
  let bevel = 1.0-smoothstep(0.0,max(0.01,min(11.0,body.y*0.44)),d);
  let si = 0.988*bevel;
  let ci = sqrt(1.0-si*si);
  let st = si/1.46;
  let ct = sqrt(1.0-st*st);
  let depth = min(11.0,body.y*0.46)*(1.0+0.30*body.w);
  let shift = strength*depth*(si*ct-ci*st)/(ci*ct+si*st);
  let grazing = 1.0-ci;
  let g2 = grazing*grazing;
  return vec4f(shift,min(0.55,shift*0.052),0.035+0.965*g2*g2*grazing,bevel);
}

fn lensShadow(q:vec3f, pull:f32) -> vec4f {
  let reach = max(0.0,q.x-q.z*(3.5+1.8*pull));
  let a = (0.15*exp(-reach*0.145)+0.13*exp(-abs(q.x)*0.68))*(1.0-smoothstep(23.0,32.0,q.x));
  return vec4f(0.01,0.02,0.04,1.0)*a;
}

// The two light lobes travel over the blended normal. A narrow dark
// shoulder separates the outer catchlight from the refracted inner arc.
fn lensFinish(raw:vec3f, p:vec2f, q:vec3f, ray:vec4f, body:vec4f, optics:vec4f, face:vec4f, pixel:f32) -> vec3f {
  let d = max(0.0,-q.x);
  let n = q.yz;
  let pull = body.w;
  let luma = vec3f(0.2126,0.7152,0.0722);
  let vivid = mix(vec3f(dot(raw,luma)),raw,optics.y);
  var color = saturate(mix(vivid,face.rgb,face.a*(1.0-0.64*ray.w)));
  let axis = normalize(vec2f(-0.54+0.36*pull,-0.84));
  let light = dot(n,axis);
  let key = pow(max(0.0,light),6.0);
  let fill = pow(max(0.0,-light),8.0);
  let rim = saturate(0.5+(max(0.76,pixel)-d)/pixel);
  let line = exp(-abs(d-1.32)*1.85);
  let arc = exp(-abs(d-2.85-pull*1.6)*1.30);
  let reflection = rim*(0.14+0.67*key+0.49*fill+0.40*ray.z);
  let caustic = arc*(0.19+0.29*pull)*(0.18+0.65*key+fill);
  let shine = saturate(reflection+caustic+ray.z*ray.w*(0.18+0.34*pull));
  color = color*(1.0-line*(0.18+0.14*optics.w));
  color = mix(color,vec3f(1.0),shine);

  // Protect the label band only where the actual filtered pixel needs it.
  // Dark ink uses a lower luma bound. White ink limits the RMS of RGB to
  // avoid a bright saturated channel disappearing into a white glyph.
  let band = smoothstep(4.0,12.0,d)*(1.0-smoothstep(0.44,0.84,abs(p.y)/max(body.y,0.1)));
  if (optics.w>0.5) {
    let y = dot(color,luma);
    color = mix(color,vec3f(1.0),band*saturate((0.515-y)/max(0.001,1.0-y)));
  } else {
    let rms = sqrt(dot(color*color,luma));
    color = color*(1.0-band*saturate(1.0-0.414/max(0.001,rms)));
  }
  return saturate(color);
}
