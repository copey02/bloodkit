// One import-free module, one independent handle per mounted tab bar.
function tabBarEngine(bytes) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const decoder = new TextDecoder();
  const phases = ["down", "move", "up", "cancel"];
  return (count, initial=0, {tour=false}={}) => {
    if (!Number.isInteger(count) || count < 0 || count > 65535) throw new RangeError("Invalid tab count");
    const words = 28 + 8 * count, size = Math.max(512, 4 * words);
    const ptr = api.blood_alloc(size, 16) >>> 0;
    if (!ptr) throw new Error("Cannot allocate frame");
    const h = api.tb_open(count, initial, +tour);
    if (!h) { api.blood_free(ptr, size); throw new Error("Cannot create tab bar") }
    let closed = false;
    function check() { if (closed) throw new Error("Tab bar is closed") }
    const floats = n => new Float32Array(api.memory.buffer, ptr, n);
    return {
      configure({layout=0, edge=0, material=0, tint=-1, blur=-1, liquid=.82,
                 refraction=.9, width=390, inset=24, gap=12, accent=0x329DFF}={}) {
        check();
        if (!api.tb_style(h, layout, edge, material, tint, blur, liquid, refraction, width, inset, gap, accent))
          throw new Error("Cannot configure tab bar");
      },
      preset(material) {
        check();
        api.tb_preset(material,ptr,2);
        const [tint,blur] = floats(2);
        return {material, tint:Math.round(tint*1000)/1000, blur};
      },
      literal() {
        check();
        const n = api.tb_literal(h, ptr, size);
        if (!n) throw new Error("Cannot copy tab bar style");
        return decoder.decode(new Uint8Array(api.memory.buffer,ptr,n));
      },
      input(phase,x,y,ms) {
        check();
        const code = phases.indexOf(phase);
        if (code < 0) throw new TypeError("Invalid pointer phase");
        return !!api.tb_input(h,code,x,y,ms);
      },
      select(i) {
        check();
        return Number.isInteger(i) && i >= 0 && i < count && !!api.tb_select(h,0,i);
      },
      arrow(right) { check(); return !!api.tb_select(h, right?2:1, 0) },
      glass(luma,dark,opaque) {
        check();
        if (!api.tb_glass(h,luma,+dark | (+opaque<<1),ptr,16)) throw new Error("Cannot resolve glass");
        const values = floats(16);
        return {plate:values.slice(0,8), lens:values.slice(8,16)};
      },
      frame({width,height,scale=1,rtl=false,reduced=false,uw=1,vh=1},ms=0) {
        check();
        if (!api.tb_frame(h,width,height,scale,+rtl | (+reduced<<1),ms,uw,vh,ptr,words))
          throw new Error("Cannot read tab bar frame");
        const a = floats(words);
        const box = n => ({x:a[n], y:a[n+1], w:a[n+2], h:a[n+3]});
        const items = [];
        for (let i=0, j=28; i<a[0]; i++, j+=8) items.push({...box(j), hit:box(j+4)});
        return {items, active:a[1], highlight:a[2], moving:!!a[3], held:!!a[4], scrubbing:!!a[5],
          font:a[6], icon:a[7], plate:box(8), detached:box(12), lens:box(16), lift:a[20], pad:a[21],
          outside:!!a[22], slot:a[23], crop:box(24)};
      },
      close() {
        if (closed) return;
        closed=true; api.tb_close(h); api.blood_free(ptr,size);
      }
    };
  };
}
