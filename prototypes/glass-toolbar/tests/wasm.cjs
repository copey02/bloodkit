// Run against the same import-free Blood module shipped in the demos.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const root = resolve(__dirname, "../../../build/glass-toolbar");
const counts = {layouts:0, targets:0};
const right = b => b.x + b.w, bottom = b => b.y + b.h;
const overlaps = (a,b) => right(a)>b.x+.01 && right(b)>a.x+.01 && bottom(a)>b.y+.01 && bottom(b)>a.y+.01;
const modes = ["icons", "list", "columns", "gallery"];
const desktop = {width:1040, height:764, lights:true};

function audit(result,view) {
  const {frame:{panel,layout:l,fields},images} = result;
  function check(b,id) {
    if (!(b.w>0 && b.h>0 && b.x>=-.01 && b.y>=-.01 && right(b)<=view.width+.01 && bottom(b)<=view.height+.01 &&
          (!view.hinge || !overlaps(b,view.hinge)))) assert.fail(JSON.stringify({view,id,b,l}));
  }
  const seen = new Map();
  for (const t of panel.targets) {
    const b=t.box;
    check(b,t.id);
    assert(t.label && !seen.has(t.id),t.id);
    const min = view.touch ? 44 : 32;
    if (b.w < min-.01 || b.h < min-.01) assert.fail(JSON.stringify({view,t,l}));
    for (const [id,box] of seen) if(overlaps(b,box)) assert.fail(JSON.stringify({view,id,box,t,l}));
    if (l.lights && overlaps(b,{x:19,y:19,w:60,h:14})) assert.fail(JSON.stringify({view,t,l}));
    seen.set(t.id,b);
  }
  assert(seen.has(":toggle"));
  if(l.pages>1)assert(seen.has(":prev")&&seen.has(":next"),"missing page controls");
  if(!l.drawer) assert(seen.has(":search"),JSON.stringify({view,l}));
  if(l.drawer) assert(!seen.has("fit") && !seen.has(":search") && !seen.has("favorite"));
  assert(!panel.focus || seen.has(panel.focus));
  for(const img of images) {
    check(img.box,img.name);
    assert([l.content,l.auxiliary].some(b=>img.box.x>=b.x-.01 && img.box.y>=b.y-.01 &&
      right(img.box)<=right(b)+.01 && bottom(img.box)<=bottom(b)+.01));
  }
  for(const lens of panel.lenses) {
    check(lens.box,lens.id);
    if(lens.kind!=="plate") assert(!overlaps(lens.box,l.content),JSON.stringify({view,lens,l}));
  }
  for(const f of fields) {
    check(f.box,f.id);
    assert(seen.has(f.id) && f.box.x >= f.hit.x-.01 && right(f.box) <= right(f.hit)+.01);
  }
  counts.layouts++;
  counts.targets+=seen.size;
}

function* views() {
  for(const width of [254,288,320,338,358,390,414,465,512,597,598,619,634,650,728,840,1040,1280])
    for(const height of [146,180,208,255,288,320,370,402,428,567,720,890])
      for(const scale of [1,1.3,1.65]) for(const touch of [true,false])
        yield {width,height,scale,touch,lights:!touch,dark:height%3===0,contrast:height===370,opaque:width===597};
  for(const [width,height] of [[669,898],[898,635],[600,540],[498,540],[456,550],[775,675],[618,532]])
    for(const vertical of [true,false]) for(const scale of [1,1.65]) for(const a of [.35,.5,.7])
      yield {width,height,scale,touch:true,hinge:vertical ?
        {x:width*a-6,w:12,y:0,h:height} : {x:0,y:height*a-6,w:width,h:12}};
}

function sweep(create) {
  const ui=create();
  for(const v of views()) {
    ui.view(v);
    const run=()=>audit(ui.frame(16,true),v);
    for(const mode of modes) {
      ui.send("key",mode);run();
      ui.send("key","sidebar");run();
      ui.send("key","sidebar");run();
    }
    ui.send("key","search");run();
    ui.send("edit",{id:":search",text:"Italy"});run();
    ui.send("edit",{id:":search",text:"not in this library"});run();
    ui.send("key","escape");ui.send("key","escape");run();
  }
  ui.close();
}

function host(create) {
  const model={title:"Notes",destinations:[{id:"notes",label:"Notes"},{id:"archive",label:"Archive"}]};
  const a=create(model),b=create();
  a.view(desktop);b.view(desktop);
  assert.equal(a.frame().images.length,0);
  assert.equal(b.frame().images.length,7);
  assert.throws(()=>a.replace({...model,destinations:[model.destinations[0],model.destinations[0]]}),TypeError);
  assert.throws(()=>create({title:""}),TypeError);
  assert.throws(()=>a.send("unknown"),TypeError);
  assert.throws(()=>a.view({width:Infinity,height:40}),RangeError);
  assert.throws(()=>a.configure({accent:"blue"}),TypeError);
  assert.equal(a.snapshot().section,"notes");
  assert.equal(a.send("press",":nav:archive").action,"navigate");
  assert.equal(a.snapshot().section,"archive");
  assert.equal(b.snapshot().section,"library");
  const large="海".repeat(5500);
  a.send("edit",{id:":search",text:large});
  assert.equal(a.frame().frame.fields[0].text,large);
  assert.equal(a.snapshot().revision,3);
  assert.equal(a.send("key","back").action,"navigate");
  assert.equal(a.snapshot().search,"");
  a.configure({sidebar:260});
  a.frame();
  a.send("set",":tint",.83);
  a.configure({blur:12});
  assert.equal(a.snapshot().style.tint,.83);
  a.replace({...model,title:"Finder"});
  assert.equal(a.snapshot().style.sidebar,260);
  assert.equal(a.snapshot().back,false);
  assert.equal(a.frame().frame.fields[0].label,"Search Finder");
  const before=b.snapshot().revision;
  b.send("key","sidebar");
  for(let ms=0;ms<800;ms+=16) audit(b.frame(16,false),desktop);
  assert.equal(b.snapshot().revision,before+1);
  assert.equal(b.frame().frame.panel.moving,false);
  assert.equal(b.frame().frame.layout.side.w,0);
  a.close();a.close();assert.throws(()=>a.frame(),/closed/);
  assert.equal(b.snapshot().section,"library");
  b.close();
}

async function main() {
  const module=new WebAssembly.Module(fs.readFileSync(resolve(root,"mariner.wasm")));
  assert.deepEqual(WebAssembly.Module.imports(module),[]);
  const {createMariner}=await import(pathToFileURL(resolve(root,"Mariner.mjs")));
  host(createMariner);sweep(createMariner);
  console.log("Mariner Wasm",counts);
}
main().catch(err=>{console.error(err);process.exitCode=1});
