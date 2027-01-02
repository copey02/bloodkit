const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {runInThisContext}=require("node:vm");

const read=file=>readFileSync(resolve(__dirname,file));
const wasm=read("../../../build/glass-slider/slider.wasm");
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)),[]);
const create=runInThisContext(read("../web/bridge.js")+"\nsliderEngine")(wasm);
const range=create({max:255,low:51,high:204,range:true,gap:48,steps:255});
const single=create({min:-2,max:2,low:0});
range.layout(344);single.layout(344);
let a=range.draw();
assert.deepEqual(a.bounds,[[0,156],[99,255]]);
assert.equal(a.a.x,82);
assert.equal(a.b.x,262);
assert.equal(range.input("down",{x:172}),false);
assert.equal(range.input("move",{x:192}),false);
a=range.draw(80);
assert(a.moving&&a.held&&a.dragging&&a.active==="band"&&a.low===68&&a.high===221);
assert(a.a.lift===a.b.lift&&a.a.lift>0);
assert.equal(a.savedLow,51);
assert.equal(single.draw().low,0);
assert.equal(range.input("up",{x:192}),true);
assert.equal(range.input("up",{x:42}),false);
assert.equal(range.draw().savedHigh,221);
assert.equal(range.input("nudge",{upper:true,x:10}),true);
assert.equal(range.draw().high,231);
range.input("down",{x:102,touch:true});
range.input("move",{x:344});
assert.equal(range.draw().low,183);
range.layout(260);
assert.equal(range.draw().low,68);
assert.equal(range.draw().held,false);
assert.equal(range.input("reset",{x:0,y:255}),true);
assert.equal(range.draw().high,255);

const style={...single.draw().style,thumb:32,accent:0x23f082,elasticity:.33,response:0};
single.layout(344,style);
assert.match(single.literal(),/thumb: 32\.0,/);
assert.match(single.literal(),/elasticity: 0\.33,/);
assert.match(single.literal(),new RegExp("accent: "+style.accent+"u32,"));
single.input("down",{x:172});
single.input("move",{x:222,fine:true});
const b=single.draw(22);
assert(b.fine&&!b.moving&&b.a.x===182);
single.input("move",{x:358});
assert(single.draw(22,true).a.lift===0);
single.input("cancel");
assert.equal(single.draw().low,0);
assert.throws(()=>single.layout(344,{...style,refraction:"blue"}),/Invalid slider style/);
assert.equal(single.draw().style.accent,0x23f082);
assert.throws(()=>single.input("oops"),/Invalid slider event/);
single.close();single.close();
assert.throws(()=>single.draw(),/closed/);
range.close();
for(let i=0;i<150;i++){
  const s=create({low:.5,disabled:i%2===0});
  s.layout(155);
  assert.equal(s.input("set",{x:1}),i%2!==0);
  s.close();
}
// Every whole-tick gap, including values whose float representations sum
// to slightly more than max. Neither accessibility bound can leave the domain.
let checks=0;
for(const [min,max] of [[-2,2],[0,255],[1000,8000],[-2.6,13.4],[0,1],[0,100]]){
  const span=max-min,epsilon=1e-5*span;
  for(const steps of [3,7,10,12,20,80,100,255]){
    for(let tick=1;tick<=steps;tick++){
      const gap=tick*span/steps;
      const state=create({min,max,low:min,high:max,range:true,steps,gap});
      state.layout(329);
      const bounds=state.draw().bounds;
      assert(Math.abs(bounds[1][0]-min-gap)<epsilon);
      assert(Math.abs(bounds[0][1]-max+gap)<epsilon);
      for(const [upper,t] of [[false,.5],[true,.5],[false,0],[true,0],[false,1]]){
        state.input("set",{x:min+t*span,upper});
        const f=state.draw();
        assert(f.high-f.low+epsilon>=gap);
        assert(f.low>=f.bounds[0][0] && f.low<=f.bounds[0][1]);
        assert(f.high>=f.bounds[1][0] && f.high<=f.bounds[1][1]);
        checks++;
      }
      state.close();
    }
  }
}
console.log("Wasm passed · independent handles, no imports, range and fine drag, layout, style, teardown and "+checks+" bound checks");

for(const width of [54,64]){
  const sw=create({toggle:true,low:0});
  sw.layout(width);
  const f=sw.draw();
  assert.equal(f.thickness,width===54?24:28);
  assert(f.height>=44);
  sw.input("down",{x:f.a.x});
  const held=sw.draw(300);
  assert(held.a.w>f.a.w&&held.a.h>f.a.h);
  sw.input("up",{x:f.a.x});
  assert.equal(sw.draw(600).low,1);
  sw.close();
}
for(const width of [180,224,280,320,375,430,728,1024]){
  const s=create({min:-1,max:1,center:true,low:-1});
  s.layout(width);
  const {height,travel,inset}=s.draw();
  assert(height>=44&&inset>=22);
  for(const y of [-1,0,24,48,49]){
    s.input("down",{x:width/2+4,y});
    assert.equal(s.draw().held,y>=0&&y<=48);
    s.input("cancel");
  }
  s.input("down",{x:inset});
  s.input("move",{x:width/2+4});
  assert.equal(s.draw().low,0);
  s.input("cancel");
  for(const [y,gain] of [[24,1],[-60,.2],[-130,.05],[200,.05]]){
    s.input("down",{x:inset});
    s.input("move",{x:inset+travel*.25,y});
    assert(Math.abs(s.draw().low-(-1+.5*gain))<.0001);
    s.input("cancel");
  }
  s.close();
}
console.log("Switch geometry, detents, hit boundaries and precision levels passed");
