// One module, one independent Blood state and reusable frame buffer per slider.
function sliderEngine(bytes) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const encoder = new TextEncoder(), decoder = new TextDecoder();
  const kinds = ["down","move","up","cancel","set","nudge","reset"];
  function alloc(length) {
    const ptr = api.blood_alloc(length,16) >>> 0;
    if (!ptr) throw new Error("Cannot allocate slider buffer");
    return ptr;
  }
  return function create({min=0,max=1,steps=0,toggle=false,center=false,range=false,gap=0,disabled=false,low=min,high=max}={}) {
    if (!Number.isInteger(steps) || steps<0 || steps>1e6) throw new RangeError("Invalid step count");
    const size=39*4, ptr=alloc(size);
    const handle=api.sl_open(min,max,steps,+range|(+disabled<<1)|(+toggle<<2)|(+center<<3),gap,low,high);
    if (!handle) {api.blood_free(ptr,size);throw new Error("Cannot open slider")}
    let closed=false;
    function check() { if (closed) throw new Error("Slider is closed") }
    return {
      layout(width,style) {
        check();
        const data=style?encoder.encode(JSON.stringify(style)):null;
        const n=data?.length || 0, src=n?alloc(n):0;
        try {
          if (data) new Uint8Array(api.memory.buffer,src,n).set(data);
          if (!api.sl_layout(handle,width,src,n)) throw new TypeError("Invalid slider style");
        } finally { if (src) api.blood_free(src,n) }
      },
      input(kind,{x=0,y=24,touch=false,fine=false,upper=false}={}) {
        check();
        const code=kinds.indexOf(kind);
        if (code<0 || (kind==="nudge" && !Number.isFinite(x))) throw new TypeError("Invalid slider event");
        return !!api.sl_input(handle,code,x,y,+touch|(+fine<<1)|(+upper<<2));
      },
      draw(ms=0,reduced=false) {
        check();
        if (!api.sl_draw(handle,ms,reduced,ptr,39)) throw new Error("Cannot read slider");
        const f=new Float32Array(api.memory.buffer,ptr,39);
        return {
          width:f[0],height:f[1],inset:f[2],travel:f[3],start:f[4],end:f[5],thickness:f[6],moving:!!f[7],
          a:{x:f[8],w:f[9],h:f[10],lift:f[11]},b:{x:f[12],w:f[13],h:f[14],lift:f[15]},
          low:f[16],high:f[17],savedLow:f[18],savedHigh:f[19],
          bounds:[[f[20],f[21]],[f[22],f[23]]],
          held:!!f[24],dragging:!!f[25],fine:!!f[26],range:!!f[27],disabled:!!f[28],
          active:f[30]?"band":f[29]?"high":"low",
          style:{thumb:f[31],track:f[32],refraction:f[33],tint:f[34],blur:f[35],elasticity:f[36],response:f[37],accent:f[38]}
        };
      },
      literal() {
        check();
        const cap=384,dst=alloc(cap);
        try {
          const n=api.sl_style(handle,dst,cap);
          if(!n || n>cap) throw new Error("Invalid slider style output");
          return decoder.decode(new Uint8Array(api.memory.buffer,dst,n));
        } finally { api.blood_free(dst,cap) }
      },
      close() {
        if(closed)return;
        closed=true;api.sl_close(handle);api.blood_free(ptr,size);
      }
    };
  };
}
