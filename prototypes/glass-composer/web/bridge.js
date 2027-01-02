// One independent Blood instance per mount. Typed text stays in the platform editor during IME composition.
function createComposer(binary) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(binary)).exports;
  api.__wasm_call_ctors?.();
  const utf8 = new TextEncoder(), text = new TextDecoder();
  const handle = api.cp_open();
  let capacity = 0, ptr = 0;
  function reserve(n) {
    if (capacity >= n) return;
    if (ptr) api.blood_free(ptr, capacity);
    capacity = Math.max(n, 4096);
    ptr = api.blood_alloc(capacity, 16) >>> 0;
    if (!ptr) throw new Error("Not enough memory to open this draft.");
  }
  function write(object) {
    const data = utf8.encode(JSON.stringify(object));
    reserve(data.length);
    new Uint8Array(api.memory.buffer, ptr, data.length).set(data);
    return [ptr, data.length];
  }
  function read() {
    reserve(4096);
    const n = api.cp_read(handle, ptr, capacity) >>> 0;
    if (n > capacity) {
      reserve(n);
      api.cp_read(handle, ptr, capacity);
    }
    return JSON.parse(text.decode(new Uint8Array(api.memory.buffer, ptr, n)));
  }
  return {
    defaults: read(),
    act(action, {text, agent, effort}, added = [], removed = "") {
      if (!api.cp_action(handle, ...write({action, text, agent, effort, added, removed}))) {
        throw new Error("Could not update this draft.");
      }
      return read();
    },
    measure(width, room, touch, line, mode, writing, agent, effort, queue, style) {
      const w = api.cp_measure(handle, width, room, touch, line, mode, writing, agent, effort, queue, ...write(style));
      if (!(w > 0)) throw new Error("Invalid composer settings.");
      return w;
    },
    density(tint, light) { return api.cp_density(tint, light); },
    frame(lines, elapsed, reduced) {
      api.cp_frame(handle, lines, elapsed, reduced);
      return read();
    },
    close() {
      api.blood_free(ptr, capacity);
      api.cp_close(handle);
    }
  };
}
