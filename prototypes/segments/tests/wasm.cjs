const assert = require("node:assert/strict");
const {readFileSync} = require("node:fs");
const {resolve} = require("node:path");
const {runInThisContext} = require("node:vm");

const read = file => readFileSync(resolve(__dirname,file));
const source = read("../web/bridge.js").toString();
const wasm = read("../../../build/segments/segments.wasm");
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)),[]);
const create = runInThisContext(source+"\nsegmentEngine")(wasm);
const input = {available:500,widest:57};
const a = create(3), b = create(4,3);
a.layout(input);
b.layout({...input,mode:1});
const idle = a.draw();
assert.equal(idle.slot,104);
assert.equal(idle.cx,57);
assert.equal(idle.h,42);
assert.equal(b.draw().choice,3);
assert.equal(b.draw().label,false);

const down = {x:57,y:26,touch:true};
assert.equal(a.input("down",down),-1);
const lifted = a.draw(135);
assert(lifted.h>idle.height && lifted.lift>.85 && lifted.moving);
assert.equal(a.input("move",{...down,x:155}),-1);
const preview = a.draw(16);
assert.equal(preview.preview,1);
assert.equal(preview.choice,0);
assert(Math.abs(preview.cx-155)<.01);
assert.equal(a.input("up",{...down,x:155}),1);
assert.equal(a.input("up",{...down,x:155}),-1);
let frames = 0, f;
do {f=a.draw(1000/120);frames++} while(f.moving && frames<100);
assert(frames>1 && frames<100 && f.cx===161 && f.choice===1);
assert.equal(b.input("next"),0);
assert.equal(b.draw().moving,false);
assert.equal(a.draw().choice,1);

a.input("down",{x:265,y:26});
assert.equal(a.draw().preview,2);
a.layout({...input,available:278,mode:2});
const resized=a.draw(16,true);
assert(resized.stacked && resized.label && resized.icon>0);
assert(!resized.held && resized.choice===1 && resized.preview===1 && !resized.moving);
assert.equal(a.input("up",down),-1);
assert.equal(a.input("select",{index:2}),2);
assert.equal(a.draw().cx,Math.fround(resized.pad+Math.fround(resized.slot*2.5)));
assert.throws(()=>a.input("oops"),/Unknown event/);

const style={...idle.style,response:0,radius:8,refraction:.177,padding:2.5,blur:3};
a.layout(input,style);
assert.equal(a.draw().radius,8);
assert.match(a.literal(),/refraction: 0\.177,/);
assert.match(a.literal(),/padding: 2\.5,/);
assert.match(a.literal(),/response: 0\.0,/);
assert.throws(()=>a.layout(input,{...style,tint:"blue"}),/Invalid segment style/);
assert.equal(a.draw().style.blur,3);
assert.equal(a.input("down",down),-1);
assert(!a.draw(1).moving);
assert.equal(a.input("cancel"),-1);
a.close(); a.close();
assert.throws(()=>a.draw(),/closed/);
assert.equal(b.input("last"),3);
b.close();

for(let i=0;i<150;i++){
  const control=create(5,i%5);
  control.layout({...input,mode:i%3});
  assert.equal(control.draw().choice,i%5);
  control.close();
}
const empty=create(0);
empty.layout(input);
assert.equal(empty.draw().width,0);
assert.equal(empty.input("next"),-1);
empty.close();
console.log("Wasm passed · no imports, independent handles, drag, settle, relayout, style export and teardown");
