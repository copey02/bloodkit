// Exercise the actual offline Wasm module with no renderer or browser.
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const read=file=>readFileSync(resolve(__dirname,file));
const bin=read("../../../build/glass-controls/glint.wasm");
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bin)),[]);
const make=Function(read("../web/bridge.js")+"\nreturn glintEngine;")()(bin);
const desktop={width:952,height:665};
const field={kind:"slider",id:"brightness",label:"Brightness",min:-1,max:1,digits:2,value:0};
const a=make({fields:[field]}),b=make({fields:[field]});
a.view(desktop);b.view(desktop);
assert.equal(a.send("set","brightness",.32).action,"brightness");
assert.equal(a.frame().frame.targets[0].value,"+0.32");
assert.equal(b.frame().frame.targets[0].number,0);
assert.throws(()=>make({fields:[field,field]}));
assert.throws(()=>a.replace({fields:[{...field,id:"bad:id"}]}));
assert.throws(()=>b.view({width:0,height:12}));
assert.throws(()=>a.send("set","brightness",NaN));
assert.equal(a.send("press","missing").revision,1);
a.enable("brightness",false);a.set("brightness",-.4);
assert.equal(a.frame().frame.targets[0].value,"−0.40");
assert.equal(a.send("set","brightness",.55).action,"");
a.enable("brightness",true);
assert.equal(a.frame().frame.revision,1);
assert.throws(()=>a.set("brightness",Infinity));
a.replace({fields:[{kind:"checkbox",label:"安静 "+ "🌊".repeat(5000),id:"mute"}]});
assert(a.frame().frame.targets[0].label.endsWith("🌊".repeat(5000)));
assert.equal(a.send("press","mute").revision,2);
a.close();a.close();assert.throws(()=>a.frame());b.close();

const kit=make();
kit.view(desktop);
assert.throws(()=>kit.replace({fields:[field]}));
assert.throws(()=>kit.set("mono",1));
const frame=()=>kit.frame(0,true).frame;
const lens=id=>frame().lenses.find(l=>l.id===id);
const point=l=>[l.box.x+l.box.w/2+l.center,l.box.y+l.box.h/2];
const [x,y]=point(lens("color"));
kit.send("down","",x,y,0);
const held=kit.frame(500).frame.lenses.find(l=>l.id==="color");
kit.send("move","",x-35,y,.016);
const pull=kit.frame(16).frame.lenses.find(l=>l.id==="color");
assert(pull.thumb_w>held.thumb_w&&pull.thumb_h<held.thumb_h);
kit.send("cancel");assert.equal(frame().targets.find(t=>t.id==="color").value,"62%");
const [sx,sy]=point(lens("enhance"));
kit.send("down","",sx,sy,0);kit.send("move","",sx-12,sy,.016);
const movingSwitch=frame();
assert(!movingSwitch.moving,"reduced motion must finish even during a fast drag");
assert(lens("enhance").level>0&&lens("enhance").level<1);
kit.send("cancel");assert.equal(lens("enhance").level,1);
assert.equal(kit.send("press","mono").number,1);
assert(frame().targets.filter(t=>t.disabled).length===4);
kit.send("press","mono");
const overlaps=(a,b)=>Math.min(a.x+a.w,b.x+b.w)-Math.max(a.x,b.x)>.03&&
  Math.min(a.y+a.h,b.y+b.h)-Math.max(a.y,b.y)>.03;
const contains=(a,b)=>a.x<=b.x+.03&&a.y<=b.y+.03&&a.x+a.w+.03>=b.x+b.w&&a.y+a.h+.03>=b.y+b.h;
const ids=frame().targets.map(t=>t.id).sort();
let count=0,targets=0,pages=0;
function check(view){
  kit.view(view);
  let f=frame();
  const seen=new Set();
  const n=f.layout.pages;
  assert(n>0&&n<=6,JSON.stringify(view));
  for(let i=0;i<n;i++){
    const {body,lane,page}=f.layout;
    assert(!f.moving&&body.w>0&&contains(lane,body)&&f.targets.length>0,JSON.stringify({view,body,page}));
    if(view.hinge)assert(!overlaps(view.hinge,body));
    const current=new Set();
    for(const [j,t] of f.targets.entries()){
      assert(!current.has(t.id));current.add(t.id);
      if(!t.id.startsWith(":"))seen.add(t.id);
      assert(t.label&&t.box.w>=43.97&&t.box.h>=43.97&&contains(body,t.box),JSON.stringify({view,t,body}));
      for(let k=0;k<j;k++)assert(!overlaps(t.box,f.targets[k].box));
      targets++;
    }
    for(const l of f.lenses){
      assert(l.box.w>0&&l.box.h>0&&contains(lane,l.box),JSON.stringify({view,l}));
      if(l.kind==="switch"||l.kind==="rail")assert(l.run>0&&Math.abs(l.center)<=l.run+.01);
    }
    pages++;
    if(i+1<n){
      const next=f.targets.find(t=>t.id===":next"&&!t.disabled);
      assert(next,JSON.stringify({view,page,n}));
      assert.equal(kit.send("press",next.id).action,next.id);f=frame();
    }
  }
  assert.deepEqual([...seen].sort(),ids);
  // Return to the first page before varying the dimensions.
  if(n>1){
    for(let j=0;j<n;j++){
      if(f.layout.page===0)break;
      kit.send("press",f.targets.some(t=>t.id===":back")?":back":":next");f=frame();
    }
    assert.equal(f.layout.page,0);
  }
  count++;
}
for(const style of [{},{width:240,thumb:30,track:12,radius:44},{width:620,thumb:18,track:3,tint:0}]){
  kit.configure(style);
  for(const w of [240,258,276,288,300,320,344,360,375,390,402,414,430,460,512,555,626,680,744,812,920,990,1130,1440]){
    for(const h of [180,204,240,250,270,286,306,315,325,344,360,385,414,430,445,460,495,514,556,650,738,780,850,962,1194]){
      for(const scale of [1,1.12,1.32,1.55,2.6]){
        check({width:w,height:h,touch:w<900,scale,opaque:scale>2});
        if(w>=512)check({width:w,height:h,touch:true,scale,hinge:{x:w/2-6,y:0,w:12,h}});
        if(h>=385)check({width:w,height:h,touch:true,scale,hinge:{x:0,y:h/2-6,w,h:12}});
      }
    }
  }
}
kit.close();
console.log("Glint Wasm verified",count,"layouts,",pages,"pages and",targets,"hit targets");
