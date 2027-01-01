// One Wasm module can serve independent editors, each with its own history.
// Copy responses after each call because memory can grow inside Wasm.
function irisEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(), decode=new TextDecoder();
  const rgba=n=>{
    if (!Number.isInteger(n) || n<0 || n>0xffffffff) throw new RangeError("Expected packed 0xRRGGBBAA");
    return n;
  };
  return function create(initial=0x7752e8ff) {
    const h=api.iris_open(rgba(initial));
    let ptr=0, capacity=0, closed=false, literal="";
    function reserve(n=1024) {
      if (closed) throw new Error("Color picker is unmounted");
      if (n<=capacity) return;
      const size=Math.max(1024,n);
      const p=api.blood_alloc(size,16)>>>0;
      if (!p) throw new Error("Cannot allocate picker response");
      if (ptr) api.blood_free(ptr,capacity);
      ptr=p;capacity=size;
    }
    function read() {
      const n=api.iris_read(h,ptr,capacity)>>>0;
      if (!n) throw new Error("Missing picker response");
      if (n>capacity) { reserve(n); api.iris_read(h,ptr,capacity) }
      return decode.decode(new Uint8Array(api.memory.buffer,ptr,n));
    }
    function write(fn,input) {
      const data=encode.encode(JSON.stringify(input));
      reserve(data.length);
      new Uint8Array(api.memory.buffer,ptr,data.length).set(data);
      return !!fn(h,ptr,data.length);
    }
    const picker={
      swatches(colors) {
        if (!Array.isArray(colors) || !write(api.iris_swatches,colors.map(rgba)))
          throw new TypeError("Invalid swatches");
      },
      send(kind,fields={}) {
        if (kind==="choose") rgba(fields.color);
        if (!write(api.iris_send,{...fields,kind})) {
          if (kind==="paste") return null;
          throw new TypeError("Invalid color picker input");
        }
        return JSON.parse(read());
      },
      configure({material=0,tint=-1,blur=-1,refraction=.94,radius=32,width=384,
                 track=16,loupe=56,magnification=2.25}={}) {
        reserve();
        if (!api.iris_configure(h,material,tint,blur,refraction,radius,width,track,loupe,magnification))
          throw new Error("Invalid style");
        literal=read();
      },
      literal:()=>literal,
      view({width,height,touch=false,scale=1,hinge={}}) {
        reserve();
        if (!api.iris_view(h,width,height,touch,scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Invalid picker bounds");
      },
      frame(ms=0,reduced=false) {
        reserve();
        if (!api.iris_frame(h,ms,reduced)) throw new Error("Cannot read picker frame");
        return JSON.parse(read());
      },
      glass(luma,dark,opaque) {
        reserve();
        if (!api.iris_glass(h,luma,+!!dark|(+!!opaque<<1),ptr,11)) throw new Error("Cannot resolve glass");
        const a=new Float32Array(api.memory.buffer,ptr,11);
        return {uniforms:Array.from(a.subarray(0,8)),tint:Math.round(a[9]*1000)/1000,blur:a[10]};
      },
      close() {
        if (closed) return;
        if (ptr) api.blood_free(ptr,capacity);
        api.iris_close(h);closed=true;
      }
    };
    try { picker.configure() } catch (error) { picker.close(); throw error }
    return picker;
  };
}
