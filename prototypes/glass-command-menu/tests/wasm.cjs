// Exercise the shipped module and its real Wasm memory, without a browser.
const assert = require("node:assert/strict");
const {readFileSync} = require("node:fs");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const out = resolve(__dirname, "../../../build/glass-command-menu");
const desktop = {width: 990, height: 630};
const phone = {width: 375, height: 670, touch: true};
const overlap = (a, b) => Math.min(a.x+a.w, b.x+b.w)-Math.max(a.x,b.x) > .01 &&
                           Math.min(a.y+a.h, b.y+b.h)-Math.max(a.y,b.y) > .01;
const contains = (a, b) => b.x >= a.x-.01 && b.y >= a.y-.01 &&
                           b.x+b.w <= a.x+a.w+.01 && b.y+b.h <= a.y+a.h+.01;
const center = b => [b.x+b.w/2, b.y+b.h/2];
let layouts = 0, targets = 0;

function verify(view, state) {
  const {frame:f, snapshot:s, style} = state;
  const fail = (...items) => { throw Error(JSON.stringify([view,style,s.mode,s.depth,s.active,...items])); };
  const lane = f.layout.lane;
  if (!contains({x:0,y:0,w:view.width,h:view.height},lane)) fail("invalid lane",lane);
  if (view.hinge && overlap(view.hinge,lane)) fail("spans hinge",lane);
  if (!f.lenses.length || !f.targets.length) fail("empty surface");
  const seen = new Map();
  for (const t of f.targets) {
    const b=t.box;
    if (!t.id || !t.label.trim() || seen.has(t.id)) fail("ambiguous target",t);
    if (!(b.w>=43.99 && b.h>=(view.touch ? 43.99 : 29.99) && contains(lane,b))) fail("target bounds",lane,t);
    if (!f.lenses.some(l=>contains(l.box,b))) fail("uncovered",t);
    for (const other of seen.values()) if (overlap(b,other.box)) fail("overlap",t,other);
    seen.set(t.id,t);
  }
  if (s.active && (!seen.has(s.active) || seen.get(s.active).disabled)) fail("hidden selection");
  if (s.mode==="palette" && (!seen.has(":search") || !seen.has(":clear"))) fail("missing search");
  if (s.mode==="idle" && (!seen.has(":palette") || !seen.has(":context"))) fail("missing trigger");
  if (s.mode==="context" && s.depth>1 && view.touch && f.lenses.length!==1) fail("touch flyout");
  for (const l of f.lenses) {
    if (!contains(lane,l.box) || !(l.radius>0) || !(l.opacity>0)) fail("lens",l);
  }
  for (const t of f.ink) {
    if (!(t.alpha>=0 && t.alpha<=1 && t.box.w>0 && t.box.h>0) || !contains(lane,t.box)) fail("ink",t);
  }
  layouts++;
  targets+=seen.size;
}

function sweep(open) {
  const views=[];
  for (const width of [240,254,268,292,320,337,359,375,402,438,550,590,712,850,1024,1470])
    for (const height of [216,244,296,318,376,455,520,556,650,791,920]) {
      views.push({width,height});
      if (width>=550) views.push({width,height,hinge:{x:width/2-7,y:0,w:14,h:height}});
      if (height>=455) views.push({width,height,hinge:{x:0,y:height/2-6,w:width,h:12}});
    }
  const app=open();
  for (const style of [{},{width:300,menu:224,row:44,radius:12},{width:620,menu:356,row:54,radius:44}]) {
    app.configure(style);
    for (const scale of [1,1.17,1.75]) for (const touch of [false,true]) for (const size of views) {
      const v={...size,scale,touch};
      app.view(v);
      const check=()=>verify(v,app.frame(0,true));
      app.send("show","",1);check();
      app.send("key","end");check();
      app.send("filter","not-a-command");check();
      for (const x of [5,v.width-4]) {
        app.send("menu","keyboard",x,x===5?6:v.height-1);check();
        app.send("type","c");
        app.send("key","right");
        assert.equal(app.snapshot().depth,2);
        check();
      }
      app.send("suspend");
      app.send("feedback","Moved to Trash",1);check();
    }
  }
  app.close();
}

function commands(open) {
  const app=open();
  app.view(desktop);
  const key=k=>app.send("key",k).action;
  const before=app.snapshot();
  assert.equal(before.active,"favorite");
  key("tab");
  assert.equal(app.snapshot().active,"print0");
  app.send("filter","wll");
  assert.equal(key("enter"),"print1");
  assert.equal(app.snapshot().file,"Pond");
  assert.equal(key("⇧⌘P"),"pin");
  assert.equal(key("⇧⌘F"),"favorite");
  assert.equal(key("⇧⌘P"),"pin");
  assert.deepEqual(app.snapshot().recent,["pin","favorite","print1"]);
  app.send("menu","keyboard",180,180);
  let f=app.frame(0,true).frame;
  assert.equal(f.targets.find(t=>t.id==="favorite").selected,true);
  assert.equal(app.send("press","favorite").action,"favorite");
  assert.equal(app.snapshot().collection.favorites,0);
  assert.ok(app.snapshot().reversible);
  app.frame();
  assert.equal(app.send("press",":undo").action,":undo");
  assert.equal(app.snapshot().collection.favorites,2);
  assert.ok(app.snapshot().redo);
  key("⇧⌘Z");
  assert.equal(app.snapshot().collection.favorites,0);
  for (const id of ["print2","print0"]) {
    app.send("show","delete");
    assert.equal(key("enter"),"trash");
    assert.equal(app.snapshot().file,id==="print2"?"Coast":"Lift");
  }
  assert.equal(key("⌘2"),"");
  app.send("show","delete");
  assert.equal(key("enter"),"");
  assert.equal(app.snapshot().collection.removed,6);
  key("⌘Z");key("⌘Z");key("⌘1");
  assert.equal(app.snapshot().collection.removed,0);
  assert.equal(app.snapshot().redo,false);
  app.send("suspend");
  app.view(phone);
  app.send("hold","",30,30);
  assert.equal(app.frame(499,true).snapshot.mode,"idle");
  assert.equal(app.frame(1,true).snapshot.mode,"context");
  assert.equal(app.send("up","",30,30).action,"");
  app.send("press","looks");
  f=app.frame(20,true).frame;
  assert.ok(f.targets.some(t=>t.label==="Back from Color treatment"));
  app.view(desktop);
  assert.equal(app.frame(20,true).frame.lenses.length,2);
  assert.equal(key("escape"),"");
  f=app.frame(0,true).frame;
  const point=center(f.targets.find(t=>t.id==="looks").box);
  app.send("hover","",...point);
  assert.equal(app.frame(99).snapshot.depth,1);
  assert.equal(app.frame(1).snapshot.depth,2);
  app.send("cancel");app.send("suspend");
  app.send("show","",1);
  const row=center(app.frame().frame.targets.find(t=>t.field==="option").box);
  app.send("down","",...row);
  app.send("scroll","",1);
  assert.equal(app.send("up","",...row).action,"");
  assert.equal(app.snapshot().mode,"palette");
  app.close();app.close();
  assert.throws(()=>app.snapshot(),/closed/);
}

function catalogs(open) {
  const item={id:"paint",label:"Peindre",group:"Edit",keys:"⌘6"};
  const parent={id:"paper",label:"Papier"};
  const child={id:"card",label:"Card",parent:"paper",keys:"⌘7"};
  const a=open({items:[item,parent,child]}), b=open({items:[]});
  a.view(phone);b.view(desktop);
  a.send("show","Pein");
  for (const items of [
    [item,item], [{...item,id:":undo"}], [child], [item,{...child,parent:"",keys:item.keys}],
    [{...parent,parent:"card"},child], [{...item,keys:"⌘Z"}], [{...item,keys:"⌘K"}],
    [{...parent,keys:"⌘8"},child], [{...item,label:" "}]
  ]) {
    assert.throws(()=>a.replace({items}),/catalog/);
    assert.throws(()=>open({items}),/catalog/);
    assert.equal(a.snapshot().query,"Pein");
  }
  assert.equal(a.send("key","enter").action,"paint");
  b.send("show","",1);
  assert.equal(b.snapshot().count,0);
  assert.equal(b.send("key","enter").action,"");
  assert.deepEqual(b.snapshot().recent,[]);
  a.replace({items:[item,{...parent,disabled:true},child]});
  assert.equal(a.send("key","⌘7").action,"");
  a.restore(["bad","paint","paper","paint"]);
  assert.deepEqual(a.snapshot().recent,["paint"]);
  a.send("show","Papier",1);
  assert.equal(a.snapshot().count,1);
  assert.equal(a.send("key","enter").action,"");
  a.send("suspend");
  a.send("feedback","Saved",1);a.frame();
  assert.equal(a.send("press",":undo").action,":undo");
  assert.throws(()=>a.send("unknown"),/action/);
  assert.throws(()=>a.send("down","",Infinity,2),/input/);
  assert.throws(()=>a.view({width:0,height:1}),/viewport/);
  // Large UTF-8 frames grow the bridge buffer without dispatching twice.
  const label="Bleu 水色 ".repeat(1024), id="最終版".repeat(256);
  a.replace({items:[{id,label}]});
  a.send("show","",1);
  assert.equal(a.frame().frame.targets.find(t=>t.field==="option").label,label);
  assert.equal(a.send("press",id).action,id);
  assert.equal(a.snapshot().revision,2);
  assert.deepEqual(a.snapshot().recent,[id]);
  a.close();
  assert.throws(()=>a.send("key","enter"),/closed/);
  assert.equal(b.frame().snapshot.mode,"palette");
  b.close();
}

(async()=>{
  const binary=new WebAssembly.Module(readFileSync(resolve(out,"chord.wasm")));
  assert.deepEqual(WebAssembly.Module.imports(binary),[]);
  const {createChord}=await import(pathToFileURL(resolve(out,"Chord.mjs")).href);
  commands(createChord);
  catalogs(createChord);
  sweep(createChord);
  console.log("Chord Wasm passed",layouts,"layouts and",targets,"targets");
})().catch(error=>{ console.error(error); process.exitCode=1; });
