// Exercise the packaged, import-free module. No browser or npm install needed.
const assert=require("node:assert/strict");
const fs=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/glass-table");
const mod=new WebAssembly.Module(fs.readFileSync(resolve(out,"cairn.wasm")));
assert.deepEqual(WebAssembly.Module.imports(mod),[]);

let layouts=0,targets=0;
const right=b=>b.x+b.w,bottom=b=>b.y+b.h;
const overlaps=(a,b)=>a.x+.01<right(b)&&b.x+.01<right(a)&&a.y+.01<bottom(b)&&b.y+.01<bottom(a);
function verify(view,f,n){
  const ids=new Set();
  const has=id=>ids.has(id);
  const fail=(...more)=>assert.fail(JSON.stringify([view,...more]));
  if(!f.targets.length||f.offset<0||f.offset>f.extent-view.height+.01)fail(f.header,f.offset,f.extent);
  const {area,header,batch}=f;
  for(let i=0;i<f.targets.length;i++){
    const {id,box:b,label,index}=f.targets[i];
    if(!label||has(id)||!(b.w>=43.99&&b.h>=43.99&&b.x>=area.x-.01&&b.y>=area.y-.01&&
      right(b)<=right(area)+.01&&bottom(b)<=bottom(area)+.01))fail(id,b,area);
    if(view.hinge&&overlaps(b,view.hinge))fail(id,b);
    if(index>0){
      const content=f.targets[i].bounds;
      if(b.y<bottom(header)-.01||(batch.h&&bottom(b)>batch.y+.01))fail(id,b,header,batch);
      if(b.x<content.x-.01||b.y<content.y-.01||right(b)>right(content)+.01||bottom(b)>bottom(content)+.01)
        fail(id,b,content);
      if(b.y<f.viewport.y-.01||bottom(b)>bottom(f.viewport)+.01)fail(id,b,f.viewport);
    }
    for(let j=0;j<i;j++)if(overlaps(b,f.targets[j].box))fail(id,b,f.targets[j]);
    ids.add(id);targets++;
  }
  if(!has("style")||!has("saved")||(f.total&&!has("all")))fail([...ids]);
  for(let i=0;i<n;i++)if(!has("sort:"+i))fail([...ids]);
  if(f.count&&(!has("copy")||!has("save")||!has("clear")))fail([...ids]);
  for(const target of f.lenses)if(!(target.radius>0&&target.radius<=Math.min(target.box.w,target.box.h)*.5+.01))fail(target);
  layouts++;
}
function model(n,count){
  const columns=Array.from({length:n},(_,i)=>({label:"Column "+i,short:"C"+i,numeric:i>0}));
  const rows=Array.from({length:count},(_,j)=>({id:"id:"+j,cells:columns.map((c,k)=>
    ({text:k?"Cell "+j:"Very long display name "+j,number:count-j}))}));
  return {title:"Catalog",columns,rows};
}
(async()=>{
  const {createCairn}=await import(pathToFileURL(resolve(out,"Cairn.mjs")));
  const t=createCairn(),q=createCairn();
  const press=(id,e={})=>{const result=t.send("press",id,e);assert(result.handled,id);return result};
  const key=(key,extra={})=>t.send("key","",{key,...extra});
  const view={width:860,height:630};
  t.view(view);q.view(view);
  const source=t.snapshot();
  assert.equal(source.visible.length,16);
  press("row:blue");press("row:moss",{command:true});press("check:wire");
  press("sort:2");assert.equal(t.snapshot().visible[0],"fern");
  press("sort:2");assert.equal(t.snapshot().visible[0],"ice");
  press("sort:2");assert.deepEqual(t.snapshot().visible,source.visible);
  assert.deepEqual(t.snapshot().selected,["blue","moss","wire"]);
  press("filter:3");assert.equal(t.frame(0,true).frame.hidden,3);
  assert(press("copy").text.includes("Blue Lake\tModerate\t7.1 km"));
  press("save");assert(t.snapshot().saved.includes("wire"));
  press("undo");assert.deepEqual(t.snapshot().saved,source.saved);
  press("filter:0");
  assert.deepEqual(q.snapshot(),source);
  q.close();q.close();assert.throws(()=>q.frame());
  key("end");assert.equal(t.frame().frame.cursor,"rainbow");
  key("up",{shift:true});assert.deepEqual(t.snapshot().selected,["spire","rainbow"]);
  key("escape");key("home");t.frame();
  for(const compact of [false,true]){
    t.configure({compact});
    for(const count of [0,1,16]){
      if(count===1)press("row:wire");
      if(count===16)key("a",{command:true});
      for(const scale of [1,1.16,1.4,1.55]){
        const dimensions=[];
        for(const width of [280,304,320,344,375,390,428,480,540,600,639,640,650,669,720,815,951,1024,1232,1620]){
          for(const height of [216,263,321,322,369,455,556,669,844,951])dimensions.push({width,height});
        }
        dimensions.push({width:951,height:669,hinge:{x:470,y:0,w:11,h:669}},
          {width:669,height:951,hinge:{x:0,y:470,w:669,h:11}});
        for(const size of dimensions){
          for(const offset of [0,38.5,131.25,100000]){
            const view={...size,offset,scale,touch:size.width<800};
            t.view(view);
            verify(view,t.frame(17,true).frame,4);
          }
        }
      }
    }
    press("clear");
  }
  t.close();
  for(let n=1;n<=5;n++){
    const host=createCairn(model(n,12));
    for(const width of [280,360,640,1280]){
      for(const height of [225,330,760]){
        for(const scale of [1,1.55]){
          const view={width,height,scale};
          host.view(view);
          verify(view,host.frame().frame,n);
        }
      }
    }
    host.close();
  }
  const custom=model(3,10000);
  const external=createCairn(custom);
  external.view(view);
  let f=external.frame().frame;
  assert(f.rows.length<200&&f.total===10000);
  external.send("press","sort:1");
  external.send("key","",{key:"end"});
  f=external.frame(16,true).frame;
  assert(f.offset>600000&&f.targets.some(a=>a.id==="row:id:0"));
  external.send("press","check:id:0");
  external.update(model(3,10));
  assert.deepEqual(external.snapshot().selected,["id:0"]);
  assert.throws(()=>external.update({...custom,rows:[custom.rows[0],custom.rows[0]]}));
  assert.throws(()=>external.view({width:0,height:310}));
  external.close();
  assert.throws(()=>createCairn(model(6,1)));
  console.log(layouts+" layouts, "+targets+" targets and the 10,000-row host passed");
})().catch(error=>{console.error(error);process.exitCode=1});
