// One import-free module, with an independent Blood control per handle.
function transportEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","down","move","up","cancel","set","suspend"];
  return function createTransport(track,start=0) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Transport is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate transport buffer");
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
      if(!ok||closed)throw new Error("Transport is closed or invalid");
      const n=api.deck_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing transport frame");
      if(n>capacity){reserve(n);api.deck_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    const length=write(JSON.stringify(track));
    handle=api.deck_open(ptr,length,start);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid track")}
    return {
      configure({width=742,tint=.075,blur=1.3,refraction=.97,accent=0xff8751}={},solid=false){
        return read(api.deck_style(handle,width,tint,blur,refraction,accent,solid));
      },
      view({width,height,touch=false,scale=1,hinge={}}){
        return read(api.deck_view(handle,width,height,touch,scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0));
      },
      send(kind,key="",value=0){
        const code=events.indexOf(kind);
        if(code<0||((code>=2&&code<=4||code===6)&&key!=="time"&&key!=="gain"))
          throw new TypeError("Invalid transport action");
        const n=write(key);
        return read(api.deck_send(handle,code,ptr,n,value));
      },
      report(seek,time,finished=false){return read(api.deck_report(handle,seek,time,finished))},
      frame(ms=0,reduced=false){return read(api.deck_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.deck_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
