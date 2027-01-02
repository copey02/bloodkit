// node tests/wasm.cjs after a web build. The browser bridge and the actual Blood binary, without a DOM.
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { resolve } = require("node:path");
const { runInThisContext } = require("node:vm");

const wasm = readFileSync(resolve(__dirname, "../../../build/glass-composer/compose.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)), []);
const mount = runInThisContext(readFileSync(resolve(__dirname, "../web/bridge.js"), "utf8") + "\ncreateComposer");
const a = mount(wasm), b = mount(wasm);
const empty = { text:"", agent:"Auto", effort:"High" };
const folder = { key:"f1", name:"light – 東京.jpg", image:true };
const notes = { key:"f2", name:"Print notes.txt", image:false };
assert.equal(a.defaults.blur, 6);
assert.equal(a.defaults.tint, .47);
assert.equal(a.defaults.saturation, 2.3);
assert.equal(a.act("send", empty).sent, null);
const queued = a.act("enqueue", empty, [folder, folder]);
assert.equal(queued.summary, folder.name);
assert.deepEqual(queued.retained, ["f1"]);
assert.equal(queued.ready, false);
assert.equal(b.act("edit", empty).count, 0);
const long = { ...empty, text:"A long draft…\n".repeat(1500), agent:"Local", effort:"Low" };
const edited = a.act("edit", long, [notes]);
assert.deepEqual(edited.draft.files, [folder]);
assert.deepEqual(edited.retained, ["f2"]);
assert.equal(edited.draft.agent, "Auto");
const sent = a.act("now", edited.draft);
assert.deepEqual(sent.sent, { ...long, files:[notes] });
assert.deepEqual(sent.draft.files, [folder]);
assert.equal(sent.count, 0);
assert.equal(a.act("", empty, [], "f1").ready, false);
assert.equal(a.act("send", empty, [notes]).sent.files[0].key, "f2");

for (const width of [216, 263, 300, 320, 375, 450, 676, 1024]) {
  for (const mode of [0, 1, 2]) {
    for (const touch of [false, true]) {
      const line = touch ? 22 : 21;
      const measure = (writing, room=560) => a.measure(width, room, touch, line, mode, writing, 118, 83, true, a.defaults);
      const available = measure(false);
      const start = a.frame(1, 0, true);
      assert.equal(start.editor.w, available);
      if (mode !== 0) assert.equal(start.radius, start.surface.h/2);
      const writingWidth = measure(true);
      const middle = a.frame(5, 48, false);
      assert.ok(middle.moving);
      let end = middle;
      for (let i=0; i<50 && end.moving; ++i) end = a.frame(5, 16.7, false);
      assert.equal(end.moving, false);
      assert.equal(end.editor.w, writingWidth);
      assert.ok(end.surface.h > start.surface.h);
      assert.ok(end.editor.y >= 0 && end.editor.y + end.editor.h <= end.surface.h);
      assert.equal(end.radius, a.defaults.radius);
      assert.equal(end.agent.w !== 0, mode !== 1);
      const hit = touch ? 44 : 40;
      let right = 0;
      for (const name of ["add", "agent", "effort", "queue", "voice", "send"]) {
        const r = end[name];
        if (!r.w) continue;
        assert.ok(r.x >= right && r.w >= hit && r.h >= hit);
        right = r.x+r.w;
        assert.ok(right <= width);
      }
      measure(true, 84);
      const compact = a.frame(40, 0, true);
      assert.ok(compact.surface.h <= 84 && !compact.moving && !compact.agent.w);
    }
  }
}
a.close();
b.close();
console.log("Passed the Wasm bridge, independent instances, queue ownership, Unicode, large drafts and 48 layout combinations.");
