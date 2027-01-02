// One Blood menu per invocation site. Read responses separately so buffer
// growth and memory relocation can never duplicate an action.
function contextEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(), decode=new TextDecoder();
  return function create(pages) {
    const h=api.cx_open();
    let ptr=0,capacity=0,closed=false,literal="";
    function reserve(n=4096) {
      if (closed) throw new Error("Context menu is unmounted");
      if (n<=capacity) return;
      const next=Math.max(4096,n);
      const p=api.blood_alloc(next,16)>>>0;
      if (!p) throw new Error("Cannot allocate a menu response");
      if (ptr) api.blood_free(ptr,capacity);
      ptr=p; capacity=next;
    }
    function read() {
      reserve();
      const n=api.cx_read(h,ptr,capacity)>>>0;
      if (!n) throw new Error("Missing context menu response");
      if (n>capacity) { reserve(n); api.cx_read(h,ptr,capacity) }
      return decode.decode(new Uint8Array(api.memory.buffer,ptr,n));
    }
    function write(fn,input) {
      const b=encode.encode(JSON.stringify(input));
      reserve(b.length);
      new Uint8Array(api.memory.buffer,ptr,b.length).set(b);
      return !!fn(h,ptr,b.length);
    }
    const menu={
      set(items) {
        if (!write(api.cx_set,items)) throw new TypeError("Invalid context menu pages");
      },
      send(kind,fields={}) {
        if (!write(api.cx_send,{...fields,kind})) throw new TypeError("Invalid context menu input");
        return JSON.parse(read());
      },
      configure({material=0,tint=-1,blur=-1,refraction=.92,liquid=.8,radius=25,width=246,
                 row=40,accent=0x006AE3,icons=true}={}) {
        reserve();
        if (!api.cx_configure(h,material,tint,blur,refraction,liquid,radius,width,row,accent,icons))
          throw new Error("Invalid style");
        literal=read();
      },
      literal:()=>literal,
      view({width,height,touch=false,scale=1,hinge={}}) {
        reserve();
        if (!api.cx_view(h,width,height,touch,scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Invalid menu bounds");
      },
      frame(ms=0,reduced=false,speed=1) {
        reserve();
        if (!api.cx_frame(h,ms,reduced,speed)) throw new Error("Cannot read menu frame");
        return JSON.parse(read());
      },
      glass(luma,dark,opaque) {
        reserve();
        if (!api.cx_glass(h,luma,+!!dark|(+!!opaque<<1),ptr,11)) throw new Error("Cannot resolve glass");
        const a=new Float32Array(api.memory.buffer,ptr,11);
        return {uniforms:Array.from(a.subarray(0,8)),darkAccentInk:!!a[8],tint:Math.round(a[9]*1000)/1000,blur:a[10]};
      },
      close() {
        if (closed) return;
        if (ptr) api.blood_free(ptr,capacity);
        api.cx_close(h); closed=true;
      }
    };
    try { menu.configure(); if (pages) menu.set(pages) }
    catch (error) { menu.close(); throw error }
    return menu;
  }
}
