// Exercise the same import-free bridge as the standalone page.
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const here=resolve(__dirname,"..");
const wasm=readFileSync(resolve(here,"../../build/sidebar-inspector/vantage.wasm"));
const create=Function(readFileSync(resolve(here,"web/bridge.js"),"utf8")+"\nreturn sidebarEngine;")()(wasm);
const near=(a,b)=>Math.abs(a-b)<.02;
const overlaps=(a,b)=>Math.min(a.x+a.w,b.x+b.w)-Math.max(a.x,b.x)>.02&&
  Math.min(a.y+a.h,b.y+b.h)-Math.max(a.y,b.y)>.02;
const contains=(a,b)=>a.x<=b.x+.02&&a.y<=b.y+.02&&b.x+b.w<=a.x+a.w+.02&&b.y+b.h<=a.y+a.h+.02;
const get=(f,id)=>f.targets.find(t=>t.id===id);
const desktop={width:1060,height:640},phone={width:390,height:780,touch:true};
function custom(count=6){
  const items=Array.from({length:count},(_,i)=>({id:"r"+i,title:"Item "+i,disabled:i===1,unread:i===2?102:0}));
  const fields=Array.from({length:count},(_,i)=>({label:"Field "+i,value:"Value "+i}));
  return {navigation:{title:"Archive",sections:[{id:"main",title:"Main",items}]},
    details:{title:"Sample",fields,action:"Archive",colors:[123,456]}};
}
const a=create(),b=create(custom(21));
a.view(desktop);b.view(phone);
assert.equal(a.frame().frame.selected,"all");assert.equal(b.frame().file,"");
assert.equal(b.frame().frame.sidebar_open,false);
assert.equal(b.send("select","r1").action,"");
assert.equal(b.send("select","r20").action,"select");
b.send("key","sidebar");
assert(get(b.frame().frame,"item-r20"));
assert.equal(b.send("press","item-r0").action,"");
b.send("key","home");assert.equal(b.frame().frame.focus,"section-main");
b.send("key","down");assert.equal(b.frame().frame.focus,"item-r0");
b.send("key","down");assert.equal(b.frame().frame.focus,"item-r2");
assert.equal(get(b.frame().frame,"item-r2").label,"Item 2, 102 unread");
assert.equal(b.send("key","enter").selected,"r2");
assert.equal(b.frame().frame.sidebar_open,false);
b.send("key","inspector");
let info=b.frame().frame;
assert(info.description.includes("Field 0"));
assert(get(info,"info-later"));b.send("press","info-later");
assert(get(b.frame().frame,"info-earlier"));
assert.equal(b.send("press","action").action,"action");
b.replace({navigation:{title:"Empty"}});
assert.equal(b.frame(0,true).frame.selected,"");
assert.equal(a.frame().frame.selected,"all");
const duplicate=custom();
duplicate.navigation.sections[0].items.push({id:"r1",title:"Duplicate"});
assert.throws(()=>b.replace(duplicate),/duplicate/);
assert.throws(()=>a.replace(custom()),/host sidebar/);
assert.throws(()=>a.send("invalid"),/Invalid/);
assert.throws(()=>create({navigation:{sections:[{id:"abc"}]}}),/model/);
assert.throws(()=>b.view({width:0,height:30}),/viewport/);
b.close();b.close();assert.throws(()=>b.frame(),/closed/);
assert.equal(a.send("press","item-shared").action,"select");
let state=a.frame(16);
assert(state.frame.moving);assert.equal(state.file,"Tide");
assert.equal(get(state.frame,"item-shared").label,"Shared");
assert.equal(a.send("press","next").action,"next");
assert.equal(a.frame().file,"BlueHour");
assert.match(a.send("press","action").palette,/^#[A-F0-9]{6}( #[A-F0-9]{6}){5}$/);
assert.equal(a.send("select","all").selected,"all");
a.configure({width:999,tint:1,blur:-2,radius:2,refraction:2,accent:0xabcdef});
assert.deepEqual(a.frame().finish.style,{width:356,tint:.8,blur:0,radius:14,refraction:1,accent:0xabcdef});
a.view({...phone,opaque:true});assert(a.frame().finish.panel.opaque);
a.close();

let layouts=0,hits=0;
function check(f,view){
  const bounds={x:0,y:0,w:view.width,h:view.height};
  const ids=new Set();
  assert(!f.moving);assert.equal(f.layout.split,!!view.hinge);
  if(view.hinge)assert(!f.layout.compact);
  for(const [i,t] of f.targets.entries()){
    const box=t.box;
    assert(!ids.has(t.id),t.id);ids.add(t.id);
    assert(box.w>=43.99&&box.h>=43.99,JSON.stringify(t));
    assert(contains(bounds,box),JSON.stringify(t));
    if(view.hinge)assert(!overlaps(box,view.hinge),t.id);
    for(let j=0;j<i;j++)assert(!overlaps(box,f.targets[j].box),t.id+" overlaps "+f.targets[j].id);
    hits++;
  }
  for(const p of f.lenses){
    assert(contains(bounds,p.box),p.id+" "+JSON.stringify(p.box));
    if(view.hinge)assert(!overlaps(p.box,view.hinge),p.id);
    assert(p.radius>0&&p.radius<=Math.min(p.box.w,p.box.h)/2+.01);
  }
  if(f.modal==="info")assert(ids.has("close-info")&&!ids.has("toggle"));
  if(f.modal==="sidebar")assert(ids.has("toggle")&&!ids.has("info"));
  if(f.layout.split)assert(ids.has("toggle"));
  if(f.sidebar_open&&ids.has("width"))assert(near(f.layout.grip.x,f.layout.sidebar.x+f.layout.sidebar.w-10));
  assert(ids.size>0);
  layouts++;
}
function exercise(view,width){
  const c=create();
  try{
    c.configure({width});
    c.view(view);
    const frame=()=>c.frame(0,true).frame;
    let f=frame();
    if(f.inspector_open){c.send("key","inspector");f=frame()}
    check(f,view);
    assert(get(f,"info"));
    c.send("key","inspector");f=frame();
    check(f,view);assert(get(f,"close-info"));assert(get(f,"action"));
    if(view.hinge)assert(get(f,"toggle"));
    c.send("key","escape");frame();
    c.send("key","sidebar");f=frame();check(f,view);
    c.send("key","end");f=frame();check(f,view);assert(get(f,"item-road"));
    c.send("key","left");frame();c.send("key","left");f=frame();check(f,view);
    assert(!get(f,"item-road"));
  }catch(e){console.error(JSON.stringify({view,width,layouts}));throw e}
  finally{c.close()}
}
for(const width of [280,320,375,390,430,510,635,636,660,710,728,762,805,844,900,1024,1210,1450]){
  for(const height of [210,245,290,330,375,419,455,510,540,640,730,844,1150]){
    for(const touch of [true,false])for(const scale of [1,1.23,1.42])for(const w of [204,226,356]){
      exercise({width,height,touch,scale},w);
    }
  }
}
for(const width of [520,640,762,800,910,1050]){
  for(const height of [460,522,614,735,856,938,1246]){
    for(const scale of [1,1.42])for(const w of [204,356]){
      for(const offset of [-12,0,12]){
        const vertical={x:width/2-6+offset,y:0,w:12,h:height};
        const horizontal={x:0,y:height/2-6+offset,w:width,h:12};
        for(const hinge of [vertical,horizontal])exercise({width,height,hinge,touch:true,scale},w);
      }
    }
  }
}
console.log("Wasm verified",layouts,"layouts and",hits,"hit targets");
