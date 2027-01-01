// One import-free module, with an independent Blood indicator per handle.
function haloEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","set"];
  return function createHalo(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Halo is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate halo buffer");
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
      if(!ok||closed)throw new Error("Halo is closed or invalid");
      const n=api.halo_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing halo frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.halo_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected a Halo model");
      return JSON.stringify(model);
    }
    const n=write(model===null?"":payload(model));
    handle=api.halo_open(ptr,n);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid halo model")}
    return {
      set(value,state="active"){
        if(!Number.isFinite(value)||typeof state!=="string")throw new TypeError("Invalid progress");
        const n=write(state);
        if(!api.halo_set(handle,ptr,n,value))throw new TypeError("Expected a single indicator and valid state");
      },
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.halo_style(handle,ptr,n))throw new TypeError("Invalid halo style");
      },
      update(model){
        const n=write(payload(model));
        if(!api.halo_update(handle,ptr,n))throw new TypeError("Expected a valid indicator model");
      },
      view({width,height,touch=false,scale=1,opaque=false,hinge={}}){
        if(closed)throw new Error("Halo is closed");
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.halo_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Halo is closed");
      },
      send(kind,key="",x=0,y=0,now=performance.now()/1000){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid halo action");
        if(!Number.isFinite(x)||!Number.isFinite(y)||!Number.isFinite(now))throw new RangeError("Invalid input");
        const n=write(key);
        return read(api.halo_send(handle,code,ptr,n,x,y,now));
      },
      frame(ms=0,reduced=false){
        if(closed)throw new Error("Halo is closed");
        return read(api.halo_frame(handle,ms,reduced));
      },
      close(){
        if(closed)return;
        closed=true;api.halo_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
