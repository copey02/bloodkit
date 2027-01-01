// Check the very same Wasm and track embedded in both offline pages.
const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const here=path.join(__dirname,"..");
const bytes=fs.readFileSync(path.join(here,"../../build/media-transport/cadence.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.join(here,"web/bridge.js"),"utf8")+"\nreturn transportEngine")()(bytes);
const track=require("../art/Pacific.json");
const a=create(track,32),b=create({...track,duration:4127,second:"",title:"調整".repeat(2200)});
const view={width:728,height:520};
for(const m of [a,b])m.view(view);
assert.equal(a.frame().chapter,"Coast Road");
assert.equal(b.frame().duration,"1:08:47");
assert.equal(b.frame().title.length,4400);
assert.equal(a.send("press","play").playing,true);
assert.equal(a.send("down","time",.65).playing,false);
assert.equal(a.frame().chapter,"Headlights");
assert.equal(a.report(0,45).time,32);
assert.equal(a.send("move","time",.9).time,32);
assert.equal(a.send("cancel").playing,true);
assert.equal(a.send("press","b").time,32);
assert.equal(a.report(0,16,true).playing,true);
assert.equal(a.report(1,50).time,50);
assert.equal(a.send("down","time",.4).playing,false);
assert.equal(a.send("up","time",.5).time,48);
assert.equal(a.send("press","play").playing,false);
assert.equal(b.send("press","b").source_b,false);
assert.equal(b.frame().fraction,0);
assert.deepEqual(a.send("key","mute").volume,0);
assert.equal(a.send("key","mute").volume,.65);
assert.throws(()=>a.send("down","play"));
assert.throws(()=>a.send("bad"));
assert.throws(()=>create(null));
for(const level of [-2,0,.5,1,2,NaN,Infinity]) {
 const d=a.configure({blur:level,tint:level,width:level,refraction:level,accent:0xdeadbeef});
 assert(d.style.width>=254 && d.style.width<=1200);
 assert(d.style.tint>=0 && d.style.tint<=1 && d.style.refraction<=1);
 assert.equal(d.style.accent,0xadbeef);
}
const m=create(track);
function inside(r,b) {
 return b.x>=r.x-.002&&b.y>=r.y-.002&&b.x+b.w<=r.x+r.w+.002&&b.y+b.h<=r.y+r.h+.002;
}
function overlap(a,b) {
 return a.x+.002<b.x+b.w && b.x+.002<a.x+a.w && a.y+.002<b.y+b.h && b.y+.002<a.y+a.h;
}
let layouts=0,targets=0,tips=0;
const widths=[80,260,262,270,279,288,296,300,310,320,344,360,375,390,402,420,440,480,510,527,554,590,604,635,694,744,785,833,852,940,1024,1216,1366,2400];
for(const width of widths)for(const height of [118,206,240,312,360,390,520,682,864,1090])
for(const scale of [.75,1,1.21,1.5,3,NaN])for(const touch of [true,false])for(const fold of [0,1,2]){
 const hinge=[{}, {x:width/2-6,y:0,w:12,h:height}, {x:0,y:height/2-6,w:width,h:12}][fold];
 const context={width,height,scale,touch,hinge};
 m.view(context);
 for(const expanded of [false,true]){
   let f=m.frame(0,true);
   if(f.expanded!==expanded){m.send("key","volume");f=m.frame(0,true)}
   layouts++;
   const l=f.layout;
   if(!l.bar.w){
     assert(!f.targets.length);
     assert(l.lane.w<244||l.lane.h<184);
     continue;
   }
   const detail=()=>JSON.stringify({context,expanded,l});
   if(!inside(l.lane,l.bar)||fold&&overlap(l.bar,hinge))throw Error(detail());
   if(f.targets.length!==(expanded?8:7))throw Error(detail());
   for(const [i,t] of f.targets.entries()){
     targets++;
     if(t.box.w<43.999||t.box.h<43.999||!inside(l.lane,t.box))throw Error(t.id+detail());
     if(fold&&overlap(t.box,hinge))throw Error(detail());
     for(const next of f.targets.slice(i+1))if(overlap(t.box,next.box))throw Error(t.id+" "+next.id+detail());
   }
   if(touch&&expanded){
     m.send("down","time",0);
     for(const n of [0,.5,1]){
       m.send("move","time",n);
       const scrub=m.frame(0,true),tip=scrub.tip;
       assert(!scrub.targets.some(t=>t.id==="a"||t.id==="b"));
       if(!inside(l.lane,tip)||overlap(tip,l.bar))throw Error(JSON.stringify(tip)+detail());
       tips++;
     }
     m.send("cancel");
   }
 }
}
for(const width of [NaN,Infinity,-1,0]){m.view({...view,width});assert.equal(m.frame().targets.length,0)}
for(const x of [a,b,m]){x.close();x.close();assert.throws(()=>x.frame());assert.throws(()=>x.send("cancel"))}
for(let i=0;i<150;i++){const x=create(track);x.view(view);assert.equal(x.frame().targets.length,7);x.close()}
console.log("Passed",layouts,"layouts,",targets,"targets,",tips,"timecode placements and 150 remounts");
