// Exercise the self-contained module that ships inside both previews.
const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const {pathToFileURL}=require("node:url");
const out=path.resolve(__dirname,"../../../build/glass-media-transport");
const track=require("../../media-transport/art/Pacific.json");
const bytes=fs.readFileSync(path.join(out,"mini.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
for(const name of ["Mini.html","Inline.html"]){
  const html=fs.readFileSync(path.join(out,name),"utf8");
  assert(html.includes(bytes.toString("base64")));
  assert(!html.match(/(href|src)="https?:/));
}
let frames=0,targets=0;
const right=b=>b.x+b.w,bottom=b=>b.y+b.h;
const inside=(r,a)=>r.x>=a.x-.01&&r.y>=a.y-.01&&right(r)<=right(a)+.01&&bottom(r)<=bottom(a)+.01;
const crosses=(r,a)=>r.x<right(a)-.01&&a.x<right(r)-.01&&r.y<bottom(a)-.01&&a.y<bottom(r)-.01;
function check(f,view){
  const l=f.layout,{lane,bar}=l;
  frames++;
  if(!bar.w){assert.equal(f.targets.length,0);return}
  assert(inside(bar,lane)&&inside(lane,{x:0,y:0,w:view.width,h:view.height}));
  if(view.hinge)assert(!crosses(bar,view.hinge));
  assert(l.progress>=0&&l.progress<=1&&l.radius<=bar.h/2);
  assert(inside(l.cover,bar)&&inside(l.info,bar));
  const ids=new Set();
  for(const t of f.targets){
    targets++;
    const b=t.box;
    assert(t.label&&!ids.has(t.id)&&b.w>=43.99&&b.h>=43.99&&inside(b,bar),JSON.stringify({t,bar,view}));
    for(const other of f.targets){
      if(ids.has(other.id)&&crosses(b,other.box))assert.fail(JSON.stringify({t,other,bar,view,progress:l.progress}));
    }
    ids.add(t.id);
  }
  if(l.progress===1){
    assert(ids.has("time")&&ids.has("play")&&ids.has("expand"));
    assert(f.heights.length>45&&f.heights.every(n=>n>=0&&n<=l.wave.h+.1));
    if(f.choosing)assert(f.targets.filter(t=>t.id.endsWith("×")).length===6);
    else assert(ids.has("speed")&&ids.has("gain"));
  }
}
(async()=>{
  const {createMini}=await import(pathToFileURL(path.join(out,"CadenceMini.mjs")));
  const m=createMini(track,32),n=createMini({...track,title:"調整".repeat(2200),second:""});
  const v={width:725,height:510};
  m.view(v);n.view(v);
  assert.equal(n.frame().title.length,4400);
  assert.equal(m.send("press","play").playing,true);
  m.send("key","expand");
  assert.equal(m.frame().expanded,true);
  for(const rate of [.5,.75,1,1.25,1.5,2]){
    m.send("press","speed");const f=m.frame();
    assert(f.choosing&&f.targets.some(t=>t.id===rate+"×"));
    const next=m.send("press",rate+"×");
    assert.equal(next.rate,rate);assert(next.playing&&next.seek===0&&next.time===32);
  }
  m.send("down","time",.25);m.send("move","time",.8);assert(m.frame().scrubbing);
  assert.equal(m.report(0,70).time,32);
  assert.equal(m.send("up","time",.5).time,48);
  assert.equal(m.send("press","b").time,48);assert.equal(m.report(1,8,true).time,48);
  assert.equal(n.frame().expanded,false);
  m.pull(0,12,1);m.pull(1,88,1.4);
  assert(m.frame().layout.progress<1);
  m.view({...v,height:478});m.pull(2,250,1.5);
  assert.equal(m.frame(500).layout.progress,1);
  assert.throws(()=>m.send("down","play"));
  n.close();n.close();assert.throws(()=>n.frame());
  m.close();
  for(const source of [track,{...track,second:"",duration:7392,chapters:[],peaks:[]}]){
    const p=createMini(source);
    for(const width of [242,280,294,300,320,355,375,390,412,468,518,620,741,800,936,1230]){
      for(const height of [104,230,232,245,265,282,315,412,520,670,888]){
        const folds=[null];
        if(width>500)folds.push({x:width*.54-6,y:0,w:12,h:height});
        if(height>490)folds.push({x:0,y:height*.47-6,w:width,h:12});
        for(const hinge of folds)for(const scale of [1,1.48])for(const wide of [280,468,952]){
          const view={width,height,scale,hinge:hinge||undefined};
          p.configure({width:wide});p.view(view);
          if(p.frame().choosing)p.send("key","escape");
          if(p.frame().expanded)p.send("key","escape");
          check(p.frame(0,true),view);
          if(!p.frame().layout.available)continue;
          p.send("press","expand");
          for(const dt of [10,15,20,30,40,60,84,320])check(p.frame(dt),view);
          p.send("key","speed");check(p.frame(),view);
          p.send("key","escape");p.send("key","escape");check(p.frame(),view);
        }
      }
    }
    p.close();
  }
  // Stop the header under the pointer at every percentage of its travel.
  // Both tracks must avoid ink and control collisions mid-gesture too.
  for(const source of [track,{...track,second:""}]){
    const p=createMini(source);
    for(const width of [294,320,390,468,728,1200])for(const height of [232,266,294,640]){
      const view={width,height};
      p.view(view);
      const start=p.frame(500);
      const distance=start.layout.travel;
      p.pull(0,24,0);
      for(let i=0;i<=100;i++){
        p.pull(1,24-distance*i/100,(i+1)/40);
        const f=p.frame(16),l=f.layout;
        check(f,view);
        if(l.time_opacity>.1)assert(l.play.y>=l.readout.y+l.readout.h-4);
        if(l.header_opacity>.01)assert(!crosses(l.play,l.sources)||!l.sources.w);
        if(l.footer_opacity>.01)assert(l.gain.y+l.gain.h/2-bottom(l.play)>12);
        if(i>4)assert(Math.abs(l.handle.y-(start.layout.handle.y-distance*i/100))<.01);
      }
      p.pull(3,0,3);
      assert(!p.frame(500).expanded);
    }
    p.close();
  }
  console.log(frames,"Wasm frames and",targets,"non-overlapping hit targets passed");
})().catch(error=>{console.error(error);process.exitCode=1});
