// Exercise the actual packaged engine with independent geometry and contrast checks.
const {readFileSync}=require("node:fs");
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const output=resolve(__dirname,"../../../build/glass-color-picker");
const binary=new WebAssembly.Module(readFileSync(resolve(output,"opal.wasm")));
assert.deepEqual(WebAssembly.Module.imports(binary),[]);
const right=b=>b.x+b.w,bottom=b=>b.y+b.h;
function overlap(a,b){
  return a.x+.01<right(b)&&b.x+.01<right(a)&&a.y+.01<bottom(b)&&b.y+.01<bottom(a);
}
let layouts=0,targets=0,colors=0;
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
  if(!ids.has("value")||!ids.has("format"))fail("missing editor");
  if(!view.keyboard){
    for(const id of ["style","spectrum","sliders","swatches","save","undo","white","black"])if(!ids.has(id))fail(id);
    const required={
      spectrum:["saturation","brightness","hue","alpha"],
      swatches:["swatch-0"],
      sliders:["red","green","blue","alpha"]
    };
    for(const id of required[s.model.mode])if(!ids.has(id))fail(id);
  }
  if(state.ramps.length>64)fail("overflow");
  for(const l of [...f.lenses,...state.ramps]){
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
  const control=open();
  const widths=[256,270,284,290,300,320,344,359,375,390,402,414,428,466,480,514,522,568,610,669,730,800,951,1024,1210,1640];
  const heights=[374,375,380,394,416,444,445,465,490,516,556,638,678,760,844,915,1024];
  const views=[];
  for(const width of widths)for(const height of heights)views.push({width,height});
  for(const width of widths.filter(w=>w>=522))for(const height of [236,260,284,312,345,368])views.push({width,height});
  for(const height of [64,120,144,167,191,229,253,372])for(const width of [208,256,300,390,402,466])
    views.push({width,height,keyboard:true});
  for(const width of [620,669,720,780,951,1024,1440])for(const height of [394,560,669,850,951,1130]){
    const mid=width/2;
    views.push({width,height,hinge:{x:mid-9,y:0,w:18,h:height}});
    if(height>=510)views.push({width,height,hinge:{x:0,y:height/2-8,w:width,h:16}});
    views.push({width,height,hinge:{x:width*.32,y:0,w:24,h:height}});
  }
  for(const mode of ["spectrum","sliders","swatches"])for(const width of [284,392,480]){
    control.replace({mode,swatches:Array.from({length:60},(_,i)=>i),rgb:mode==="sliders"});
    control.configure({width});
    for(const scale of [1,1.4,1.8,2.6])for(const v of views){
      const view={...v,scale,touch:scale>1,opaque:scale>1.5};
      control.view(view);
      verify(view,control.frame(0,true));
    }
  }
  control.close();
}
function compare(open){
  const control=open({rgba:0});
  const linear=v=>v<=.04045?v/12.92:((v+.055)/1.055)**2.4;
  for(let i=0;i<8192;i++){
    const rgba=i<256?((i*0x010101)*256+255)>>>0:Math.imul(0x9e3779b1,i)>>>0;
    control.replace({rgba});
    const state=control.snapshot(),alpha=(rgba&255)/255;
    assert.equal(state.model.rgba,rgba);
    for(const dark of [true,false]){
      const [r,g,b]=[rgba>>>24,rgba>>>16&255,rgba>>>8&255].map(c=>linear(Math.round(c*alpha+(1-alpha)*(dark?0:255))/255));
      const y=.2126*r+.7152*g+.0722*b;
      const ratio=dark?(y+.05)/.05:1.05/(y+.05);
      const badge=dark?state.dark:state.light;
      assert(Math.abs(badge.ratio-ratio)<1e-8);
      assert.equal(badge.grade,ratio>=7?"AAA":ratio>=4.5?"AA":ratio>=3?"Large":"Low");
      colors++;
    }
  }
  control.close();
}
async function main(){
  const {createOpal:open}=await import(pathToFileURL(resolve(output,"Opal.mjs")).href);
  const a=open(),b=open({rgba:0xffffffff});
  a.view({width:400,height:580});a.frame();
  assert.equal(a.send("edit","#ff000080").action,"input");
  assert.equal(a.send("finish").action,"color");
  assert.equal(a.snapshot().model.rgba,0xff000080);
  assert.equal(b.snapshot().css,"#FFFFFF");
  assert.throws(()=>a.replace({swatches:[1,1]}));
  assert.throws(()=>a.replace({rgba:-1}));
  assert.equal(a.snapshot().css,"#FF000080");
  a.close();a.close();assert.throws(()=>a.snapshot());b.close();
  sweep(open);compare(open);
  console.log(layouts,"layouts,",targets,"targets,",colors,"contrast checks and independent handles passed");
}
main().catch(e=>{console.error(e);process.exitCode=1});
