// No imports or global selection. Many controls can share one compiled module.
function segmentEngine(bytes) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encoder = new TextEncoder();
  const events = ["down", "move", "up", "cancel", "select", "previous", "next", "first", "last"];
  return function create(count, initial=0) {
    const handle = api.seg_open(count, initial);
    const size = 27 * 4;
    const ptr = api.blood_alloc(size, 16) >>> 0;
    if (!ptr || !handle) throw new Error("Could not open segmented control");
    let closed = false;
    function check() {
      if (closed) throw new Error("Segmented control is closed");
    }
    return {
      layout({available, width=0, widest=0, font=16, mode=0}, style) {
        check();
        const data = style ? encoder.encode(JSON.stringify(style)) : null;
        const len = data?.length || 0;
        const src = len ? api.blood_alloc(len, 16) >>> 0 : 0;
        if (len && !src) throw new Error("Could not reserve style buffer");
        try {
          if (data) new Uint8Array(api.memory.buffer, src, len).set(data);
          if (!api.seg_layout(handle, available, width, widest, font, mode, src, len)) {
            throw new Error("Invalid segment style");
          }
        } finally {
          if (src) api.blood_free(src, len);
        }
      },
      input(kind, {x=0, y=0, touch=false, index=0}={}) {
        check();
        const code = events.indexOf(kind);
        if (code < 0) throw new Error("Unknown event " + kind);
        return api.seg_input(handle, code, x, y, touch, index);
      },
      draw(ms=0, reduced=false) {
        check();
        if (!api.seg_draw(handle, ms, reduced, ptr, 27)) throw new Error("Cannot draw segment");
        const v = new Float32Array(api.memory.buffer, ptr, 27);
        return {
          width:v[0], height:v[1], radius:v[2], pad:v[3], slot:v[4], icon:v[5], label:!!v[6], stacked:!!v[7],
          cx:v[8], cy:v[9], w:v[10], h:v[11], r:v[12], lift:v[13], moving:!!v[14],
          choice:v[15], preview:v[16], held:!!v[17], dragging:!!v[18], outside:!!v[19],
          style:{refraction:v[20], tint:v[21], blur:v[22], elasticity:v[23], padding:v[24], radius:v[25], response:v[26]}
        };
      },
      literal() {
        check();
        const cap = 256;
        const dst = api.blood_alloc(cap, 16) >>> 0;
        if (!dst) throw new Error("Could not reserve style output");
        try {
          const n = api.seg_style(handle, dst, cap);
          if (!n || n > cap) throw new Error("Invalid style output");
          return new TextDecoder().decode(new Uint8Array(api.memory.buffer, dst, n));
        } finally { api.blood_free(dst, cap) }
      },
      close() {
        if (closed) return;
        api.blood_free(ptr, size);
        api.seg_close(handle);
        closed = true;
      },
    };
  };
}
