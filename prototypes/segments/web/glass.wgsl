// Points throughout. The artwork is uploaded once, independently of the display scale.
struct Material {
  track: vec4f,    // width, height, radius, points per pixel
  lens: vec4f,     // centre and extent
  optics: vec4f,   // lens radius, lift, refraction and tint
  backdrop: vec4f, // origin and UV per point
  finish: vec4f,   // blur, dark, image grade, opaque
}
@group(0) @binding(0) var<uniform> u: Material;
@group(0) @binding(1) var paper: texture_2d<f32>;
@group(0) @binding(2) var linearSampler: sampler;

@vertex fn vertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
  let xy = array(vec2f(-1,-1),vec2f(3,-1),vec2f(-1,3));
  return vec4f(xy[i],0,1);
}

// Signed distance and the outward normal of a capsule or rounded rectangle.
fn surface(p:vec2f, extent:vec2f, radius:f32) -> vec3f {
  let q = abs(p) - extent * .5 + radius;
  let corner = max(q, vec2f(0));
  let d = length(corner);
  let side = select(vec2f(0,1),vec2f(1,0),q.x > q.y);
  let normal = select(side,corner / max(d,.0001),d > .0001) * sign(p);
  return vec3f(d + min(max(q.x,q.y),0.) - radius, normal);
}

fn grade(c:vec3f) -> vec3f {
  let y = dot(c,vec3f(.2126,.7152,.0722));
  if (u.finish.z > 1.5) { return saturate((vec3f(y)-.5)*1.13+.5); }
  if (u.finish.z > .5) { return saturate((mix(vec3f(y),c,1.86)-.5)*1.12+.5); }
  return c;
}

fn samplePrint(pt:vec2f, blur:f32) -> vec3f {
  let uv = u.backdrop.xy + pt*u.backdrop.zw;
  let pixels = blur * u.backdrop.z * f32(textureDimensions(paper).x);
  let lod = clamp(log2(max(1.,pixels * 1.05)),0.,f32(textureNumLevels(paper)-1u));
  let hop = u.backdrop.zw * blur * .8;
  var color = textureSampleLevel(paper,linearSampler,uv,lod).rgb * .36;
  for (var i=0; i<4; i++) {
    let offset = array(vec2f(.4,1.),vec2f(-1.,.4),vec2f(-.4,-1.),vec2f(1.,-.4));
    color += textureSampleLevel(paper,linearSampler,uv+offset[i]*hop,lod).rgb*.16;
  }
  return grade(color);
}

fn cover(d:f32) -> f32 { return saturate(.5-d / u.track.w); }

@fragment fn glass(@builtin(position) pixel:vec4f) -> @location(0) vec4f {
  let p = pixel.xy*u.track.w - 24.;
  let rail = surface(p-u.track.xy*.5,u.track.xy,u.track.z);
  let l = p-u.lens.xy;
  let lens = surface(l,u.lens.zw,u.optics.x);
  let a = cover(rail.x);
  let b = cover(lens.x);
  if (max(a,b) <= 0.) { discard; }
  let lift = u.optics.y;
  let tint = u.optics.w;
  let dark = u.finish.y;
  let white = vec3f(1.);
  let base = mix(vec3f(.99,.995,1.),vec3f(.065,.073,.09),dark);
  let wall = max(.55,u.track.w*.9);
  let edge = 1.-cover(rail.x+wall);
  let shaded = surface(l-vec2f(0.,1.8+lift*2.),u.lens.zw,u.optics.x).x;
  let shadow = exp(-max(shaded,0.)*.32) * (.19 + lift*.14);
  let railInk = mix(samplePrint(p,u.finish.x),base,mix(.29+.47*tint+.09*dark,1.,u.finish.w));
  var color = mix(railInk,white,edge*(.16-.14*rail.z))*(1.-shadow);
  if (b > 0.) {
    let depth = max(-lens.x,0.);
    let rim = 1.-smoothstep(0.,min(14.,u.lens.w*.34),depth);
    let n = lens.yz;
    // A weak magnifier in the centre, strong inward bending through the rolled edge.
    let bend = (n*rim*(10.+lift*5.)+l*(.08+.09*lift))*u.optics.z;
    let glassRGB = samplePrint(p-bend, max(.4,u.finish.x*.24));
    let face = mix(white,vec3f(.21,.23,.26),dark);
    let milk = mix(.45+tint*.42-lift*.14,1.,u.finish.w);
    let spec = pow(abs(dot(n,normalize(vec2f(.55,.84)))),3.);
    let glint = (1.-cover(lens.x+wall))*(.16+.48*spec);
    let fill = mix(glassRGB,face,milk);
    let faceColor = mix(fill,white,glint*(1.-u.finish.w));
    color = mix(color,faceColor,b/max(.001,a+b-a*b));
  }
  let alpha = a+b-a*b;
  let noise = (fract(52.9829189*fract(dot(pixel.xy,vec2f(0.06711056,0.00583715))))-0.5)/255.0;
  return vec4f(saturate(color+noise*(1.0-u.finish.w))*alpha,alpha);
}
