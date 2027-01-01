// Shared by Metal and WebGPU. Coordinates are points around the center.
// flow = shape (1 pill, 2 annulus, 3 bulb), width, amount, start in turns.
// body = half extent, unused corner, terminal pulse.
// Return distance to the glass, outward normal and normalized cross-section.
fn haloSurface(p:vec2f, body:vec4f, flow:vec4f) -> vec4f {
  let r = max(0.001,flow.y*0.5);
  if (flow.x<1.5) {
    let v = p-vec2f(clamp(p.x,r-body.x,body.x-r),0.0);
    let h = length(v);
    return vec4f(h-r,v/max(0.001,h),p.y/r);
  }
  let d = length(p);
  let n = p/max(d,0.001);
  if (flow.x>2.5) { return vec4f(d-body.x,n,d/max(0.001,body.x)); }
  let across = d-body.x+r;
  return vec4f(abs(across)-r,n*sign(across),across/r);
}

// Negative under liquid. A column narrows at its free end. When it
// reaches the seam the meniscus disappears and the glass seals.
fn haloLevel(p:vec2f, q:vec4f, body:vec4f, flow:vec4f, wave:f32) -> vec2f {
  if (flow.z<=0.0) { return vec2f(10000.0,0.0); }
  if (flow.z>=1.0) { return vec2f(-10000.0,1.0); }
  let bend = 1.0-sqrt(saturate(1.0-q.w*q.w));
  let r = flow.y*0.5;
  if (flow.x>2.5) {
    let u = p.x/max(body.x,0.001);
    let waveHeight = 0.017*sin(u*5.4+wave*2.0)+wave*(0.06*sin(u*3.6)+0.052*u);
    let drag = 0.063*pow(abs(u),6.0);
    let arc = (waveHeight-drag)*smoothstep(0.0,0.07,min(flow.z,1.0-flow.z));
    return vec2f(body.y*(1.0-2.0*flow.z+arc)-p.y,saturate(0.50-p.y*0.5/body.y+0.36));
  }
  if (flow.x<1.5) {
    let u = p.x+body.x;
    let head = u-2.0*body.x*(flow.w+flow.z);
    var tail = -10000.0;
    if (flow.w>0.0) { tail = 2.0*body.x*flow.w-u; }
    let arc = (bend-0.19)*r*(0.83+wave*0.22);
    return vec2f(max(tail,head)+arc,saturate(u/(2.0*body.x)));
  }
  let turn = fract(1.0+atan2(p.x,-p.y)/6.2831853-flow.w);
  let path = 6.2831853*(body.x-r);
  let edge = min(max(-turn,turn-flow.z),1.0-turn);
  let arc = (bend-0.19)*r*0.92*smoothstep(0.0,1.6*r,(1.0-flow.z)*path);
  return vec2f(edge*path+arc,min(1.0,turn/flow.z));
}

// Shift the sample along both the polished wall and the liquid interface.
fn haloBend(p:vec2f, q:vec4f, level:vec2f, body:vec4f, flow:vec4f, strength:f32) -> vec2f {
  let rim = saturate(1.0+q.x/max(0.2,min(13.0,flow.y*0.49)));
  var normal = vec2f(1.0,0.0);
  var zoom = vec2f(0.0);
  if (flow.x>2.5) {
    normal = vec2f(0.0,-1.0);
    zoom = p*(0.082+0.082*(1.0-smoothstep(-2.0,2.0,level.x)));
  } else if (flow.x>1.5) {
    normal = vec2f(-p.y,p.x)/max(0.1,length(p));
  }
  let wall = q.yz*min(12.0,flow.y*0.46)*rim*(0.38+1.18*rim);
  let cap = normal*min(4.0,flow.y*0.18)*exp(-abs(level.x)*0.38);
  return strength*(wall+cap+zoom);
}

// A light accent or bright horizon can pass beneath the white readout.
// Keep hue along the center of the bulb and release the limit at its rim.
fn haloReadout(rgb:vec3f, radius:f32) -> vec3f {
  let peak = max(0.45,max(rgb.x,max(rgb.y,rgb.z)));
  return rgb*mix(0.45/peak,1.0,smoothstep(0.50,0.91,radius));
}

// A transparent channel, a saturated translucent core and a thin specular
// crescent. The two opposing light sources stay fixed as the fill orbits.
// Output is premultiplied for the browser canvas.
fn haloShade(p:vec2f, q:vec4f, level:vec2f, raw:vec3f, body:vec4f, flow:vec4f, accent:vec3f, glow:f32, px:f32, solid:f32) -> vec4f {
  let a = saturate(0.5-q.x/px);
  let liquid = saturate(0.5-level.x/px);
  let key = saturate(0.50-dot(q.yz,vec2f(0.30,0.40)));
  let rim = saturate(0.5+(q.x+min(1.15,0.15*flow.y))/px);
  if (solid>0.5) {
    var base = mix(vec3f(0.19,0.22,0.28),accent,liquid);
    if (flow.x>2.5) { base = haloReadout(base,0.0); }
    let edge = saturate(0.5+(q.x+1.4)/px);
    return vec4f(mix(base,vec3f(0.93),edge)*a,a);
  }
  let u = saturate(abs(q.w));
  let light = pow(key,5.0)+0.79*pow(1.0-key,7.0);
  let depth = max(0.0,-q.x);
  let lip = exp(-abs(depth-min(2.25,flow.y*0.23))*1.35);
  let edge = exp(-abs(depth-min(3.6,flow.y*0.32))*1.10);
  let seam = exp(-abs(level.x)*1.20);
  let halo = exp(-abs(level.x)*0.24);
  let inner = 1.0-u*u;
  var clear = raw*(0.75+0.14*key)+vec3f(0.10,0.155,0.23)*(0.58+0.55*u);
  var beam = mix(accent*accent,accent,0.18+0.82*level.y);
  beam = beam*(0.71+0.26*inner+0.19*key)+vec3f(0.04,0.05,0.07)*inner;
  var color = mix(clear,mix(beam,raw,0.12+0.09*u),liquid);
  if (flow.x>2.5) {
    color = mix(raw*0.49+vec3f(0.04,0.075,0.12),beam*(0.48+0.28*u)+raw*0.21,liquid);
    let swell = exp(-abs(level.x+body.x*0.039)*0.54);
    color += accent*(0.16*swell+0.24*halo);
  }
  color = color*(1.0-0.33*lip);
  color += accent*(glow*(0.35*halo+0.18*inner*liquid)+0.17*body.w);
  let shine = rim*(0.28+0.80*light)+edge*light*0.63+seam*0.59+0.11*liquid*inner*key;
  color = mix(color,vec3f(0.97,0.995,1.0),saturate(shine));
  if (flow.x>2.5) {
    let crescent = exp(-abs(u-0.935)*45.0)*pow(key,14.0);
    color = haloReadout(saturate(color+vec3f(crescent*0.39)),u);
  }
  let glowA = glow*liquid*0.19*exp(-max(0.0,q.x)*0.33);
  let shadow = 0.32*exp(-max(0.0,q.x-2.3*q.z)*0.42);
  let falloff = (1.0-smoothstep(10.0,16.0,q.x))*(1.0-a);
  return vec4f(saturate(color)*a+accent*(glowA*falloff),a+(glowA+shadow)*falloff);
}
