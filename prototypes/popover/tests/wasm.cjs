// Exercise the real bridge, import-free Wasm module and independently owned panels.
const assert=require("node:assert/strict");
const {readFileSync,writeFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {runInThisContext}=require("node:vm");
const out=resolve(__dirname,"../../../build/popover");
const wasm=readFileSync(resolve(out,"floatpanel.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)),[]);
const open=runInThisContext(readFileSync(resolve(__dirname,"../web/bridge.js"),"utf8")+";panelEngine")(wasm);
const a=open(), b=open(), phone={width:390,height:720,compact:true};
assert.deepEqual(a.preset(0),{material:0,tint:.05,blur:1.5});
assert.equal(a.stop(1).title,"North Light");
assert.match(a.literal(),/presentation: .Auto, side: .Auto/);
assert.equal(a.pick(-1),false);
assert.equal(a.pick(3),false);
assert.equal(a.show(6),false);
assert.throws(()=>a.input("bad",20,2),/phase/);
const first=a.guide(phone);
assert.equal(first.drawer,true);
assert.equal(first.detent,2);
assert.equal(first.active,1);
a.save(); a.next(); a.details();
const second=a.guide(phone,{},1000);
assert.equal(second.detent,3);
assert.equal(second.saved,2);
assert.equal(second.active,2);
assert.equal(second.rows.h>=44,true);
assert.deepEqual(b.guide(phone),first);
a.input("down",370,0); a.input("move",449,110);
const drag=a.guide(phone,{},16);
assert.equal(drag.dragging,true);
assert.equal(drag.body.y,second.body.y+79);
a.input("cancel",449,112);
assert.equal(a.guide(phone,{},1000).body.y,second.body.y);
a.input("down",410,201); a.input("move",581,250); a.input("up",590,268);
assert.equal(a.guide(phone,{},1000).detent,1);
a.step(true);
assert.equal(a.guide(phone,{},1000).detent,2);
a.input("down",546,320); a.input("up",688,402);
assert.equal(a.guide(phone,{},1000).opacity,0);
assert.equal(a.guide(phone,{},1000).moving,false);
a.pick(0); a.input("cancel",NaN,NaN);
assert.equal(a.guide(phone,{},1000).active,0);
a.configure({mode:1,side:4,...a.preset(1),liquid:.425,blur:7.5,arrow:9,drawerWidth:353});
assert.match(a.literal(),/drawer_width: 353.0/);
writeFileSync(resolve(out,"copied-style.txt"),a.literal());
assert.equal(a.glass(.1,false,false)[3],0);
assert.equal(a.glass(.9,true,false)[3],1);
assert.equal(a.glass(.9,true,true)[7],1);
a.close(); a.close();
assert.throws(()=>a.guide(phone),/closed/);
assert.deepEqual(b.guide(phone),first);

let measured=0, drawers=0;
const directions=new Set();
for(const width of [180,240,320,382,402,594,669,750,867,1220]) {
  for(const height of [155,224,304,408,611,724,835,1050]) {
    for(const mode of [0,1,2]) for(const side of [0,1,2,3,4]) {
      for(const d of [1,2,3]) for(const t of [0,.5,1]) {
        b.configure({mode,side,width:240+t*200,radius:t*48,inset:t*34,arrow:4+18*t});
        b.show(d);
        const v={width,height,compact:Math.min(width,height)<600,reduced:true};
        for(const [x,y] of [[0,0],[width/2,height/2],[width,height],[0,height],[width,0],[width*.33,height*.25]]) {
          const f=b.frame(v,{x,y,w:20,h:20},[90,147,315]);
          const r=f.body;
          assert.ok(r.x>=0 && r.y>=0 && r.x+r.w<=width+.01 && r.y+r.h<=height+.01);
          assert.ok(r.w>=44 && r.h>=44 && f.radius*2<=Math.min(r.w,r.h)+.01);
          assert.ok(!f.moving && !f.held && f.opacity===1);
          assert.equal(f.detent,d);
          if(mode===2 || (mode===0 && v.compact)) assert.ok(f.drawer);
          if(f.drawer) { drawers++; assert.equal(f.arrow,0); assert.ok(Math.abs(r.y+r.h-f.bottom)<.01) }
          else {
            directions.add(f.side);
            const edge=(f.side<=2?r.w:r.h)/2;
            assert.ok(Math.abs(f.offset)+f.radius+f.arrow*1.5<=edge+.01);
            const ax=Math.min(x,width-20),ay=Math.min(y,height-20);
            const gap=[0,r.y-ay-20,ay-r.y-r.h,r.x-ax-20,ax-r.x-r.w][f.side];
            assert.ok(Math.abs(gap-f.arrow-5)<.01);
          }
          measured++;
        }
      }
    }
  }
}
assert.deepEqual([...directions].sort(),[1,2,3,4]);
b.configure({radius:Infinity,refraction:NaN,arrow:-5});
const empty=b.frame({width:NaN,height:42},{x:0,y:0});
assert.equal(empty.opacity,0);
b.close();
console.log(`Passed ${measured.toLocaleString("en-US")} Wasm geometry cases, ${drawers} drawers and all four pointer directions`);
