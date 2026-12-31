// Exercise the actual import-free Wasm and the same JS bridge as both pages.
const assert = require("node:assert/strict");
const {readFileSync, writeFileSync} = require("node:fs");
const {resolve} = require("node:path");
const {runInThisContext} = require("node:vm");
const folder = resolve(__dirname, "../../../build/tab-bar");
const bytes = readFileSync(resolve(folder,"tabbar.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const source = readFileSync(resolve(__dirname,"../web/bridge.js"),"utf8");
const open = runInThisContext(source+"\n;tabBarEngine")(bytes);
const v={width:390,height:714};
const a=open(4,0,{tour:true}), b=open(3,1);
assert.equal(a.literal().includes("tint: 0.05, blur: 1.5"),true);
assert.deepEqual(a.preset(2),{material:2,tint:.28,blur:4});
assert.throws(()=>open(-1),/count/);
const base=a.frame(v);
assert.equal(base.active,0);
assert.equal(a.select(4),false);
assert.equal(a.select(-1),false);
assert.equal(a.select(1.5),false);
const x=base.items[1].x, y=base.plate.y;
assert.equal(a.input("down",x,y,30),false);
assert.equal(a.frame(v,40).highlight,1);
assert.equal(a.frame(v).active,0);
a.input("move",x+80,y,100);
const drag=a.frame(v,16);
assert.ok(drag.held && drag.scrubbing && drag.lift>0 && drag.highlight===2);
assert.equal(drag.lens.x,x+80);
assert.deepEqual(drag.crop,base.crop);
assert.equal(a.input("up",x+80,y,135),true);
assert.ok(a.frame(v,1).moving);
const end=a.frame(v,1000);
assert.equal(end.active,2);
assert.equal(end.moving,false);
assert.notDeepEqual(end.crop,base.crop);
assert.equal(end.lens.x,base.items[2].x);
assert.equal(b.frame(v).active,1);
assert.ok(b.select(2));
assert.deepEqual(b.frame(v,1000).crop,base.crop,"custom tabs must leave the backdrop alone");
assert.equal(a.arrow(true),true);
assert.equal(a.frame(v,1000).active,3);
assert.ok(a.arrow(true));
assert.equal(a.frame(v,1000).active,0);
assert.throws(()=>a.input("leave",0,0,0),/phase/);
a.input("down",x,y,150);
a.input("move",NaN,y,220);
assert.equal(a.frame(v,1000).held,false);
a.configure({...a.preset(1),layout:2,edge:1,liquid:.425,blur:7.5});
writeFileSync(resolve(folder,"copied-style.txt"),a.literal());
assert.match(a.literal(),/layout: \.Split, edge: \.Top/);
assert.equal(a.frame(v).plate.y,56);
assert.equal(a.glass(.85,true,false).plate[3],1);
assert.equal(a.glass(.04,false,false).plate[3],0);
assert.equal(a.glass(.04,false,true).lens[7],1);
a.close(); a.close(); b.close();
assert.throws(()=>a.frame(v),/closed/);
assert.throws(()=>a.select(0),/closed/);
assert.throws(()=>a.literal(),/closed/);

let bounds=0;
const eps=.001;
const inside=(box,w,h)=>{
  assert.ok(box.x-box.w/2>=-eps && box.y-box.h/2>=-eps);
  assert.ok(box.x+box.w/2<=w+eps && box.y+box.h/2<=h+eps);
  bounds++;
};
for (const n of [0,1,2,3,4,5,6]) {
  const api=open(n,n? n-1:0);
  for (const width of [0,120,176,180,212,220,264,280,320,350,375,390,402,466,678,740,874,951,1300])
    for (const height of [30,44,62,320,715])
      for (const scale of [.85,1,1.65])
        for (const rtl of [false,true])
          for (const layout of [0,1,2])
            for (const edge of [0,1]) {
              api.configure({layout,edge,width:layout===1?210:440,inset:edge?0:94});
              const f=api.frame({width,height,rtl,scale,reduced:true});
              assert.equal(f.items.length,width>=n*44 && height>=44 ? n : 0);
              if (!f.items.length) continue;
              inside(f.plate,width,height);
              if (f.detached.w) inside(f.detached,width,height);
              inside(f.lens,width,height);
              assert.equal(f.lens.x,f.items[f.active].x);
              assert.ok(f.lens.w>0 && f.lens.h>0);
              f.items.forEach((item,i)=>{
                const hit=item.hit;
                inside(hit,width,height);
                assert.ok(hit.w>=44-eps && hit.h>=44-eps);
                if(i) {
                  const a=f.items[i-1].hit;
                  const distance=rtl?a.x-hit.x:hit.x-a.x;
                  assert.ok(distance+eps>=(a.w+hit.w)/2,"overlap");
                }
              });
            }
  api.close();
}
console.log("Wasm passed isolation, gestures, literal round trip and",bounds,"geometry checks");
