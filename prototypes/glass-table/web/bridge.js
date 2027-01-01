// One import-free module, with an independent Blood table per handle.
function cairnEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  return function createCairn(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Cairn is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate cairn buffer");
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
      if(!ok||closed)throw new Error("Cairn is closed or invalid");
      const n=api.cairn_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing cairn frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.cairn_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected a Cairn model");
      return JSON.stringify(model);
    }
    const n=write(model===null?"":payload(model));
    handle=api.cairn_open(ptr,n);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid cairn model")}
    return {
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.cairn_style(handle,ptr,n))throw new TypeError("Invalid cairn style");
      },
      update(model){
        const n=write(payload(model));
        if(!api.cairn_update(handle,ptr,n))throw new TypeError("Expected a valid table model");
      },
      view({width,height,offset=0,touch=false,scale=1,opaque=false,hinge={}}){
        if(closed)throw new Error("Cairn is closed");
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.cairn_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0,offset))
          throw new Error("Cairn is closed");
      },
      snapshot(){
        if(closed)throw new Error("Cairn is closed");
        return read(api.cairn_snapshot(handle));
      },
      send(kind,id="",{key="",shift=false,command=false,keyboard=false}={}){
        if(typeof kind!=="string"||typeof id!=="string"||typeof key!=="string")throw new TypeError("Invalid input");
        const n=write(JSON.stringify({kind,id,key,shift,command,keyboard}));
        return read(api.cairn_send(handle,ptr,n));
      },
      frame(ms=0,reduced=false){
        if(closed)throw new Error("Cairn is closed");
        return read(api.cairn_frame(handle,ms,reduced));
      },
      close(){
        if(closed)return;
        closed=true;api.cairn_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
