// One import-free module, with an independent Blood editor per handle.
function quillEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  return function createQuill(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Quill is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate quill buffer");
      if(ptr)api.blood_free(ptr,capacity);
      ptr=next;capacity=n;
    }
    function write(input){
      const data=encode.encode(input);
      reserve(Math.max(4096,data.length));
      new Uint8Array(api.memory.buffer,ptr,data.length).set(data);
      return data.length;
    }
    function read(ok){
      if(!ok||closed)throw new Error("Quill is closed or invalid");
      const n=api.quill_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing quill frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.quill_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected a Quill model");
      return JSON.stringify(model);
    }
    const n=write(model===null?"":payload(model));
    handle=api.quill_open(ptr,n);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid quill model")}
    return {
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.quill_style(handle,ptr,n))throw new TypeError("Invalid quill style");
      },
      update(model){
        const n=write(payload(model));
        if(!api.quill_update(handle,ptr,n))throw new TypeError("Expected a valid field model");
      },
      view({width,height,canvasHeight=height,touch=false,scale=1,opaque=false,hinge={}}){
        if(closed)throw new Error("Quill is closed");
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.quill_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0,canvasHeight))
          throw new Error("Quill is closed");
      },
      send(kind,id="input",text=""){
        if(typeof kind!=="string"||typeof id!=="string"||typeof text!=="string")throw new TypeError("Invalid input");
        const n=write(JSON.stringify({kind,id,text}));
        return read(api.quill_send(handle,ptr,n));
      },
      frame(ms=0,reduced=false){
        if(closed)throw new Error("Quill is closed");
        return read(api.quill_frame(handle,ms,reduced));
      },
      close(){
        if(closed)return;
        closed=true;api.quill_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
