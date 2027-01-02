// All coordinates except the texture crop are points measured from the rail.
struct Material {
  rail: vec4f,       // start, end, thickness, points per physical pixel
  a: vec4f,          // centre x, width, height, lift
  b: vec4f,
  optics: vec4f,     // refraction, tint, blur, dark
  crop: vec4f,       // texture origin + UV per point
  accent: vec4f,     // fill RGB, opaque mode
  marks: vec4f,      // ruler count, range, centre y, inset
  red: vec4f, green: vec4f, blue: vec4f,
}
@group(0) @binding(0) var<uniform> u: Material;
@group(0) @binding(1) var photo: texture_2d<f32>;
@group(0) @binding(2) var linearSampler: sampler;

@vertex fn vertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
  return vec4f(array(vec2f(-1,-1),vec2f(3,-1),vec2f(-1,3))[i],0,1);
}

fn grade(c:vec3f) -> vec3f {
  let p=vec4f(c,1);
  return saturate(vec3f(dot(p,u.red),dot(p,u.green),dot(p,u.blue)));
}

fn samplePhoto(p:vec2f,blur:f32) -> vec3f {
  let uv=u.crop.xy+p*u.crop.zw;
  let pixels=blur*u.crop.z*f32(textureDimensions(photo).x);
  let lod=clamp(log2(max(1.,pixels)),0.,f32(textureNumLevels(photo)-1u));
  let hop=u.crop.zw*blur*.75;
  var rgb=textureSampleLevel(photo,linearSampler,uv,lod).rgb*.4;
  for(var i=0;i<4;i++){
    let dir=array(vec2f(.4,1),vec2f(-1,.4),vec2f(-.4,-1),vec2f(1,-.4))[i];
    rgb+=textureSampleLevel(photo,linearSampler,uv+hop*dir,lod).rgb*.15;
  }
  return grade(rgb);
}

fn cover(d:f32) -> f32 { return saturate(.5-d/u.rail.w); }
fn stripe(x:f32,y:f32,start:f32,end:f32,r:f32) -> f32 {
  return cover(length(vec2f(x-clamp(x,min(start,end),max(start,end)),y))-r);
}

// The same track function evaluated at the refracted point magnifies the
// fill boundary or ruled ticks. The thumb is a lens over the actual control.
fn track(p:vec2f) -> vec4f {
  let dark=u.optics.w;
  let ink=mix(vec3f(.07,.12,.19),vec3f(.97,.99,1),dark);
  let x=p.x;
  let y=p.y-u.marks.z;
  let left=u.rail.x;
  let right=u.rail.y;
  let t=(x-left)/(right-left);
  let radius=u.rail.z*.5;
  if(u.marks.x>0.){
    let k=clamp(round(t*u.marks.x),0.,u.marks.x);
    let tick=mix(left,right,k/u.marks.x);
    let major=i32(k)%5==0;
    let tickD=max(abs(x-tick)-select(.68,1.05,major),abs(y+2.)-select(6.,10.,major));
    let a=cover(tickD)*select(.64,.88,major);
    let b=stripe(x,y-13.,left,right,max(1.,radius*.5));
    let hue=mix(vec3f(.06,.47,1.),vec3f(1.,.59,.08),saturate(t));
    return vec4f(ink*a+hue*b,a+b);
  }
  if(u.marks.x<0. && abs(x-(left+right)*.5)<.9 && abs(y)<9.){return vec4f(ink,1.);}
  let total=stripe(x,y,left,right,radius);
  let start=select(left,u.a.x,u.marks.y>0.);
  let end=select(u.a.x,u.b.x,u.marks.y>0.);
  let filled=stripe(x,y,start,end,radius);
  let alpha=mix(.55-.05*dark,1.,u.accent.w);
  // The fill keeps 3:1 against light and dark glass.
  let mark=mix(u.accent.rgb*.78,mix(u.accent.rgb,vec3f(1),.1),dark);
  let opacity=max(0.,total-filled)*alpha;
  return vec4f(ink*opacity+mark*filled,opacity+filled);
}

// Capsule distance with a continuous normal, including very narrow range handles.
fn surface(p:vec2f,extent:vec2f) -> vec3f {
  let r=min(extent.x,extent.y)*.5;
  let core=extent*.5-r;
  let local=p-clamp(p,-core,core);
  let l=length(local);
  return vec3f(l-r,local/max(.0001,l));
}

fn paintLens(p:vec2f,lens:vec4f,below:vec4f) -> vec4f {
  let lift=lens.w;
  let xy=p-vec2f(lens.x,u.marks.z);
  let q=surface(xy,lens.yz);
  let shadowDist=surface(xy-vec2f(0,1.5+lift*1.9),lens.yz).x;
  let noise=(fract(52.9829189*fract(dot(xy/u.rail.w,vec2f(.06711056,.00583715))))-.5)/255.;
  let shade=exp(-max(0.,shadowDist)*.36)*(.25+.11*lift);
  let shadow=shade+noise*saturate(shade*255.);
  let base=below*(1.-shadow)+vec4f(.02,.05,.12,1.)*shadow;
  let a=cover(q.x);
  if(a<=0.){return base;}
  let depth=max(0.,-q.x);
  let body=vec4f(lens.yz*.5,min(lens.y,lens.z)*.5,lift);
  let ray=lensRay(depth,body,u.optics.x);
  let src=p-q.yz*ray.x-xy*.22*u.optics.x;
  let dark=u.optics.w;
  let detail=track(src);
  let photo=samplePhoto(src,max(.45,u.optics.z*.37));
  let raw=mix(photo,photo*(1.-detail.a)+detail.rgb,select(1.,.64,u.rail.z>20.));
  let face=vec4f(u.accent.rgb,u.optics.y*u.optics.y*.72);
  let finish=lensFinish(raw,xy,q,ray,body,vec4f(0.,1.12,u.optics.z*.32,1.-dark),face,u.rail.w);
  let white=vec3f(1.);
  var color=mix(white,finish,lift);
  if(u.accent.w>.5){color=mix(white,vec3f(.12),dark);color=mix(color,1.-color,1.-cover(q.x+1.5));}
  if(u.marks.x>0.){
    let needle=cover(max(abs(xy.x)-1.,abs(xy.y)-lens.z*.27));
    color=mix(color,mix(vec3f(.09,.12,.16),white,dark*lift),needle);
  }
  return base*(1.-a)+vec4f(saturate(color)*a,a);
}

@fragment fn glass(@builtin(position) px:vec4f) -> @location(0) vec4f {
  let p=px.xy*u.rail.w-u.marks.w;
  var col=paintLens(p,u.a,track(p));
  if(u.marks.y>0.){col=paintLens(p,u.b,col);}
  return col;
}
