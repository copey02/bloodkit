// Exercise the exported module, including its allocator and independent handles.
const assert = require("node:assert/strict");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const {readFileSync} = require("node:fs");

const out = resolve(__dirname, "../../../build/glass-tab-bar");
const counts = {layouts: 0, targets: 0};
const right = b => b.x + b.w, bottom = b => b.y + b.h;
const overlap = (a,b) => right(a) > b.x+.01 && right(b) > a.x+.01 && bottom(a) > b.y+.01 && bottom(b) > a.y+.01;

function audit(ui, v) {
  const frame = ui.frame(16,true).frame;
  const {panel,layout,active,pending,menu} = frame;
  const ids = new Set(), seen = [];
  function check(b,id) {
    if (!(b.w > 0 && b.h > 0 && b.x >= -.01 && b.y >= -.01 && right(b) <= v.width+.01 &&
          bottom(b) <= v.height+.01 && (!v.hinge || !overlap(b,v.hinge)))) {
      assert.fail(JSON.stringify({id,v,b,layout}));
    }
  }
  assert(panel.targets.length);
  for (const t of panel.targets) {
    const b = t.box;
    check(b,t.id);
    assert(t.label && !ids.has(t.id),t.id);
    assert(b.w >= 43.99 && b.h >= 43.99,t.id);
    for (const prev of seen) if (overlap(b,prev.box))
      assert.fail(JSON.stringify({v,layout,t,prev}));
    ids.add(t.id); seen.push(t);
  }
  for (const lens of panel.lenses) check(lens.box,lens.id);
  if(pending) assert(ids.has(":keep") && ids.has(":discard") && ids.size===2);
  else if(menu) assert(ids.has(":dismiss") && ids.has(":new") && !ids.has(":menu"));
  else {
    assert(ids.has(":menu"));
    if(active)assert(ids.has("tab:"+active),JSON.stringify({active,v,layout}));
    assert.equal(panel.targets.filter(t=>t.role==="tab"&&t.selected).length,active?1:0);
    assert.equal(panel.targets.filter(t=>t.role==="tab").length,layout.pins+layout.count);
  }
  assert(!panel.focus || ids.has(panel.focus),panel.focus);
  counts.layouts++;counts.targets+=seen.length;
  return frame;
}

function* views() {
  for (const width of [192,205,224,240,254,288,320,338,375,390,402,455,480,555,559,560,576,640,728,820,1056,1366])
    for (const height of [164,172,212,223,234,247,255,266,289,306,320,355,369,404,455,548,574,732,874])
      for (const scale of [1,1.27,1.55]) yield {width,height,touch:width<820,scale};
  for (const [width,height] of [[669,898],[898,635],[600,540],[498,540],[456,550],[775,675],[618,532]])
    for (const vertical of [true,false]) for (const scale of [1,1.55]) for (const a of [.35,.5,.7])
      yield {width,height,scale,touch:true,hinge:vertical
        ? {x:width*a-6,w:12,y:0,h:height} : {x:0,y:height*a-6,w:width,h:12}};
}


function layoutTests(createHarbor){
  const ui=createHarbor();
  for(const v of views()){
    ui.view(v);
    const send=(kind,id)=>ui.send(kind,id);
    let f=audit(ui,v);
    send("key","9"); f=audit(ui,v);
    assert.equal(f.active,"River");
    send("key","1"); f=audit(ui,v);
    assert.equal(f.active,"Summit");
    send("key","3"); audit(ui,v);
    send("press",":menu");
    f=audit(ui,v);
    send("key","end");
    f=audit(ui,v);
    assert.equal(f.panel.focus,"pick:River");
    send("key","home");audit(ui,v);
    send("key","escape");audit(ui,v);
    send("key","5");audit(ui,v);
    assert.equal(send("key","close").action,"confirm");
    audit(ui,v);
    send("key","escape");audit(ui,v);
    send("key","3");
  }
  ui.close();
}

function integration(createHarbor) {
  const model={tabs:Array.from({length:21},(_,i)=>({id:"d"+i,title:"Study "+i,pinned:i<6})),active:"d5"};
  const a=createHarbor(model),b=createHarbor({tabs:[]});
  for(const width of [192,221,254,320,333,338,375,412,524,590,768,890,1200,1512]){
    const v={width,height:613};
    a.view(v);
    for(const tab of [112,154,220]){
      a.configure({tab,accent:0xef822c});
      for(const key of ["1","end","4","7","8","previous","9","next"]){
        a.send("key",key);
        const f=audit(a,v);
        assert.equal(f.active,a.snapshot().active);
        assert.equal(f.accent,0xef822c);
      }
    }
    b.view(v);const empty=audit(b,v);assert(!empty.active);
  }
  assert.throws(()=>a.replace({tabs:[{id:"a",title:"A"},{id:"a",title:"B"}]}),/Invalid/);
  assert.throws(()=>a.send("down","",Infinity),/Invalid/);
  assert.equal(a.snapshot().tabs.length,21);
  a.send("key","new");a.send("key","close");assert.equal(a.snapshot().tabs.length,21);
  assert.equal(b.snapshot().tabs.length,0);
  const long="🛶".repeat(3000);
  b.replace({tabs:[{id:"文",title:long}]});
  b.frame();assert.equal(b.snapshot().tabs[0].title,long);
  a.close();a.close();assert.throws(()=>a.snapshot(),/closed/);b.close();

  // Switching from the photo demo to host documents drops demo actions.
  const demo=createHarbor();
  demo.view({width:760,height:480});
  assert(demo.frame().frame.panel.targets.some(t=>t.id==="tool:favorite"));
  demo.replace(model);
  const state=demo.frame();
  assert.equal(state.photo,"");
  assert(!state.frame.panel.targets.some(t=>t.id.startsWith("tool:")));
  demo.close();
}

(async()=>{
  const binary = new WebAssembly.Module(readFileSync(resolve(out,"harbor.wasm")));
  assert.deepEqual(WebAssembly.Module.imports(binary),[]);
  const {createHarbor}=await import(pathToFileURL(resolve(out,"Harbor.mjs")));
  integration(createHarbor);
  layoutTests(createHarbor);
  console.log("Harbor",counts);
})().catch(e=>{console.error(e);process.exitCode=1});
