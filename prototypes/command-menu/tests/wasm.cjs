const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {runInThisContext}=require("node:vm");
const entry=path=>resolve(__dirname,path);
const constructor=runInThisContext(readFileSync(entry("../web/bridge.js"),"utf8")+"\nmountCommands");
const bytes=readFileSync(entry("../../../build/command/menu.wasm"));
const moduleInfo=new WebAssembly.Module(bytes);
assert.deepEqual(WebAssembly.Module.imports(moduleInfo),[]);
const menu=constructor(bytes),other=constructor(bytes);
const opts={model:"Sonnet 5.6",effort:"Medium",chat:false,draft:false,image:false,waiting:false};
const models=other.present("models",true,opts).view;
assert.equal(models.active,"sonnet");
assert.equal(menu.present("palette",true,opts).view.active,"pick");
assert.equal(menu.event("query","effort").view.active,"reason");
assert.equal(menu.event("forward").view.active,"level2");
assert.equal(menu.event("escape").view.query,"effort");
assert.equal(other.event("accept").picked.label,"Sonnet 5.6");
assert.equal(menu.event("query","mini").view.active,"mini");
assert.equal(menu.event("accept").model,true);
assert.equal(menu.event("accept").picked,null);
const page={title:"Art",id:"art",placeholder:"Search",deep:false,items:[]};
for(let i=0;i<80;i++)page.items.push({...models.rows[0],id:"id"+i,label:"Lighthouse "+i+" · 写真",checked:false});
assert.equal(menu.present("art",true,opts,[page]).view.rows.length,80);
assert.equal(menu.event("end").view.active,"id79");
assert.equal(menu.event("query","写真 67").view.active,"id67");
assert.equal(menu.event("query","🗺".repeat(5000)).view.rows.length,0);
menu.event("query","");
const at={x:718,y:564,w:0,h:0};
for(const w of [260,320,390,740,1260]) for(const h of [140,284,720]) for(const mode of ["sheet","context","palette","anchor"]) {
  const touch=w<480;
  const box=menu.layout({area:{x:0,y:0,w,h},anchor:at,touch,sheet:mode==="sheet",palette:mode==="palette",context:mode==="context",line:touch?22:18,width:0},menu.defaults);
  assert.ok(box.panel.y>=0 && box.panel.x>=0 && box.panel.x+box.panel.w<=w && box.panel.y+box.panel.h<=h);
  assert.equal(box.positions.length,80);
  assert.ok(box.content>box.list.h);
}
// App-supplied IDs and fields may overlap the demo without firing a demo effect.
for(const id of ["opus","crop"]) {
  const custom={title:"File",id:"file",items:[{id,label:"Open"}]};
  assert.equal(menu.present("file",true,{},[custom]).view.active,id);
  const output=menu.event("accept");
  assert.equal(output.picked.id,id);
  assert.equal(output.model,false);assert.equal(output.prompt,"");
}
menu.close();other.close();
assert.throws(()=>menu.event("accept"),/unmounted/);
console.log("Zero-import Wasm passed independent menus, nested search, large queries, 80 custom rows and 60 layouts.");
