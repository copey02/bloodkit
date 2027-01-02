// One import-free module, with an independent Blood control per handle.
function modalEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","open","confirm","dismiss","expand","inspect"];
  return function createModal(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Modal is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate modal buffer");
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
      if(!ok||closed)throw new Error("Modal is closed or invalid");
      const n=api.modal_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing modal frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.modal_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      const ids=new Set();
      function unique(prefix,id){
        if(typeof id!=="string"||!id||ids.has(prefix+id))throw new TypeError("Invalid or duplicate modal ID");
        ids.add(prefix+id);
      }
      if(!model?.sheet?.title)throw new TypeError("A sheet needs a title");
      for(const row of [...model.sheet.rows??[],...model.sheet.details??[]])unique("row-",row.id);
      if(model.sheet.primary===""||model.alert&&(!model.alert.title||model.alert.primary===""||model.alert.cancel===""))
        throw new TypeError("Provide a title and action labels");
      return JSON.stringify(model);
    }
    const n=write(model===null?"":payload(model));
    handle=api.modal_open(ptr,n);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid modal model")}
    return {
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.modal_style(handle,ptr,n))throw new TypeError("Invalid modal style");
      },
      replace(model){
        const n=write(payload(model));
        if(!api.modal_replace(handle,ptr,n))throw new TypeError("Expected a host modal model");
      },
      view({width,height,touch=false,scale=1,opaque=false,dark=true,hinge={}}){
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.modal_view(handle,width,height,(touch?1:0)|(opaque?2:0)|(dark?4:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Modal is closed");
      },
      send(kind,key="",x=0,y=0,now=performance.now()/1000){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid modal action");
        const n=write(key);
        return read(api.modal_send(handle,code,ptr,n,x,y,now));
      },
      frame(ms=0,reduced=false){return read(api.modal_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.modal_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
