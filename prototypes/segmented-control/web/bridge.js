// Share one Wasm instance. Each control owns a separate handle and scratch buffer.
function prismEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const commands=["down","move","up","cancel","select","previous","next","first","last"];
  function index(n) {
    if(!Number.isInteger(n)||n<0||n>0xffffffff) throw new RangeError("Invalid segment index");
    return n;
  }
  return function create(entries=[],initial=0) {
    const h=api.prism_open();
    let ptr=0,capacity=0,closed=false,literal="";
    function reserve(n=1024) {
      if(closed) throw new Error("Segmented control is unmounted");
      if(n<=capacity) return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next) throw new Error("Cannot allocate segment buffer");
      if(ptr) api.blood_free(ptr,capacity);
      ptr=next;capacity=n;
    }
    function read(json=true) {
      const n=api.prism_read(h,ptr,capacity)>>>0;
      if(!n) throw new Error("Missing response");
      if(n>capacity) { reserve(n);api.prism_read(h,ptr,capacity) }
      const value=decode.decode(new Uint8Array(api.memory.buffer,ptr,n));
      return json?JSON.parse(value):value;
    }
    const model={
      items(values,selected) {
        const data=encode.encode(JSON.stringify(values));
        reserve(Math.max(1024,data.length));
        new Uint8Array(api.memory.buffer,ptr,data.length).set(data);
        if(!Array.isArray(values)||!api.prism_items(h,ptr,data.length,index(selected??0),selected!==undefined))
          throw new TypeError("Invalid segment list");
      },
      configure({mode=0,width=0,padding=5,blur=1.5,tint=.08,refraction=.94,elasticity=.78,response=255}={}) {
        reserve();
        if(!api.prism_configure(h,mode,width,padding,blur,tint,refraction,elasticity,response))
          throw new Error("Invalid segment style");
        literal=read(false);
      },
      literal:()=>literal,
      labelSize:scale=>api.prism_label_size(scale),
      view({width,height,scale=1,touch=false,hinge={}},widest=0) {
        reserve();
        if(!api.prism_view(h,width,height,touch,scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0,widest))
          throw new Error("Invalid viewport");
      },
      send(kind,{x=0,y=0,touch=false,index:i=0}={}) {
        reserve();
        if(!api.prism_send(h,commands.indexOf(kind),x,y,touch,index(i))) throw new TypeError("Invalid gesture");
        return read();
      },
      frame(ms=0,reduced=false) {
        reserve();
        if(!api.prism_frame(h,ms,reduced)) throw new Error("Cannot step segment spring");
        return read();
      },
      cell(i,width=0) {
        reserve();
        if(!api.prism_cell(h,index(i),width)) throw new RangeError("Missing segment");
        return read();
      },
      finish(luma,dark,opaque,lift) {
        reserve();
        if(!api.prism_finish(h,luma,+!!dark|(+!!opaque<<1),lift)) throw new Error("Cannot resolve glass");
        return read();
      },
      close() {
        if(closed) return;
        if(ptr) api.blood_free(ptr,capacity);
        api.prism_close(h);closed=true;
      }
    };
    try { model.items(entries,initial);model.configure() } catch(error) { model.close();throw error }
    return model;
  };
}
