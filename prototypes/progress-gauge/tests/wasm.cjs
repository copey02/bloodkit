// Use the same import-free Wasm bytes, state handles and adapter as the offline page.
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const read=file=>readFileSync(resolve(__dirname,file));
const bin=read("../../../build/progress-gauge/halo.wasm");
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bin)),[]);
const create=Function(read("../web/bridge.js")+";return haloEngine")()(bin);
const desktop={width:880,height:634};
const frame=(app,ms=16,reduced=true)=>app.frame(ms,reduced).frame;
const first=app=>frame(app).targets[0];
const near=(a,b,epsilon=.0001)=>assert(Math.abs(a-b)<epsilon,a+" != "+b);
const overlap=(a,b)=>a.x+a.w>b.x+.001&&b.x+b.w>a.x+.001&&a.y+a.h>b.y+.001&&b.y+b.h>a.y+.001;

assert.throws(()=>create({label:""}));
assert.throws(()=>create({label:"Invalid",kind:"activity",bands:[]}));
assert.throws(()=>create({label:"Invalid",state:"unknown"}));
const single=create({label:"Transfer",kind:"ring",value:.1});
const other=create({label:"Connection",kind:"spinner"});
single.view(desktop);other.view(desktop);
single.set(.75);
let f=frame(single,16,false);
assert(f.moving&&f.lenses[0].amount>.1&&f.lenses[0].amount<.75);
assert.equal(f.message,"Transfer, 75%");
assert.equal(frame(single,16,false).message,"");
assert.equal(first(single).number,.75);
assert(first(other).busy);
assert.deepEqual(frame(other,30),frame(other,700));
assert.notEqual(frame(other,15,false).lenses[0].start,frame(other,90,false).lenses[0].start);
assert.throws(()=>single.set(.1,"bad"));
assert.throws(()=>single.set(NaN));
assert.throws(()=>single.view({width:0,height:110}));
assert.throws(()=>single.send("down","",Infinity));
assert.throws(()=>single.update({label:"A",kind:"missing"}));
assert.equal(first(single).number,.75);
const name="空中 · "+"Ångström ".repeat(2200);
single.update({kind:"gauge",label:name,value:.25});
assert.equal(first(single).label,name);
near(frame(single).lenses[0].amount,.298014,.0002);
single.configure({width:999,response:-5,accent:0x126AEF});
const styled=single.frame();
assert(styled.literal.includes("width: 36.000")&&styled.literal.includes("response: 0.000"));
assert.equal(styled.frame.lenses[0].color,0x126AEF);
assert.equal(other.frame().finish.style.width,18);
single.close();single.close();
assert.throws(()=>single.frame());assert.throws(()=>single.view(desktop));
assert(first(other).busy);
other.close();

const group=create({label:"Rings",kind:"activity",bands:[{label:"A",value:.2},{label:"B",value:.8,color:0}]});
group.view(desktop);
assert.equal(first(group).value,"50%, A 20%, B 80%");
assert.equal(frame(group).lenses[1].color,0);
assert.throws(()=>group.set(.5));
assert.throws(()=>group.update({label:"Invalid",kind:"activity",bands:Array(5).fill({label:"A",value:.5})}));
assert.equal(first(group).number,.5);
group.close();

const kit=create();
kit.view(desktop);
assert.throws(()=>kit.update({label:"File"}));
assert.throws(()=>kit.set(.1));
assert.equal(first(kit).value,"Paused, 68%");
assert.equal(kit.send("press","total").action,"");
assert.equal(kit.send("press","main").revision,1);
assert.equal(frame(kit,1200).targets[0].busy,true);
assert.equal(frame(kit,920).targets[0].value,"Receiving, 70%");
assert.equal(kit.send("press","loss").action,"loss");
assert.equal(first(kit).value,"Signal lost, 70%");
assert.equal(kit.send("press","loss").revision,2);
kit.send("press","main");
assert.equal(frame(kit,20000).message,"Downlink, Complete, 100%");
assert.equal(first(kit).number,1);
kit.send("press","reset");
const center=t=>[t.box.x+t.box.w*.5,t.box.y+t.box.h*.5];
const button=frame(kit).targets.find(t=>t.id==="main");
kit.send("down","",...center(button));kit.send("cancel");
assert.equal(kit.send("up","",...center(button)).action,"");
kit.send("focus","view:0");
assert.equal(kit.send("key","left").action,"view:2");
assert.equal(kit.send("key","home").action,"view:0");

let layouts=0,targets=0;
function verify(view,f,standalone=false){
  layouts++;
  const bounds=b=>{
    const ok=b.w>0&&b.h>0&&b.x>=-.002&&b.y>=-.002&&b.x+b.w<=view.width+.002&&b.y+b.h<=view.height+.002;
    if(!ok||view.hinge&&overlap(b,view.hinge))assert.fail(JSON.stringify({view,b}));
  };
  assert(f.lenses.length&&f.targets.length);
  assert.equal(new Set(f.lenses.map(l=>l.id)).size,f.lenses.length);
  for(const lens of f.lenses){
    bounds(lens.box);assert(lens.amount>=0&&lens.amount<=1&&Number.isFinite(lens.wave));
    if(lens.kind==="bar")assert(lens.start+lens.amount<=1.00001);
    if(lens.kind==="ring")assert(lens.width>0&&lens.width<lens.box.w/2);
  }
  for(const mark of f.ink)bounds(mark.box);
  const ids=new Set();
  for(const t of f.targets){
    targets++;bounds(t.box);
    assert(t.id&&t.label&&!ids.has(t.id));ids.add(t.id);
    if(!standalone)assert(t.box.w>=43.999&&t.box.h>=43.999,JSON.stringify({view,t}));
    if(t.role==="progress")assert(t.value&&t.number>=0&&t.number<=1);
    for(const other of f.targets)if(t!==other&&overlap(t.box,other.box))assert.fail(JSON.stringify({view,t,other}));
  }
  if(!standalone)assert(ids.has("total")&&(!f.focus||ids.has(f.focus)));
}
const variants=[{}, {width:36,track:32,gap:14,period:.5,accent:0},{width:3,track:3,gap:1,accent:0xFFFFFF}];
const sizes=[
  {width:820,height:525,hinge:{x:56,y:0,w:12,h:525}},
  {width:820,height:525,hinge:{x:770,y:0,w:12,h:525}},
  {width:402,height:874,hinge:{x:0,y:44,w:402,h:12}},
  {width:402,height:874,hinge:{x:0,y:820,w:402,h:12}}
];
for(const width of [240,275,320,346,375,390,402,442,466,509,510,551,678,720,852,956,1440])
  for(const height of [238,260,308,332,375,465,466,512,556,645,758,844,1100])sizes.push({width,height});
for(const side of [240,286,338,393,442,466,560,621])for(const span of [288,414,586,756]){
  sizes.push({width:2*side+12,height:span,hinge:{x:side,y:0,w:12,h:span}});
  sizes.push({width:span,height:2*side+12,hinge:{x:0,y:side,w:span,h:12}});
}
for(const style of variants){
  kit.configure(style);
  for(const size of sizes)for(const scale of [1,1.25,1.6,3]){
    const view={...size,scale,touch:true,opaque:scale>1.5};
    kit.view(view);
    const compact=frame(kit).targets.some(t=>t.id==="details");
    if(compact&&frame(kit).targets.some(t=>t.id==="view:0"))kit.send("press","details");
    for(const value of [0,.68,1]){
      kit.send("set","progress",value);
      if(compact){
        verify(view,frame(kit));
        assert.equal(kit.send("press","details").action,"details");
      }
      for(const id of ["view:0","view:1","view:2"]){
        kit.send("press",id);
        const f=frame(kit);
        assert(f.targets.find(t=>t.id===id)?.selected);
        verify(view,f);
      }
      if(compact)kit.send("press","details");
    }
  }
}
kit.close();
for(const kind of ["ring","spinner","bar","gauge","activity"]){
  const bands=kind==="activity"?[0,.4,.7,1].map((value,i)=>({label:String(i),value})):undefined;
  const app=create({kind,label:"Progress",bands});
  for(const style of variants)for(const height of [1,13,42,55,260])for(const width of [1,14,42,87,514]){
    const view={width,height};
    app.configure(style);app.view(view);
    for(const state of ["active","busy","error","paused","complete"]){
      app.update({kind,label:"Progress",bands,value:.52,state});
      verify(view,frame(app,43,false),true);
    }
  }
  app.close();
}
console.log("Halo Wasm:",layouts,"layouts and",targets,"semantic targets passed");
