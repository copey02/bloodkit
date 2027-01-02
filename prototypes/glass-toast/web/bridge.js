// Import-free Wasm. Each window has an independent queue, timer and gesture.
function toastEngine(bytes) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const enc = new TextEncoder(), dec = new TextDecoder();
  const phases = ["down", "move", "up", "cancel"];
  const reasons = ["action", "timeout", "swipe", "dismiss", "replaced"];
  const alloc = n => {
    const p = api.blood_alloc(n, 16) >>> 0;
    if (!p) throw new Error("Cannot allocate toast buffer");
    return p;
  };
  function id(n) {
    if (!Number.isInteger(n) || n < 1 || n > 0xffffffff) throw new RangeError("Invalid notice id");
    return n;
  }
  return function create() {
    const size = 158 * 4, ptr = alloc(size), h = api.ts_open();
    if (!h) { api.blood_free(ptr, size); throw new Error("Cannot open center") }
    let closed = false;
    function check() { if (closed) throw new Error("Center is closed") }
    function text(i, field) {
      const n = api.ts_text(h, i, field, ptr, size);
      if (n <= size) return dec.decode(new Uint8Array(api.memory.buffer, ptr, n));
      const p = alloc(n);
      try {
        api.ts_text(h, i, field, p, n);
        return dec.decode(new Uint8Array(api.memory.buffer, p, n));
      } finally { api.blood_free(p, n) }
    }
    function op(code, value = 0) { check(); return !!api.ts_op(h, code, value) }
    return {
      preset(material) {
        check();
        api.ts_preset(material,ptr,2);
        const [tint,blur]=new Float32Array(api.memory.buffer,ptr,2);
        return {material,tint:Math.round(tint*1000)/1000,blur};
      },
      glass(luma,dark,opaque) {
        check();
        if (!api.ts_glass(h,luma,+dark | (+opaque << 1),ptr,8)) throw new Error("Cannot resolve glass");
        return new Float32Array(api.memory.buffer,ptr,8).slice();
      },
      configure({origin=4, shape=0, stack=0, liquid=.86, refraction=.9, tint=-1,
                 blur=-1, inset=24, gap=9, duration_ms=4800, accent=0x138755, material=0}={}) {
        check();
        if (!api.ts_style(h, origin, shape, stack, liquid, refraction, tint, blur, inset, gap, duration_ms, accent, material))
          throw new Error("Cannot configure toast");
      },
      show({id:key, kind=0, title, body="", total_mb=0, fraction=-1, action="", duration_ms=-1, title_width=0, action_width=0}) {
        check(); id(key);
        if (typeof title !== "string" || !title || typeof action !== "string") return false;
        const t = enc.encode(title), a = enc.encode(action), detail=enc.encode(body), n = t.length + a.length + detail.length;
        const p = alloc(n);
        try {
          const b = new Uint8Array(api.memory.buffer, p, n);
          b.set(t); b.set(a, t.length);b.set(detail,t.length+a.length);
          return !!api.ts_show(h, key, kind, p, t.length, p + t.length, a.length, p+t.length+a.length, detail.length, total_mb, fraction, duration_ms, title_width, action_width);
        } finally { api.blood_free(p, n) }
      },
      play(sample, pin=false) { check(); api.ts_play(h, sample, pin) },
      pause: on => op(0, +on),
      expand: on => op(1, +on),
      dismiss: key => op(2, id(key)),
      action: key => op(3, id(key)),
      navigate:forward=>{check();return api.ts_navigate(h,+forward)>>>0},
      progress:(key,f)=>{check();return !!api.ts_progress(h,id(key),f)},
      clear: () => op(4),
      input(key, phase, x, y, time) {
        check();
        const code = phases.indexOf(phase);
        if (code < 0) throw new TypeError("Invalid pointer phase");
        return !!api.ts_input(h, id(key), code, x, y, time);
      },
      frame({width, height, scale=1, rtl=false, reduced=false, fold_x=0, fold_y=0}, ms=0) {
        check();
        if (!api.ts_frame(h, width, height, scale, +rtl | (+reduced << 1), ms, fold_x, fold_y, ptr, 158))
          throw new Error("Cannot read toast frame");
        // Copy before reusing the buffer for labels or growing Wasm memory.
        const packet = new Float32Array(api.memory.buffer, ptr, 158);
        const f = packet.slice(0, 8 + 25 * packet[0]);
        const cards = [];
        for (let i=0, j=8; i<f[0]; i++, j+=25) {
          cards.push({
            id:f[j] + f[j+1]*65536, kind:f[j+2], oldKind:f[j+3],
            x:f[j+4], y:f[j+5], w:f[j+6], h:f[j+7], radius:f[j+8],
            bx:f[j+9], by:f[j+10], br:f[j+11], tension:f[j+12], opacity:f[j+13],
            ink:f[j+14], mix:f[j+15], spin:f[j+16], actionWidth:f[j+17], progress:f[j+18],
            depth:f[j+19], slot:f[j+20], interactive:!!f[j+21], closing:!!f[j+22], held:!!f[j+23],
            body:text(i,5),stamp:text(i,6),fraction:f[j+24],title:text(i, 0), previous:f[j+15] < 1 ? text(i, 1) : "", action:text(i, 2)
          });
        }
        return {cards, moving:!!f[1], next:f[2], expanded:!!f[3], count:f[4], saved:!!f[5],
                held:!!f[6], paused:!!f[7], announcement:text(0, 4)};
      },
      takeClosed() {
        check();
        const n = api.ts_closed(h, ptr, size/4), f = new Uint32Array(api.memory.buffer, ptr, n*2);
        return Array.from({length:n}, (_, i) => ({id:f[i*2], reason:reasons[f[i*2+1]]}));
      },
      literal() { check(); return text(0, 3) },
      close() {
        if (closed) return;
        closed = true;
        api.ts_close(h); api.blood_free(ptr, size);
      }
    };
  };
}
