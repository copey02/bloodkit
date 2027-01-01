// A handle owns all state. A frame is a snapshot, safe across Wasm calls.
const noDate=-1000000;
function pickerEngine(bytes) {
  const api=new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const decoder=new TextDecoder();
  const actions=["open","cancel","apply","clear","today","months","page","move","edge","activate","choose"];
  const phases=["down","move","up","cancel","hover"];
  const integer=n=>Number.isInteger(n) && (n|0)===n;
  function snapshot(a) {
    const box=i=>({x:a[i],y:a[i+1],w:a[i+2],h:a[i+3]});
    const span=i=>({start:a[i],end:a[i+1]});
    const page=i=>({
      month:a[i],months:!!a[i+1],
      cells:Array.from({length:a[i+2]},(_,index)=>{
        const k=i+3+6*index;
        return {date:a[k],flags:a[k+1],rect:box(k+2)};
      })
    });
    return {
      opened:!!a[0],pending:!!a[1],moving:!!a[2],previous:a[3]?page(320):null,progress:a[4],direction:a[5],
      range:!!a[6],focus:a[7],today:a[8],index:a[9],value:span(10),draft:span(12),shown:span(14),
      canPrev:!!a[16],canNext:!!a[17],canToday:!!a[18],scale:a[19],radius:a[20],wide:!!a[21],
      monday:!!a[22],held:!!a[23],dragging:!!a[24],body:box(28),heading:box(32),prev:box(36),
      next:box(40),todayButton:box(44),clear:box(48),apply:box(52),weekdays:box(56),grid:box(60),page:page(64)
    };
  }
  return (today,range=false)=>{
    if (!integer(today)) throw new TypeError("Expected an integer civil day");
    const size=576*4,ptr=api.blood_alloc(size,16)>>>0;
    if (!ptr) throw new Error("Cannot allocate picker frame");
    const h=api.dp_open(today,range);
    if (!h) { api.blood_free(ptr,size); throw new Error("Cannot create date picker") }
    let closed=false;
    function check() { if (closed) throw new Error("Picker is closed") }
    const floats=n=>new Float32Array(api.memory.buffer,ptr,n);
    return {
      value(start=noDate,end=start) {
        check();
        return integer(start) && integer(end) && !!api.dp_value(h,start,end);
      },
      limit(low,high) {
        check();
        return integer(low) && integer(high) && !!api.dp_limit(h,low,high);
      },
      act(name,arg=0,keyboard=false) {
        check();
        const code=actions.indexOf(name);
        if (code<0) throw new TypeError("Unknown calendar action");
        return integer(arg) && !!api.dp_action(h,code,arg,keyboard);
      },
      input(phase,v,x,y,touch=false) {
        check();
        const code=phases.indexOf(phase);
        if (code<0) throw new TypeError("Unknown pointer phase");
        return !!api.dp_input(h,code,v.width,v.height,v.scale??1,x,y,touch);
      },
      configure({material=0,tint=-1,blur=-1,refraction=.92,liquid=.8,radius=32,width=354,
                 roundness=1,accent=0x006AE3,monday=false}={}) {
        check();
        if (!api.dp_configure(h,material,tint,blur,refraction,liquid,radius,width,roundness,accent,monday))
          throw new Error("Cannot configure date picker");
      },
      literal() {
        check();
        const n=api.dp_style(h,ptr,size);
        if (!n) throw new Error("Cannot read date picker style");
        return decoder.decode(new Uint8Array(api.memory.buffer,ptr,n));
      },
      glass(luma,dark,opaque) {
        check();
        if (!api.dp_glass(h,luma,+!!dark | (+!!opaque<<1),ptr,11)) throw new Error("Cannot resolve glass");
        const a=floats(11);
        return {uniforms:a.slice(0,8),darkAccentInk:!!a[8],tint:Math.round(a[9]*1000)/1000,blur:a[10]};
      },
      frame(v,ms=0) {
        check();
        if (!api.dp_frame(h,v.width,v.height,v.scale??1,ms,!!v.reduced,ptr,576))
          throw new Error("Cannot read picker frame");
        return snapshot(floats(576));
      },
      close() {
        if (closed) return;
        closed=true; api.dp_close(h); api.blood_free(ptr,size);
      }
    };
  };
}
