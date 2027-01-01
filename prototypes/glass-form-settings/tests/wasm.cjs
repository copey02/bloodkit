// Exercise the exported module, including its allocator and independent handles.
const assert = require("node:assert/strict");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const {readFileSync} = require("node:fs");

const out = resolve(__dirname, "../../../build/glass-form-settings");
const counts = {layouts: 0, targets: 0};
const right = b => b.x + b.w, bottom = b => b.y + b.h;
const overlap = (a,b) => right(a) > b.x+.01 && right(b) > a.x+.01 && bottom(a) > b.y+.01 && bottom(b) > a.y+.01;

function audit(ui, v) {
  const frame = ui.frame(16,true).frame;
  const {panel,layout,dirty} = frame;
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
  for (const field of frame.fields) {
    check(field.box,field.id);
    assert(ids.has(field.id));
    assert(field.box.x >= field.hit.x && right(field.box) <= right(field.hit)+.01);
    assert(field.box.y >= field.hit.y-.01 && bottom(field.box) <= bottom(field.hit)+.01);
  }
  if (dirty && v.height >= 212) assert(ids.has(":apply") && ids.has(":reset") && ids.has(":undo"));
  if (frame.list && !layout.split) assert(ids.has(":nav"));
  assert(ids.has(":search") || ids.has(":nav"));
  assert(!panel.focus || ids.has(panel.focus));
  counts.layouts++;
  counts.targets += seen.length;
  return frame;
}

function* views() {
  for (const width of [254,288,320,338,375,390,402,455,480,555,559,560,576,640,728,820,1056])
    for (const height of [146,172,212,223,234,247,255,266,289,306,320,355,369,404,455,548,574,732,874])
      for (const scale of [1,1.27,1.55]) yield {width,height,touch:width<820,scale};
  for (const [width,height] of [[669,898],[898,635],[600,540],[498,540],[456,550],[775,675],[618,532]])
    for (const vertical of [true,false]) for (const scale of [1,1.55]) for (const a of [.35,.5,.7])
      yield {width,height,scale,touch:true,hinge:vertical
        ? {x:width*a-6,w:12,y:0,h:height} : {x:0,y:height*a-6,w:width,h:12}};
}

function layoutTests(createLedger) {
  const ui = createLedger();
  const press = id => ui.send("press",id), edit = (id,text) => ui.send("edit",{id,text});
  for (const v of views()) {
    ui.view(v);
    press(":section:display");
    assert.equal(audit(ui,v).dirty,0);
    ui.send("set","tone",0);
    const f = audit(ui,v);
    if (!f.layout.split) {
      press(":nav");
      const nav = audit(ui,v);
      for (let i=1;i<nav.nav_pages;i++) { press(":later"); audit(ui,v) }
      press(":nav");
    }
    for (const section of ["battery","profile","display","sound","focus"]) {
      press(":section:"+section);
      if (section==="battery") { ui.send("set","dimAt",6); assert.equal(press(":apply").action,"invalid") }
      if (section==="profile") { edit("name",""); assert.equal(press(":apply").action,"invalid") }
      const a = audit(ui,v);
      assert.equal(a.section,section);
      for (let i=a.page+1;i<a.pages;i++) { press(":next"); audit(ui,v) }
      if (section==="battery") ui.send("set","dimAt",3);
      if (section==="profile") edit("name","Sam");
    }
    ui.send("key","search");
    assert(audit(ui,v).fields.some(e=>e.id===":search"));
    edit(":search","a"); audit(ui,v);
    edit(":search","no such setting"); assert.equal(audit(ui,v).results,0);
    press(":clear"); press(":reset"); audit(ui,v); press(":dismiss");
  }
  ui.close();
}

function interactionTests(createLedger) {
  const v = {width:790,height:645}, ui = createLedger();
  ui.view(v);
  const initial = ui.snapshot(), b = audit(ui,v).panel.targets.find(t=>t.id==="brightness").box;
  function drag(kind,fraction,time) { return ui.send(kind,"",b.x+b.w*fraction,b.y+.8*b.h,time) }
  drag("down",.65,0); drag("move",.3,.05);
  assert(ui.frame(16).frame.panel.dragging);
  assert.deepEqual(ui.snapshot(),initial);
  ui.view({width:390,height:740,touch:true}); ui.frame(16);
  drag("up",.2,.1);
  assert.deepEqual(ui.snapshot(),initial);
  ui.view(v); ui.frame(0,true);
  drag("down",.65,.4); drag("move",.3,.5);
  assert.equal(drag("up",.18,.6).action,"edit");
  assert.equal(ui.snapshot().changed,1);
  assert(ui.snapshot().draft.find(x=>x.id==="brightness").number<30);
  ui.send("key","undo"); assert.deepEqual(ui.snapshot(),initial);
  assert.equal(ui.send("press","tone").message,"True Tone, off");
  ui.send("key","search"); ui.send("edit",{id:":search",text:"font"});
  assert.equal(audit(ui,v).results,2);
  assert.equal(ui.send("key","enter").focus,"size:minus");
  ui.send("key","right");
  assert.equal(ui.snapshot().changed,2);
  assert.equal(ui.send("key","apply").revision,1);
  assert.equal(ui.send("key","undo").revision,2);
  assert.deepEqual(ui.snapshot().saved,initial.saved);
  assert.throws(()=>ui.send("bad"),TypeError);
  assert.throws(()=>ui.send("set","tone",NaN),RangeError);
  assert.throws(()=>ui.replace({sections:[]}),TypeError);
  assert.deepEqual(ui.snapshot().saved,initial.saved);
  const rows = [
    {id:"key",label:"Key",kind:"text",text:"🔑",required:true},
    {id:"four",label:"Quality",kind:"segments",choices:["Lo","Med","Hi","Max"]},
    {id:"lock",label:"Fixed",kind:"switch",disabled:true},
  ];
  const custom = {sections:[{id:"file",title:"Export",rows}]};
  const second = createLedger(custom);
  ui.replace(custom);
  ui.view(v);
  assert.equal(audit(ui,v).results,3);
  assert.equal(ui.send("press","lock").action,"");
  assert.equal(ui.send("press","four:3").action,"edit");
  const long = "Résumé 🏔️ ".repeat(1900);
  ui.send("edit",{id:"key",text:long});
  assert.equal(ui.send("key","apply").revision,3);
  assert.equal(ui.snapshot().saved[0].text,long);
  assert.equal(second.snapshot().draft[0].text,"🔑");
  assert.equal(second.snapshot().revision,0);
  const defaults = second.frame().finish.style;
  second.configure({width:320});
  second.configure({accent:0x225588});
  assert.deepEqual(second.frame().finish.style,{...defaults,width:320,accent:0x225588});
  for (const v of views()) {
    second.view(v);
    const f = audit(second,v);
    for (let j=1;j<f.pages;j++) { second.send("press",":next"); audit(second,v) }
    second.send("press",":section:file");
  }
  assert.equal(second.frame().finish.style.accent,0x225588);
  second.close(); second.close();
  assert.throws(()=>second.frame(),/closed/);
  assert.equal(ui.snapshot().saved[0].text,long);
  ui.close();
}

(async()=>{
  assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(readFileSync(resolve(out,"ledger.wasm")))),[]);
  const {createLedger} = await import(pathToFileURL(resolve(out,"Ledger.mjs")));
  interactionTests(createLedger);
  layoutTests(createLedger);
  console.log("Ledger",counts);
})().catch(e=>{console.error(e);process.exitCode=1});
