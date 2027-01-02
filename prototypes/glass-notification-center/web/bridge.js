// One import-free module, with an independent Blood control per handle.
function chordEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  return function createChord() {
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
    handle=api.chord_open();
    return {
      step({width,height,hinge={},opaque=false,touch=false,reduced=false,now=Date.now()/1000,beat=performance.now()/1000},kind=0,text=""){
        const n=write(text);
        return read(api.chord_step(handle,kind,ptr,n,width,height,hinge.x||0,hinge.y||0,
          hinge.w||0,hinge.h||0,(opaque?1:0)|(touch?2:0)|(reduced?4:0),beat,now,now-new Date(now*1000).getTimezoneOffset()*60));
      },
      close(){
        if(closed)return;
        closed=true;api.chord_close(handle);
        if(ptr)api.blood_free(ptr,capacity);
      }
    };
  };
}
