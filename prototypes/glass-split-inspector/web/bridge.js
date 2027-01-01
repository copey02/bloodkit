// One import-free module, with an independent Blood control per handle.
function loomEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","set","adjust"];
  return function createLoom(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Loom is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate loom buffer");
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
      if(!ok||closed)throw new Error("Loom is closed or invalid");
      const n=api.loom_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing loom frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.loom_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected a Loom model");
      return JSON.stringify(model);
    }
    const n=write(payload(model??{}));
    handle=api.loom_open(ptr,n,model===null);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid loom model")}
    return {
      snapshot(){if(closed)throw new Error("Loom is closed");return read(api.loom_snapshot(handle))},
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.loom_style(handle,ptr,n))throw new TypeError("Invalid loom style");
      },
      replace(model){
        const n=write(payload(model));
        if(!api.loom_replace(handle,ptr,n))throw new TypeError("Invalid Loom model");
      },
      view({width,height,touch=false,phone=false,scale=1,opaque=false,hinge={}}){
        if(closed)throw new Error("Loom is closed");
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.loom_view(handle,width,height,(touch?1:0)|(opaque?2:0)|(phone?4:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Loom is closed");
      },
      send(kind,key="",x=0,y=0,time=0){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid loom action");
        if(!Number.isFinite(x)||!Number.isFinite(y)||!Number.isFinite(time))throw new RangeError("Invalid input");
        const n=write(String(key));
        return read(api.loom_send(handle,code,ptr,n,x,y,time));
      },
      frame(ms=0,reduced=false){if(closed)throw new Error("Loom is closed");return read(api.loom_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.loom_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
