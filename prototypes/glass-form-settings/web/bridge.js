// One import-free module, with an independent Blood control per handle.
function ledgerEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","set","adjust","edit","blur"];
  return function createLedger(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Ledger is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate ledger buffer");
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
      if(!ok||closed)throw new Error("Ledger is closed or invalid");
      const n=api.ledger_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing ledger frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.ledger_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      if(!model || typeof model!=="object")throw new TypeError("Expected a Ledger model");
      return JSON.stringify(model);
    }
    const n=write(payload(model??{}));
    handle=api.ledger_open(ptr,n,model===null);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid ledger model")}
    let tokens=read(true);
    return {
      snapshot(){if(closed)throw new Error("Ledger is closed");return read(api.ledger_snapshot(handle))},
      configure(style={}){
        if(!style||typeof style!=="object"||Array.isArray(style))throw new TypeError("Expected a Ledger style");
        const n=write(JSON.stringify({...tokens,...style}));
        if(!api.ledger_style(handle,ptr,n))throw new TypeError("Invalid ledger style");
        tokens=read(true);
      },
      replace(model){
        const n=write(payload(model));
        if(!api.ledger_replace(handle,ptr,n))throw new TypeError("Invalid Ledger model");
      },
      view({width,height,touch=false,scale=1,opaque=false,hinge={}}){
        if(closed)throw new Error("Ledger is closed");
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.ledger_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Ledger is closed");
      },
      send(kind,key="",x=0,y=0,time=performance.now()/1000){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid ledger action");
        if(!Number.isFinite(x)||!Number.isFinite(y)||!Number.isFinite(time))throw new RangeError("Invalid input");
        const n=write(kind==="edit"?payload(key):String(key));
        return read(api.ledger_send(handle,code,ptr,n,x,y,time));
      },
      frame(ms=0,reduced=false){if(closed)throw new Error("Ledger is closed");return read(api.ledger_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.ledger_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
