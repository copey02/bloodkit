// One import-free module, with an independent Blood control per handle.
function sidebarEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encode=new TextEncoder(),decode=new TextDecoder();
  const events=["press","key","focus","down","move","up","hover","cancel","suspend","width","select"];
  return function createSidebar(model=null) {
    let handle,ptr=0,capacity=0,closed=false;
    function reserve(n){
      if(closed) throw new Error("Sidebar is closed");
      if(n<=capacity)return;
      const next=api.blood_alloc(n,16)>>>0;
      if(!next)throw new Error("Cannot allocate sidebar buffer");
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
      if(!ok||closed)throw new Error("Sidebar is closed or invalid");
      const n=api.panes_read(handle,ptr,capacity)>>>0;
      if(!n)throw new Error("Missing sidebar frame");
      if(n>capacity){reserve(Math.max(capacity*2,n));api.panes_read(handle,ptr,capacity)}
      return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
    }
    function payload(model){
      const ids=new Set();
      function unique(prefix,id){
        if(typeof id!=="string"||!id||ids.has(prefix+id))throw new TypeError("Invalid or duplicate sidebar ID");
        ids.add(prefix+id);
      }
      for(const section of model.navigation?.sections??[]){
        unique("section-",section.id);
        for(const item of section.items??[])unique("item-",item.id);
      }
      for(const tool of model.content?.tools??[])unique("tool-",tool.id);
      return JSON.stringify(model);
    }
    const n=write(model===null?"":payload(model));
    handle=api.panes_open(ptr,n);
    if(!handle){api.blood_free(ptr,capacity);throw new TypeError("Invalid sidebar model")}
    return {
      configure(style={}){
        const n=write(JSON.stringify(style));
        if(!api.panes_style(handle,ptr,n))throw new TypeError("Invalid sidebar style");
      },
      replace(model){
        const n=write(payload(model));
        if(!api.panes_replace(handle,ptr,n))throw new TypeError("Expected a host sidebar model");
      },
      view({width,height,touch=false,scale=1,opaque=false,hinge={}}){
        if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)throw new RangeError("Invalid viewport");
        if(!api.panes_view(handle,width,height,(touch?1:0)|(opaque?2:0),scale,hinge.x||0,hinge.y||0,hinge.w||0,hinge.h||0))
          throw new Error("Sidebar is closed");
      },
      send(kind,key="",x=0,y=0,now=performance.now()/1000){
        const code=events.indexOf(kind);
        if(code<0)throw new TypeError("Invalid sidebar action");
        const n=write(key);
        return read(api.panes_send(handle,code,ptr,n,x,y,now));
      },
      frame(ms=0,reduced=false){return read(api.panes_frame(handle,ms,reduced))},
      close(){
        if(closed)return;
        closed=true;api.panes_close(handle);api.blood_free(ptr,capacity);
      }
    };
  };
}
