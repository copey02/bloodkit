// One import-free module, with an independent Blood control per handle.
function opalEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","set","adjust","edit","finish"];
  return function createOpal(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Opal is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate opal buffer");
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
      if(!ok||closed)throw new Error("Opal is closed or invalid");
      const n=api.opal_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing opal frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.opal_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected an Opal model");
      return JSON.stringify(model);
    }
    const n=write(payload(model??{}));
    handle=api.opal_open(ptr,n,model===null);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid opal model")}
    return {
      snapshot(){return read(api.opal_snapshot(handle))},
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.opal_style(handle,ptr,n))throw new TypeError("Invalid opal style");
      },
      replace(model){
        const n=write(payload(model));
        if(!api.opal_replace(handle,ptr,n))throw new TypeError("Invalid Opal model");
      },
      view({width,height,touch=false,scale=1,opaque=false,hinge={}}){
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.opal_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Opal is closed");
      },
      send(kind,key="",x=0,y=0,now=performance.now()/1000){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid opal action");
        if(!Number.isFinite(x)||!Number.isFinite(y)||!Number.isFinite(now))throw new RangeError("Invalid input");
        const n=write(key);
        return read(api.opal_send(handle,code,ptr,n,x,y,now));
      },
      frame(ms=0,reduced=false){return read(api.opal_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.opal_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
