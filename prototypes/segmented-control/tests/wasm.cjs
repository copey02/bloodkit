// No DOM or package install. Run against exactly the module embedded in the preview.
const fs=require("node:fs"),path=require("node:path"),assert=require("node:assert/strict");
const here=path.join(__dirname,"..");
const wasm=fs.readFileSync(path.join(here,"../../build/segmented-control/prism.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)),[]);
const create=Function(fs.readFileSync(path.join(here,"web/bridge.js"),"utf8")+"\nreturn prismEngine")()(wasm);
const items=Array.from({length:8},(_,i)=>({
  label:"Inboîte "+i,symbol:"photo",count:[0,2,99,345][i%4],disabled:i%3===1
}));
const a=create(items.slice(0,3),1),b=create(items.slice(0,3),2);
for(const model of [a,b]) model.view({width:650,height:400});
assert.equal(a.frame().choice,0);
assert.equal(b.frame().choice,2);
assert.throws(()=>a.items([null]));
assert.throws(()=>a.items([{label:"x",count:-1}]));
assert.throws(()=>a.send("other"));
assert.throws(()=>a.send("select",{index:-1}));
assert.throws(()=>a.cell(3));
assert.equal(a.send("next"),2);
assert.equal(a.send("first"),0);
assert.equal(a.send("select",{index:1}),null);
assert.equal(b.frame().revision,0);
assert.equal(b.send("next"),0);
const {slot,pad}=a.frame().layout.rail;
const point=i=>({x:pad+slot*(i+.5),y:25,touch:true});
a.send("down",point(0));
a.send("move",point(.8));
const f=a.frame(16);
assert(f.held && f.lens.width>slot && Math.abs(f.lens.cx-point(.8).x)<.01);
assert.equal(f.preview,0);
assert.equal(a.send("up",point(1)),null);
a.send("down",point(0));a.send("move",point(2));
assert.equal(a.frame(16).preview,2);
assert.equal(a.send("up",point(2)),2);
assert.equal(a.frame(5,true).gain,0);
assert.equal(a.frame().revision,3);
const long="案内".repeat(1050);
a.items([{label:long,count:701}]);
assert.equal(a.cell(0).accessible,long+", 701");
assert.equal(a.cell(0).badge,"99+");
a.items([{label:"locked",disabled:true}]);
assert.equal(a.frame().active,false);
for(const key of ["last","first","next","previous"]) assert.equal(a.send(key),null);
a.items([]);
assert.equal(a.frame().layout.body.w,0);
a.close(); a.close();
assert.throws(()=>a.frame());
assert.equal(b.send("previous"),2);
let layouts=0,targets=0;
const eq=(x,y)=>assert(Math.abs(x-y)<.002,x+" ≠ "+y);
for(let n=1;n<=items.length;n++) {
  b.items(items.slice(0,n),0);
  for(const mode of [0,1,2]) for(const padding of [2,5,10]) for(const width of [0,10,950]) {
    b.configure({mode,padding,width,elasticity:1,refraction:1});
    for(const scale of [.9,1,1.55,3]) for(const w of [150,238,320,375,390,440,665,768,852,1024,1280,1760]) {
      for(const hinge of [{},{x:w/2-6,w:12,h:640},{y:257,w,h:12}]) {
        b.view({width:w,height:640,scale,hinge,touch:w<1000},84*scale);
        const {layout:{body,rail:r},lens}=b.frame(16,true);
        layouts++;
        assert(Number.isFinite(body.w));
        if(!body.w) { assert.equal(lens.width,0);continue }
        assert(body.x>=0 && body.y>=0 && body.x+body.w<=(hinge.x||w) && body.y+body.h<=(hinge.y||640));
        eq(lens.cx,r.pad+r.slot/2);
        let left=0;
        for(let i=0;i<n;i++) {
          const {hit,ink,badge,accessible}=b.cell(i,60*scale);
          targets++;
          eq(left,hit.x);left+=hit.w;
          assert(hit.w>=43.999 && hit.h>=44);
          assert(accessible.startsWith(items[i].label));
          if(r.label) assert(ink.text_x>=hit.x && ink.text_x+ink.text_width<=left);
          if(r.icon) assert(ink.icon_x-r.icon/2>=hit.x && ink.icon_x+r.icon/2<=left);
          if(ink.badge.w) {
            assert(badge && ink.badge.x+ink.badge.w<=left && ink.badge.y>=0);
            if(r.stacked) assert(ink.badge.y+ink.badge.h<ink.text_y);
            else if(r.label) assert(ink.text_x+ink.text_width<ink.badge.x);
          }
        }
        eq(left,body.w);
      }
    }
  }
}
for(const luma of [-1,0,.46,.5,.98]) for(const dark of [false,true]) for(const opaque of [false,true]) {
  const g=b.finish(luma,dark,opaque,.7);
  assert.notEqual(g.track.dark_ink,g.thumb.dark_ink);
  if(opaque) assert(g.track.amount===1 && g.thumb.amount===1 && g.thumb.refraction===0);
}
b.configure({response:180,padding:6,refraction:.721});
assert(b.literal().includes("refraction: 0.721"));
if(process.argv[2]) fs.writeFileSync(process.argv[2],b.literal());
b.close();
console.log("Wasm passed",layouts,"layouts and",targets,"targets, gesture, accessibility and lifetime checks");
