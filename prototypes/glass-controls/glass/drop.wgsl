// This file compiles for both WebGPU and Metal. Distances are in points.
// grade = saturation, exposure gain, black level and red/blue balance.
fn glintGrade(raw:vec3f, grade:vec4f) -> vec3f {
  let gray = dot(raw,vec3f(0.2126,0.7152,0.0722));
  let rgb = mix(vec3f(gray),raw,grade.x);
  return saturate(rgb*grade.y*vec3f(1.0+grade.w,1.0,1.0-grade.w)+grade.z);
}

// rail = half the travel, thickness, thumb center, interval count.
// drop = thumb half size, switch fill, switch flag. The track is evaluated
// at the refracted point too, so the real ticks grow and bow under the lens.
fn glintTrack(p:vec2f, rail:vec4f, drop:vec4f, accent:vec3f, px:f32, solid:f32) -> vec4f {
  let radius = rail.y*0.5;
  let d = radius-length(vec2f(max(0.0,abs(p.x)-rail.x),p.y));
  let cover = saturate(0.5+d/px);
  var amount = saturate(0.5+(rail.z-p.x)/px);
  if (drop.w>0.5) { amount = drop.z; }
  var color = mix(vec3f(0.79,0.86,0.93),accent,amount);
  var alpha = mix(0.36,1.0,amount);
  if (solid>0.5) {
    color = mix(vec3f(0.39,0.42,0.47),accent,amount);
    alpha = 1.0;
  }
  if (rail.w>0.5) {
    let stepSize = 2.0*rail.x/rail.w;
    let stop = min(rail.x,round(abs(p.x+rail.x)/stepSize)*stepSize-rail.x);
    let tick = saturate(0.5+(min(1.3,radius*0.58)-length(p-vec2f(stop,0.0)))/px);
    color = mix(color,vec3f(0.03,0.08,0.13),0.76*tick);
    alpha = mix(alpha,1.0,tick);
  }
  let edge = saturate(0.5+(0.85-d)/px);
  let upper = saturate(0.5-0.5*p.y/radius);
  color = mix(color,vec3f(1.0),edge*(0.06+0.22*upper)+drop.w*0.12*upper*upper);
  color = color*(1.0-drop.w*0.10*(1.0-upper));
  return vec4f(color,cover*alpha);
}

// The curved center magnifies the track. A steeper normal at the edge
// compresses the backdrop into the tight crescent below the rim.
fn glintOffset(p:vec2f, q:vec3f, body:vec4f, strength:f32) -> vec2f {
  let ray = lensRay(max(0.0,-q.x),body,strength);
  return p*((0.32+0.13*body.w)*strength)+q.yz*ray.x*0.74;
}

fn glintDrop(p:vec2f, q:vec3f, shift:vec2f, backdrop:vec3f, rail:vec4f, drop:vec4f, accent:vec3f, lift:f32, px:f32, solid:f32) -> vec4f {
  let under = glintTrack(p,rail,drop,accent,px,solid);
  let shadow = 0.36*exp(-max(0.0,q.x-q.z*(2.5+lift))*0.39)*(1.0-smoothstep(10.0,17.0,q.x));
  let dim = vec4f(under.rgb*under.a*(1.0-shadow),under.a+shadow*(1.0-under.a));
  let coverage = saturate(0.5-q.x/px);
  if (coverage<=0.0) { return dim; }
  let d = max(0.0,-q.x);
  let sampleRail = glintTrack(p-shift,rail,drop,accent,px*0.68,solid);
  let through = mix(0.91,0.12+0.62*exp(-d*0.42),drop.w);
  var base = mix(backdrop,sampleRail.rgb,through*sampleRail.a);
  let n = q.yz;
  let light = dot(n,normalize(vec2f(-0.56+lift*0.30,-0.87)));
  let key = pow(max(0.0,light),4.0);
  let bounce = pow(max(0.0,-light),6.0);
  let edge = saturate(0.5+(max(0.88,px)-d)/px);
  let lip = exp(-abs(d-1.9)*1.72);
  let arc = exp(-abs(d-3.4-lift)*1.03);
  let glow = 0.072+0.08*drop.w+0.045*lift+0.11*max(0.0,-n.y)*exp(-d*0.25);
  base = mix(base,vec3f(0.92,0.98,1.0),glow);
  base = base*(1.0-lip*0.29);
  let shine = edge*(0.45+0.63*key+0.47*bounce)+arc*(0.07+0.51*key+0.52*bounce);
  base = mix(base,vec3f(1.0),saturate(shine));
  if (solid>0.5) { base = mix(vec3f(0.04),vec3f(1.0),saturate(0.5+(d-1.6)/px)); }
  return mix(dim,vec4f(base,1.0),coverage);
}
