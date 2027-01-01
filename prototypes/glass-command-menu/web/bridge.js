// One import-free module, with an independent Blood control per handle.
function chordEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","context","hold","filter","scroll","show","menu","feedback","type"];
  return function createChord(catalog=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Chord is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate chord buffer");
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
      if(!ok||closed)throw new Error("Chord is closed or invalid");
      const n=api.chord_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing chord frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.chord_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(catalog){
      if(!catalog || typeof catalog!=="object")throw new TypeError("Expected a Chord catalog");
      return JSON.stringify(catalog);
    }
    const n=write(payload(catalog??{}));
    handle=api.chord_open(ptr,n,catalog===null);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid chord catalog")}
    return {
      snapshot(){if(closed)throw new Error("Chord is closed");return read(api.chord_snapshot(handle))},
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.chord_style(handle,ptr,n))throw new TypeError("Invalid chord style");
      },
      restore(recent){
        const n=write(JSON.stringify(recent));
        if(!api.chord_history(handle,ptr,n))throw new TypeError("Invalid recent commands");
      },
      replace(catalog){
        const n=write(payload(catalog));
        if(!api.chord_replace(handle,ptr,n))throw new TypeError("Invalid Chord catalog");
      },
      view({width,height,touch=false,scale=1,opaque=false,hinge={}}){
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.chord_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Chord is closed");
      },
      send(kind,key="",x=0,y=0){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid chord action");
        if(!Number.isFinite(x)||!Number.isFinite(y))throw new RangeError("Invalid input");
        const n=write(String(key));
        return read(api.chord_send(handle,code,ptr,n,x,y));
      },
      frame(ms=0,reduced=false){return read(api.chord_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.chord_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
