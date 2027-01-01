// Exercise the public bridge on a real, import-free Blood Wasm build.
const assert=require("node:assert/strict");
const {readFileSync,writeFileSync}=require("node:fs");
const {resolve}=require("node:path");
const vm=require("node:vm");
const out=resolve(__dirname,"../../../build/color-picker");
const code=readFileSync(resolve(__dirname,"../web/bridge.js"),"utf8");
const engine=vm.runInThisContext(code+"\nirisEngine");
const bytes=readFileSync(resolve(out,"iris.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=engine(bytes),p=create(),other=create(0xff00ffff);
const view={width:680,height:645};
const act=value=>p.send("activate",{value});
const almost=(a,b,e=.001)=>assert(Math.abs(a-b)<e,a+" differs from "+b);
p.view(view);other.view(view);
const l=p.frame().layout;
const point=(kind,x,y)=>p.send(kind,{x:l.body.x+l.field.x+l.field.w*x,y:l.body.y+l.field.y+l.field.h*y});
point("down",.01,.1);
assert(p.frame(31).moving);
point("move",.83,.99);
let f=p.frame(1);
almost(f.center.x,l.field.x+l.field.w*.83);
almost(f.center.y,l.field.y+l.field.h*.99);
assert.equal(f.revision,0);
p.view({...view,width:512});
point("up",.4,.4);
assert.equal(p.frame().rgba,0x7752e8ff);
assert.equal(other.frame().rgba,0xff00ffff);
p.view(view);
point("down",.3,.4);point("move",1.2,-.2);point("up",1.2,-.2);
f=p.frame(0,true);
assert.equal(f.sample.value,1);assert.equal(f.sample.saturation,1);
assert.equal(f.revision,1);assert(!f.moving);
act("undo");assert.equal(act("copy"),"#7752E8");
assert.equal(p.send("paste",{value:"#1x"}),null);
assert.equal(p.send("paste",{value:"#F008"}),"");
assert.equal(act("copy"),"#FF000088");
act("format");assert.equal(act("copy"),"rgb(255 0 0 / 0.533)");
act("format");assert.equal(act("copy"),"oklch(62.8% 0.2577 29.23 / 0.533)");
act("format");
assert.throws(()=>p.swatches([0,-1]),RangeError);
p.swatches(Array.from({length:2000},(_,i)=>0x000000ff+i*256));
for (let i=0;i<257;i++) act("tray");
act("swatch-5");
assert.equal(p.frame().rgba,(257*6+5)*256+255);
assert.equal(other.frame().readout.css,"#FF00FF");

function reference(rgba,black) {
  const a=(rgba&255)/255;
  const light=[24,16,8].reduce((sum,shift,i)=>{
    const value=(rgba>>>shift)&255;
    const encoded=Math.round(value*a+(black?0:255*(1-a)))/255;
    const lin=encoded<=.04045?encoded/12.92:((encoded+.055)/1.055)**2.4;
    return sum+lin*[.2126,.7152,.0722][i];
  },0);
  return black?(light+.05)/.05:1.05/(light+.05);
}
const colors=4096;
let seed=103;
for (let i=0;i<colors;i++) {
  seed=(Math.imul(seed,1664525)+1013904223)>>>0;
  p.send("choose",{color:seed});
  const f=p.frame(),hex=seed.toString(16).toUpperCase().padStart(8,"0");
  assert.equal(f.rgba,seed);
  assert.equal(f.readout.css,"#"+((seed&255)===255?hex.slice(0,6):hex));
  for (const side of ["black","white"]) {
    const ratio=reference(seed,side==="black");
    almost(f[side].ratio,ratio,1e-8);
    assert.equal(f[side].grade,ratio>=7?"AAA":ratio>=4.5?"AA":ratio>=3?"Large":"Low");
  }
  if (i%8===0) {
    const side=i%16?"black":"white";
    act(side);
    const before=f[side].ratio;
    if (before<7) {
      act("fit");
      assert(p.frame()[side].ratio>=(before<4.5?4.5:7));
    }
    act("spectrum");
  }
}
console.log(colors,"sRGB round trips and",2*colors,"independent contrast ratios");

const right=b=>b.x+b.w,bottom=b=>b.y+b.h;
const eps=.002;
const overlap=(a,b)=>a.x+eps<right(b)&&b.x+eps<right(a)&&a.y+eps<bottom(b)&&b.y+eps<bottom(a);
let layouts=0,hits=0;
const widths=[218,270,318,328,350,375,390,400,476,498,568,700,855,920,1024,1380];
const heights=[161,198,222,240,265,282,306,335,369,412,430,445,463,500,638,720,890,1050];
const hinges=(width,height)=>[{}, {x:width*.47,y:0,w:12,h:height}, {x:0,y:height*.53,w:width,h:14}];
for (const width of widths) for (const height of heights) for (const hinge of hinges(width,height)) {
  for (const scale of [1,1.5]) for (const touch of [false,true]) for (const mode of [0,1]) {
    p.view({width,height,hinge,scale,touch});
    for (const style of [{},{track:8,width:300,radius:12,loupe:36},{width:500,radius:44,track:24,loupe:68}]) {
      p.configure(style);act(mode?"contrast":"spectrum");
      const f=p.frame(),l=f.layout,b=l.body;
      layouts++;
      if (!b.w) { assert.equal(f.targets.length,0);continue }
      assert(b.x>=0 && b.y>=0 && right(b)<=width && bottom(b)<=height && !overlap(b,hinge));
      assert(l.field.h>=44 && l.field.w>=44);
      assert(f.center.x>=l.field.x-eps && f.center.y>=l.field.y-eps);
      assert(f.center.x<=right(l.field)+eps && f.center.y<=bottom(l.field)+eps);
      const bound={x:b.x+l.field.x-l.lens_limit,y:b.y+l.field.y-l.lens_limit,
        w:l.field.w+2*l.lens_limit,h:l.field.h+2*l.lens_limit};
      assert(bound.x>=-eps && bound.y>=-eps && right(bound)<=width+eps && bottom(bound)<=height+eps);
      assert(!overlap(bound,hinge));
      f.targets.forEach(({box:r,id,label},i)=>{
        hits++;
        assert(label && r.w>=44-eps && r.h>=44-eps && r.x>=-eps && r.y>=-eps);
        assert(right(r)<=b.w+eps && bottom(r)<=b.h+eps);
        for (const prev of f.targets.slice(0,i)) assert(!overlap(r,prev.box),id+" overlaps "+prev.id);
      });
    }
  }
}
console.log(layouts,"layouts,",hits,"hit targets including vertical and horizontal hinges");
p.configure({material:1,blur:7.5,tint:.2,width:427,radius:21,loupe:58,magnification:2.55,track:18});
writeFileSync(resolve(out,"copied-style.txt"),p.literal());
const solid=p.glass(.35,true,true);
assert.deepEqual(solid.uniforms.slice(2,4),[0,0]);
assert.equal(solid.uniforms[0],0);assert.equal(solid.uniforms[7],1);
p.close();p.close();
assert.throws(()=>p.frame(),/unmounted/);
assert.equal(other.frame().rgba,0xff00ffff);other.close();
console.log("isolated instances, CSS, pointer capture, reduced motion, style and cleanup passed");
