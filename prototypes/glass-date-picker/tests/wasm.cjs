// Exercise the actual packaged engine without a DOM or a time zone.
const {readFileSync}=require("node:fs");
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const output=resolve(__dirname,"../../../build/glass-date-picker");
const binary=new WebAssembly.Module(readFileSync(resolve(output,"solstice.wasm")));
assert.deepEqual(WebAssembly.Module.imports(binary),[]);
const iso=ms=>new Date(ms).toISOString().slice(0,10);
const right=b=>b.x+b.w,bottom=b=>b.y+b.h;
function overlap(a,b){
  return a.x+.01<right(b)&&b.x+.01<right(a)&&a.y+.01<bottom(b)&&b.y+.01<bottom(a);
}
let layouts=0,targets=0,days=0;
function verify(view,state){
  const {frame:f,snapshot:s}=state,ids=new Set();
  const fail=(...points)=>assert.fail(JSON.stringify([view,...points]));
  if(!f.targets.length)fail("blank");
  const boxes=[];
  for(const t of f.targets){
    const {box:b,id}=t;
    if(ids.has(id)||!t.label||!(b.w>=43.99&&b.h>=43.99&&b.x>=-.01&&b.y>=-.01&&
      right(b)<=view.width+.01&&bottom(b)<=view.height+.01))fail(id,b);
    if(view.hinge&&overlap(view.hinge,b))fail("hinge",id,b);
    for(const prev of boxes)if(overlap(prev.box,b))fail("overlap",prev.id,prev.box,id,b);
    ids.add(id);boxes.push(t);targets++;
  }
  if(s.opened){
    for(const id of ["style","single","range","clear","start"])if(!ids.has(id))fail(id);
    if(!ids.has("back")&&!ids.has("apply"))fail("no exit");
    if(!ids.has("quick")&&!ids.has("week"))fail("no presets");
  }
  for(const l of f.lenses){
    const b=l.box;
    if(!(b.w>0&&b.h>0&&b.x>=-.01&&b.y>=-.01&&right(b)<=view.width+.01&&bottom(b)<=view.height+.01))fail(l.id,b);
    if(view.hinge&&overlap(view.hinge,b))fail("hinge lens",l.id,b);
  }
  for(const i of f.ink){
    if(i.kind!=="text")continue;
    const b=i.box;
    if(!(i.size>0&&i.alpha>=0&&i.alpha<=1&&b.w>0&&b.h>0))fail(i);
    if(view.hinge&&overlap(view.hinge,b))fail("hinge text",i);
  }
  layouts++;
  return ids;
}
function sweep(open){
  const s=open(),draw=v=>{s.view(v);return verify(v,s.frame(20,true))};
  const press=id=>s.send("press",id);
  const widths=[188,199,240,293,307,308,320,352,374,375,390,402,416,466,490,533,534,540,558,615,652,669,716,786,820,919,951,1024,1440];
  const heights=[286,302,326,334,344,360,364,375,384,390,399,400,404,414,456,480,482,500,530,543,544,556,599,600,633,666,679,707,768,851,946,1080];
  const poses=[];
  for(const width of widths)for(const height of heights){
    if(width<534&&height<364)continue;
    poses.push({width,height});
  }
  for(const w of [884,920,951,1024,1184])for(const h of [516,615,669,768]){
    poses.push({width:w,height:h,hinge:{x:w/2-6,y:0,w:12,h}});
    poses.push({width:h,height:w,hinge:{x:0,y:w/2-6,w:h,h:12}});
  }
  for(const x of [310,375,432])for(const right of [206,235,288,327,336,345]){
    poses.push({width:x+12+right,height:615,hinge:{x,y:0,w:12,h:615}});
  }
  for(const scale of [1,1.15,1.4,1.55,3.12]){
    for(const view of poses){
      const v={...view,touch:true,scale,opaque:scale>1.5};
      const ids=draw(v);
      press("months");draw(v);press("months");
      press("end");draw(v);
      press("minute");draw(v);press("minute:45");
      if(!ids.has("minute"))press("back");
      if(ids.has("quick")){press("quick");draw(v);press("dismiss")}
    }
  }
  s.close();
}
function gregorian(open){
  const c=open();
  c.view({width:720,height:556});
  for(let year=2000;year<2400;year++){
    for(let m=0;m<12;m++){
      const first=Date.UTC(year,m,1);
      const monday=m%2===1;
      c.configure({monday});
      c.replace({today:iso(first)});
      const state=c.frame(0,true);
      const cells=state.frame.targets.filter(t=>t.field==="day");
      assert.equal(cells.length,42);
      const offset=(new Date(first).getUTCDay()+(monday?6:0))%7;
      for(let i=0;i<42;i++){
        assert.equal(cells[i].id,"day:"+iso(first+(i-offset)*86400000));
        days++;
      }
    }
  }
  for(const date of ["0001-01-01","9999-12-31"]){
    c.replace({today:date});
    const {frame}=c.frame(0,true);
    for(const t of frame.targets.filter(t=>t.field==="day"))assert.match(t.id,/^day:\d{4}-\d\d-\d\d$/);
  }
  c.close();
}
async function main(){
  const {createSolstice:open}=await import(pathToFileURL(resolve(output,"Solstice.mjs")).href);
  assert.throws(()=>open({today:"2027-02-29"}));
  const a=open({today:"2028-02-29"}),b=open({today:"2028-02-29"});
  const view={width:669,height:883,hinge:{x:0,y:411,w:669,h:12}};
  for(const p of [a,b]){p.view(view);verify(view,p.frame())}
  a.send("press","week");a.send("press","apply");
  assert.equal(a.snapshot().value.start,"2028-03-06");
  assert.equal(b.snapshot().value.start,"");
  assert.throws(()=>a.replace({today:"9999-12-32"}));
  assert.equal(a.snapshot().value.end,"2028-03-12");
  a.close();a.close();assert.throws(()=>a.snapshot());
  assert.equal(b.send("press","today").action,"preset");b.close();
  sweep(open);
  gregorian(open);
  console.log(layouts,"layouts,",targets,"targets,",days,"Gregorian cells and independent handles passed");
}
main().catch(e=>{console.error(e);process.exitCode=1});
