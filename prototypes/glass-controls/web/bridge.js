// One import-free module, with an independent Blood control per handle.
function glintEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","set","adjust"];
  return function createGlint(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Glint is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate glint buffer");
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
      if(!ok||closed)throw new Error("Glint is closed or invalid");
      const n=api.glint_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing glint frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.glint_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected a Glint model");
      return JSON.stringify(model);
    }
    function sync(id,enable,value){
      if(typeof id!=="string"||!Number.isFinite(value))throw new TypeError("Invalid Glint field update");
      const n=write(id);
      if(!api.glint_sync(handle,ptr,n,enable,value))throw new TypeError("Expected a host Glint model and finite value");
    }
    const n=write(model===null?"":payload(model));
    handle=api.glint_open(ptr,n);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid glint model")}
    return {
      set(id,value){sync(id,false,value)},
      enable(id,enabled){sync(id,true,enabled?1:0)},
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.glint_style(handle,ptr,n))throw new TypeError("Invalid glint style");
      },
      replace(model){
        const n=write(payload(model));
        if(!api.glint_replace(handle,ptr,n))throw new TypeError("Expected a host glint model");
      },
      view({width,height,touch=false,scale=1,opaque=false,hinge={}}){
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.glint_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Glint is closed");
      },
      send(kind,key="",x=0,y=0,now=performance.now()/1000){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid glint action");
        if(!Number.isFinite(x)||!Number.isFinite(y)||!Number.isFinite(now))throw new RangeError("Invalid input");
        const n=write(key);
        return read(api.glint_send(handle,code,ptr,n,x,y,now));
      },
      frame(ms=0,reduced=false){return read(api.glint_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.glint_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
