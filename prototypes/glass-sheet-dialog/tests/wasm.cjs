// Load the exact import-free adapter distributed with the example.
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const here=resolve(__dirname,"..");
const wasm=readFileSync(resolve(here,"../../build/glass-sheet-dialog/vesper.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)),[]);
const create=Function(readFileSync(resolve(here,"web/bridge.js"),"utf8")+"\nreturn modalEngine;")()(wasm);
const overlaps=(a,b)=>Math.min(a.x+a.w,b.x+b.w)-Math.max(a.x,b.x)>.02&&
  Math.min(a.y+a.h,b.y+b.h)-Math.max(a.y,b.y)>.02;
const contains=(a,b)=>a.x<=b.x+.02&&a.y<=b.y+.02&&b.x+b.w<=a.x+a.w+.02&&b.y+b.h<=a.y+a.h+.02;
const target=(f,id)=>f.targets.find(t=>t.id===id);
const phone={width:390,height:780,touch:true};
const host={sheet:{title:"Export",rows:[{title:"Size",id:"size",options:["Small","Large"]}],
  primary:"Export"},alert:{title:"Cancel export?",primary:"Wait",cancel:"Back"}};
const a=create(),b=create(host);
a.view(phone);b.view(phone);
assert.equal(a.frame().frame.modal,"sheet");
assert.equal(b.frame().frame.modal,"");
assert.equal(b.send("open").action,"open");
const f=b.frame(0,true).frame;
assert(target(f,"submit")&&!target(f,"more")&&!target(f,"style"));
assert.equal(b.send("press","choice-1-size").sheet.rows[0].number,1);
assert.equal(b.send("confirm").action,"alert");
assert.equal(b.send("press","submit").action,"");
assert.equal(b.frame(0,true).frame.targets.length,2);
assert.equal(b.send("press","destructive").action,"");
assert.equal(b.send("key","escape").action,"cancel");
assert.equal(b.frame(0,true).frame.focus,"remove");
assert.equal(b.send("dismiss").action,"unsaved");
b.frame(0,true);assert.equal(b.send("press","cancel").action,"dismiss");
assert.equal(b.frame(0,true).frame.focus,"open");
b.replace({sheet:{title:"Replacement"}});
assert.equal(b.send("confirm").action,"");
assert.equal(b.send("open").action,"open");
assert(!target(b.frame(0,true).frame,"remove"));
assert.throws(()=>b.replace({sheet:{title:"Test",rows:[{id:"a"},{id:"a"}]}}),/duplicate/);
assert.throws(()=>b.send("bad"),/Invalid/);
assert.throws(()=>b.view({width:1,height:0}),/viewport/);
assert.throws(()=>a.replace(host),/host/);
b.close();b.close();assert.throws(()=>b.frame(),/closed/);
assert.equal(a.send("press","plus-guests").sheet.rows[1].number,3);
assert.equal(a.send("press","remove").modal,"alert");
const alert=a.frame(0,true).frame;
assert.equal(alert.focus,"primary");
assert.equal(a.send("key","backtab").action,"");assert.equal(a.frame().frame.focus,"cancel");
assert.equal(a.send("key","tab").action,"");assert.equal(a.frame().frame.focus,"primary");
assert.equal(a.send("key","escape").action,"cancel");
assert.equal(a.frame(0,true).frame.focus,"remove");
assert.equal(a.send("press","submit").sheet.rows[1].number,3);
assert(a.frame(0,true).frame.description.includes("3 guests"));
a.configure({width:900,radius:-1,refraction:3,blur:45,tint:-1,accent:0x123456});
assert.deepEqual(a.frame().finish.style,{width:520,response:0.32,radius:16,refraction:1,blur:24,tint:0,accent:0x123456});
a.view({...phone,opaque:true});assert(a.frame().finish.primary.opaque);
a.close();

let layouts=0,hits=0;
function check(f,view){
  const ids=new Set(),body=f.layout.body;
  assert(!f.moving);assert.equal(f.layout.split,!!view.hinge);
  if(view.hinge||!view.touch)assert(!f.layout.drawer);
  assert(contains(f.layout.pane,body));
  for(const [i,t] of f.targets.entries()){
    const box=t.box;
    assert(!ids.has(t.id),t.id);ids.add(t.id);
    assert(box.w>=43.99&&box.h>=43.99,JSON.stringify(t));
    assert(contains(body,box),JSON.stringify(t));
    if(view.hinge)assert(!overlaps(box,view.hinge),t.id);
    for(let j=0;j<i;j++)assert(!overlaps(box,f.targets[j].box),t.id+" overlaps "+f.targets[j].id);
    hits++;
  }
  for(const p of f.lenses){
    assert(contains(body,p.box),p.id+" "+JSON.stringify(p.box));
    assert(p.radius>0&&p.radius<=Math.min(p.box.w,p.box.h)/2+.01);
  }
  if(f.modal==="sheet")assert(ids.has("submit")&&ids.has("cancel")&&ids.has("remove"));
  if(f.modal==="alert")assert.deepEqual([...ids].sort(),["cancel","destructive","primary"]);
  if(f.modal==="")assert.deepEqual([...ids],["open","inspect"]);
  layouts++;
}
function exercise(view,width){
  const c=create();
  try{
    c.configure({width});c.view(view);
    const frame=()=>{const f=c.frame(0,true).frame;check(f,view);return f};
    let f=frame();
    c.send("expand","",1);f=frame();
    if(f.layout.nav)assert(f.layout.start<=2&&f.layout.end>2,"details are visible after expansion");
    while(target(f,"back")){c.send("press","back");f=frame()}
    const touched=new Set();
    for(;;){
      for(const t of f.targets)touched.add(t.id);
      if(!target(f,"next"))break;
      const at=f.layout.page;
      c.send("press","next");f=frame();assert.equal(f.layout.page,at+1);
    }
    assert(touched.has("plus-guests")&&touched.has("choice-0-time"));
    c.send("press","remove");assert.equal(frame().modal,"alert");
    assert.equal(c.send("press","close").action,"");
    c.send("key","escape");assert.equal(frame().modal,"sheet");
    c.send("key","escape");assert.equal(frame().modal,"");
    for(const [x,y] of [[1,1],[view.width-1,view.height-1]]){
      c.send("inspect","",x,y);
      const popup=frame();
      assert.equal(popup.modal,"popover");
      if(view.hinge)assert(!overlaps(popup.layout.body,view.hinge));
      c.send("key","escape");assert.equal(frame().focus,"inspect");
    }
  }catch(error){console.error(JSON.stringify({view,width,layouts}));throw error}
  finally{c.close()}
}
// Include the exact boundary where a row of choices becomes one cycling
// control. A larger option set needs room for the gaps as well as the text.
for(let n=2;n<=11;n++){
  const options=Array.from({length:n},(_,i)=>"Option "+(i+1));
  const c=create({sheet:{title:"Format",rows:[{id:"format",title:"Quality",options}]},alert:host.alert});
  try{
    c.send("open");c.view(phone);
    for(let width=288;width<=520;width++){
      const v={width:655,height:530,touch:false};
      c.view(v);c.configure({width});
      const f=c.frame(0,true).frame;
      check(f,v);
      const choices=f.targets.filter(t=>t.id.startsWith("choice-"));
      const available=width-(width<300?28:46);
      if(available>=n*44+(n-1)*6)assert.equal(choices.length,n);
      else assert(target(f,"cycle-format")&&!choices.length);
    }
  }finally{c.close()}
}
for(const width of [254,280,320,375,390,430,490,590,615,616,690,730,812,922,1056,1340]){
  for(const height of [210,236,274,295,331,355,375,399,450,492,556,615,720,842,1120]){
    for(const touch of [true,false])for(const scale of [1,1.2,1.42])for(const w of [288,390,520]){
      exercise({width,height,touch,scale},w);
    }
  }
}
for(const width of [540,610,668,768,855,951,1100]){
  for(const height of [460,538,632,695,848,951,1246]){
    for(const scale of [1,1.42])for(const w of [288,520]){
      for(const offset of [-12,0,12]){
        const vertical={x:width/2-6+offset,y:0,w:12,h:height};
        const horizontal={x:0,y:height/2-6+offset,w:width,h:12};
        for(const hinge of [vertical,horizontal])exercise({width,height,hinge,touch:true,scale},w);
      }
    }
  }
}
console.log("Wasm verified",layouts,"layouts and",hits,"hit targets");
