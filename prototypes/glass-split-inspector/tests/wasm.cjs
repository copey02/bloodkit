// Exercise the actual module in Node, with no DOM, GPU or host imports.
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/glass-split-inspector");
const wasm=new WebAssembly.Module(readFileSync(resolve(out,"loom.wasm")));
assert.deepEqual(WebAssembly.Module.imports(wasm),[]);
const wide={width:1036,height:660};
const phone={width:392,height:780,touch:true};
const target=(state,id)=>state.frame.targets.find(t=>t.id===id);
function model(count=3){
  const items=Array.from({length:count},(_,i)=>({id:"row"+i,title:"Print "+i,disabled:i===1,unread:i===2?17:0}));
  const details={heading:"Details",colors:[123,456],action:"Reset",title:"Album",
    fields:Array.from({length:count},(_,i)=>({label:"Note "+i,value:"Field "+i}))};
  const tools=Array.from({length:9},(_,i)=>({id:"a"+i,label:"Action "+i,symbol:"folder"}));
  const dials=Array.from({length:count},(_,i)=>({id:"d"+i,label:"Control "+i,value:i}));
  return {library:{navigation:{title:"Custom",sections:[{id:"g",title:"Favorites",items}]},
    selected:"row1",content:{title:"Untitled",tools,paging:true},details},dials};
}

let frames=0,targets=0;
const within=(b,r)=>b.x>=r.x-.02&&b.y>=r.y-.02&&b.x+b.w<=r.x+r.w+.02&&b.y+b.h<=r.y+r.h+.02;
const overlap=(a,b)=>a.x+.02<b.x+b.w&&b.x+.02<a.x+a.w&&a.y+.02<b.y+b.h&&b.y+.02<a.y+a.h;
function verify(state,v){
  const {frame,snapshot:s}=state,l=s.layout;
  const window={x:0,y:0,w:v.width,h:v.height};
  const seen=new Set();
  assert(within(window,s.backdrop));
  if(!l.compact)assert(l.canvas.w>=state.style.canvas_min-.05);
  if(s.modal)assert(l.compact&&!target(state,"sidebar")&&!target(state,"next"));
  if(l.compact)assert(!target(state,"leading")&&!target(state,"trailing"));
  for(const [i,t] of frame.targets.entries()){
    const b=t.box;
    assert(!seen.has(t.id)&&t.label.trim(),t.id);seen.add(t.id);
    assert(b.w>=43.99&&b.h>=43.99&&within(b,window),t.id);
    assert(within(b,l.leading)||within(b,l.trailing),t.id);
    if(v.hinge)assert(!overlap(b,v.hinge),t.id);
    if(t.role==="slider"){
      assert(t.min<t.max&&t.number>=t.min-.01&&t.number<=t.max+.01&&t.value,t.id);
    }
    for(let j=0;j<i;j++){
      const other=frame.targets[j];
      assert(!overlap(b,other.box),t.id+" overlaps "+other.id);
    }
    targets++;
  }
  if(!frame.moving){
    assert(target(state,s.modal?"close":"sidebar"));
    for(const lens of frame.lenses){
      if(frame.dragging)break;
      assert(within(lens.box,window),lens.id);
      if(v.hinge)assert(!overlap(lens.box,v.hinge),lens.id);
    }
  }
  frames++;
}

function sweep(create){
  const widths=[294,320,360,375,402,441,540,593,594,595,620,655,669,704,728,750,816,924,996,1110,1480];
  const heights=[224,247,286,338,356,357,376,377,378,382,390,391,410,445,490,539,556,624,669,781,912];
  const configurations=[{}, {sidebar:171,inspector:182}, {sidebar:352,inspector:384},
    {sidebar:320,inspector:199,canvas_min:275}];
  for(const style of configurations)for(const scale of [1,1.35,2.1]){
    const c=create();
    c.configure(style);
    function pass(v){
      function check(){
        const result=c.frame(0,true);
        try{verify(result,v)}
        catch(error){
          console.error({v,style,layout:result.snapshot.layout,modal:result.snapshot.modal});
          throw error;
        }
        return result;
      }
      c.view({...v,scale});
      const home=check();
      if(home.snapshot.layout.compact){
        for(const id of ["sidebar","inspector"]){
          c.send("key",id);const modal=check();
          assert.equal(modal.snapshot.modal,id);
          if(target(modal,"expand")){c.send("press","expand");check()}
          c.send("key","escape");check();
        }
      }else{
        for(const id of ["sidebar","inspector","sidebar","inspector"]){
          c.send("key",id);check();
        }
      }
    }
    for(const touch of [false,true])for(const width of widths)for(const height of heights)pass({width,height,touch});
    for(const width of [610,669,720,818,845,900,961,1040,1280]){
      for(const height of [585,669,730,842,954,1012]){
        pass({width,height,touch:true,hinge:{x:width/2-6,y:0,w:12,h:height}});
        pass({width,height,touch:true,hinge:{x:0,y:height/2-6,w:width,h:12}});
      }
    }
    for(const x of [385.5,469.5])pass({width:867,height:635,touch:true,hinge:{x,y:0,w:12,h:635}});
    c.close();
  }
}

function custom(create){
  const a=create(),b=create(model(24));
  a.view(wide);b.view({...phone,height:310});
  const show=()=>b.frame(0,true);
  assert.equal(a.frame().snapshot.file,"Beacon");
  assert.equal(show().snapshot.selected,"row0");
  assert.equal(show().snapshot.file,"");
  b.send("key","sidebar");
  assert.equal(b.send("press","next").action,"");
  const rows=new Set(),dials=new Set(),fields=new Set();
  for(const id of ["nav","info"]){
    if(id==="info"){b.send("key","escape");show();b.send("key","inspector")}
    for(let i=0;i<80;i++){
      const page=show();
      for(const t of page.frame.targets){
        if(t.id.startsWith("item-"))rows.add(t.id);
        if(t.id.startsWith("dial-"))dials.add(t.id);
        if(t.id==="item-row1"){
          assert(t.disabled);assert.equal(b.send("press",t.id).action,"");
        }
      }
      for(const k of page.frame.ink)if(k.text.startsWith("Field "))fields.add(k.text);
      const next=target(page,id+"-next");
      if(!next||next.disabled)break;
      b.send("press",next.id);
    }
  }
  assert.deepEqual([rows.size,dials.size,fields.size],[24,24,24]);
  assert.equal(b.send("press","action").action,"action");
  b.send("key","escape");show();
  const tools=new Set();
  for(let i=0;i<9;i++){
    const state=show();
    for(const t of state.frame.targets)if(t.id.startsWith("tool-"))tools.add(t.id);
    b.send("press","more");
  }
  assert.equal(tools.size,9);
  const bad=model();
  bad.library.navigation.sections[0].items[2].id="row0";
  const before=b.snapshot();
  assert.throws(()=>b.replace(bad),/Invalid/);
  assert.deepEqual(b.snapshot(),before);
  assert.throws(()=>create(bad),/Invalid/);
  assert.throws(()=>b.configure({sidebar:"wrong"}),/Invalid/);
  assert.throws(()=>b.send("swipe"),/Invalid/);
  assert.throws(()=>b.send("move","",NaN),RangeError);
  assert.throws(()=>b.view({width:-1,height:1}),RangeError);
  const large=model();
  large.library.content.title="Açúcar 日本語 🏔 ".repeat(900);
  b.replace(large);
  assert.equal(show().snapshot.caption,large.library.content.title);
  b.replace({});b.view(wide);
  assert(!target(show(),"inspector"));
  assert.equal(a.snapshot().selected,"print0");
  b.close();b.close();assert.throws(()=>b.frame(),/closed/);
  a.close();
}
function motion(create){
  const c=create();
  for(const v of [wide,{width:626,height:520},phone]){
    c.view(v);c.frame(0,true);
    for(const id of ["sidebar","sidebar","inspector","inspector"]){
      c.send("key",id);
      for(let i=0;i<76;i++){
        const state=c.frame(8.33);
        verify(state,v);
        if(!state.frame.moving)break;
      }
      assert(!c.frame().frame.moving);
    }
  }
  c.close();
}
(async()=>{
  const {createLoom}=await import(pathToFileURL(resolve(out,"Loom.mjs")));
  custom(createLoom);
  motion(createLoom);
  sweep(createLoom);
  console.log("Loom Wasm passed",frames,"frames and",targets,"targets");
})().catch(error=>{console.error(error);process.exitCode=1});
