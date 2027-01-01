// One import-free module, with an independent Blood control per handle.
function solsticeEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","set","adjust"];
  return function createSolstice(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Solstice is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate solstice buffer");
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
      if(!ok||closed)throw new Error("Solstice is closed or invalid");
      const n=api.solstice_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing solstice frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.solstice_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected a Solstice model");
      return JSON.stringify(model);
    }
    const today=()=>{
      const d=new Date();
      return [String(d.getFullYear()).padStart(4,"0"),...([d.getMonth()+1,d.getDate()].map(x=>String(x).padStart(2,"0")))].join("-");
    };
    const n=write(payload(model??{today:today()}));
    handle=api.solstice_open(ptr,n,model===null);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid solstice model")}
    return {
      snapshot(){return read(api.solstice_snapshot(handle))},
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.solstice_style(handle,ptr,n))throw new TypeError("Invalid solstice style");
      },
      replace(model){
        const n=write(payload(model));
        if(!api.solstice_replace(handle,ptr,n))throw new TypeError("Invalid Solstice model");
      },
      view({width,height,touch=false,scale=1,opaque=false,hinge={}}){
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.solstice_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Solstice is closed");
      },
      send(kind,key="",x=0,y=0,now=performance.now()/1000){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid solstice action");
        if(!Number.isFinite(x)||!Number.isFinite(y)||!Number.isFinite(now))throw new RangeError("Invalid input");
        const n=write(key);
        return read(api.solstice_send(handle,code,ptr,n,x,y,now));
      },
      frame(ms=0,reduced=false){return read(api.solstice_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.solstice_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
