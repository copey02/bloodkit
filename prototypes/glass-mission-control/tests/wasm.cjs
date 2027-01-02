const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const bytes=fs.readFileSync(path.resolve(__dirname,"../../../build/glass-mission-control/chord.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.resolve(__dirname,"../web/bridge.js"),"utf8")+";return chordEngine")()(bytes);
const overlap=(a,b)=>a.x<b.x+b.w-.01&&a.x+a.w>b.x+.01&&a.y<b.y+b.h-.01&&a.y+a.h>b.y+.01;
let count=0,frames=0;
// Every step also checks the frame it leaves behind.
const steps=["","win1","space2","add","add","add","space6","win1","escape","close6","space3","mode1","app3","hide","quit","quit","reopen",
  "app0","mode2","nextapp","win1","mini11","prevapp","mini10","mini15","mode0","space1","theme","clarity"];
const label=t=>t.id||t.kind+":"+t.text;
function check(f,card,view,where){
  const {width,height,hinge}=view,tell=()=>JSON.stringify({width,height,hinge,where});
  for(const t of [...f.targets,...f.lenses,...f.ink,{box:card,id:"card"}]){
    const b=t.box;
    assert(b.x>=-.01&&b.y>=-.01&&b.x+b.w<=width+.01&&b.y+b.h<=height+.01,label(t)+" leaves the view "+JSON.stringify(b)+tell());
    assert(!hinge||!overlap(b,hinge),label(t)+" crosses the hinge "+tell());
  }
  for(const [i,t] of f.targets.entries()){
    assert(t.box.w>=43.99&&t.box.h>=43.99,t.id+" is small "+JSON.stringify(t.box)+tell());
    assert(t.label.trim(),t.id+" has no name");
    for(const u of f.targets.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id+tell());
    count++;
  }
  for(const [i,t] of f.lenses.entries())for(const u of f.lenses.slice(i+1))
    assert(t.kind==="cell"||u.kind==="cell"||!overlap(t.box,u.box),t.id+" glass over "+u.id+tell());
  frames++;
}
const views=[[1280,924],[1024,768],[1440,900],[1920,1080],
  [820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}],[1000,720,{x:488,y:0,w:24,h:720}],[720,1000,{x:0,y:488,w:720,h:24}]]
  .flatMap(([width,height,hinge])=>[false,true].map(touch=>({width,height,hinge,touch})));
for(const width of [199,240,283,307,320,370,390,430,568,617,650,708,768,820,1024,1280])
  for(const height of [320,350,390,448,556,620,638,690,740,844,1024])views.push({width,height,touch:width<900});
for(const view of views){
  const core=create();let now=0;
  for(const id of steps){
    let r;
    try{r=core.step(view,2,id,now+=5)}catch(error){throw new Error("Trapped at "+id+" "+JSON.stringify(view),{cause:error})}
    const {frame:f,card}=r;
    check(f,card,view,id);
  }
  core.close();
}
// Mission Control windows never cover each other, even with all ten in one Space.
for(const view of [{width:1280,height:924},{width:1024,height:768},{width:720,height:640}]){
  const core=create();let f;
  for(const [win,from] of [[5,2],[6,2],[7,3],[8,3],[9,3]]){
    core.step(view,2,"space"+from);core.step(view,2,"win"+win);({frame:f}=core.step(view,2,"space1"));
  }
  core.step(view,2,"space1");({frame:f}=core.step(view,0,"",9,true));
  assert.equal(f.targets.filter(t=>t.id.startsWith("win")).length,10);
  check(f,{x:0,y:0,w:0,h:0},view,"ten");core.close();
}
// A glide must end, and a drag must follow the pointer without leaving the view.
{
  const view={width:1280,height:924},core=create();let r=core.step(view,2,"",0);
  const mid=id=>{const b=r.frame.targets.find(t=>t.id===id).box;return [b.x+b.w/2,b.y+b.h/2]};
  const from=mid("win2"),to=mid("space3");
  core.step(view,5,from.join(" "),1);r=core.step(view,6,to.join(" "),1.02);
  assert(r.frame.dragging);check(r.frame,r.card,view,"drag");
  r=core.step(view,6,"1279 923",1.03);check(r.frame,r.card,view,"corner");
  core.step(view,6,to.join(" "),1.04);r=core.step(view,7,to.join(" "),1.05);
  assert.equal(r.status,"Moved Field Notes to Studio");
  assert(!r.frame.targets.some(t=>t.id==="win2"));
  for(let i=1;i<300&&r.frame.moving;i++){r=core.step(view,0,"",1.05+i/60);check(r.frame,r.card,view,"glide")}
  assert(!r.frame.moving);core.close();
}
console.log(count,"Wasm targets and",frames,"frames checked, zero imports");
