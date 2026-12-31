// Run against the actual standalone module used by both offline previews.
const assert = require("node:assert/strict");
const {readFileSync, writeFileSync} = require("node:fs");
const {resolve} = require("node:path");
const {runInThisContext} = require("node:vm");
const out = resolve(__dirname, "../../../build/toast");
const bytes = readFileSync(resolve(out, "toast.wasm"));
const moduleWasm = new WebAssembly.Module(bytes);
assert.deepEqual(WebAssembly.Module.imports(moduleWasm), []);
const source = readFileSync(resolve(__dirname,"../web/bridge.js"),"utf8");
const make = runInThisContext(source + "\n;toastEngine")(bytes);
const a = make(), b = make(), view = {width:390, height:740};
a.play(2); b.play(0,true);
const loading = a.frame(view,1000).cards[0];
assert.equal(loading.kind,1);
const error = a.frame(view,520).cards[0];
assert.equal(error.id,loading.id);
assert.equal(error.kind,3);
assert.equal(error.previous,loading.title);
assert.ok(error.mix>0 && error.mix<1 && error.tension>0);
assert.ok(a.action(error.id) && !a.action(error.id));
assert.equal(a.frame(view,2200).cards[0].title,"Photo sent");
assert.equal(b.frame(view,9999).cards[0].title,"Saved to Library");
assert.ok(b.action(1));
assert.deepEqual(b.takeClosed(),[{id:1,reason:"action"}]);
assert.equal(b.frame(view,500).saved,false);
b.close(); b.close();
assert.throws(()=>b.frame(view),/closed/);
a.clear(); a.frame(view,1000); a.takeClosed();
const key=0xffffffff, title="Envoyé 🌊 画像 ".repeat(140);
assert.throws(()=>a.show({id:0,title}),/id/);
assert.throws(()=>a.show({id:1.1,title}),/id/);
assert.equal(a.show({id:key,title:""}),false);
assert.ok(a.show({id:key,title,action:"Undo",duration_ms:6000}));
let f=a.frame(view,1000), card=f.cards[0];
assert.equal(card.id,key); assert.equal(card.title,title);
a.pause(true); a.frame(view,30000); a.pause(false);
assert.equal(a.frame(view).next,5000);
assert.ok(a.action(key));
assert.equal(a.frame(view,500).count,0,"app labels must not invoke the photo demo");
assert.deepEqual(a.takeClosed(),[{id:key,reason:"action"}]);
assert.deepEqual(a.takeClosed(),[]);
a.show({id:7,title:"Bonjour",duration_ms:0});
a.frame(view,1000);
a.input(7,"down",150,130,22); a.input(7,"move",185,130,60);
assert.equal(a.frame(view,20).cards[0].x,230);
assert.ok(a.input(7,"up",193,130,64));
assert.equal(a.frame(view,1000).count,0);
assert.deepEqual(a.takeClosed(),[{id:7,reason:"swipe"}]);
a.configure({origin:2,shape:1,stack:1,liquid:.425,accent:0xf08c12,blur:7.5});
const literal = a.literal();
assert.match(literal,/\.TopTrailing/);
assert.match(literal,/\.Rounded/);
assert.match(literal,/liquid: 0.425/);
assert.match(literal,/blur: 7.5/);
writeFileSync(resolve(out,"copied-style.txt"),literal);
let checks=0;
for (const origin of [0,1,2,3,4,5]) for (const stack of [0,1,2]) for (const shape of [0,1]) {
  a.configure({origin,stack,shape,duration_ms:0});
  a.play(3);
  for (const rtl of [true,false]) for (const scale of [1,1.65]) for (const reduced of [false,true]) {
    for (const width of [224,280,320,375,410,728,1024,2048]) for (const height of [144,260,532,824]) {
      const v={width,height,rtl,scale,reduced};
      f=a.frame(v,1300);
      assert.equal(f.count,stack===2?1:3);
      assert.ok(f.cards.some(p=>p.interactive));
      for (const p of f.cards) {
        for (const n of Object.values(p)) if (typeof n==="number") assert.ok(Number.isFinite(n));
        assert.ok(p.x>=p.w/2-.01 && p.x+p.w/2<=width+.01);
        assert.ok(p.y>=p.h/2-.01 && p.y+p.h/2<=height+.01);
        assert.ok(Math.abs(p.radius-(shape?.30:.5)*p.h)<.01);
        assert.ok(!p.action || p.actionWidth>=44);
        if (origin%3===1) assert.ok(Math.abs(p.x-width/2)<.01);
        else if (Math.abs(p.x-width/2)>.01) assert.equal(p.x<width/2,(origin%3===0)!==rtl);
        checks++;
      }
    }
  }
}
a.configure({duration_ms:3000});
a.clear();
for (let i=1;i<=300;i++) {
  a.show({id:i, title:"Message "+i});
  assert.ok(a.frame(view,2).cards.length<=6);
}
assert.equal(a.takeClosed().length,32);
a.frame(view,10000);
assert.equal(a.takeClosed().filter(e=>e.reason==="timeout").length,3);
a.close();
console.log("Wasm queue, UTF-8, action isolation, swipe and "+checks+" layout checks passed");
