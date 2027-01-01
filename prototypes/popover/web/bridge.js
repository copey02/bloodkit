// One import-free module. Each mounted panel owns its handle and scratch space.
function panelEngine(bytes) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const decoder = new TextDecoder();
  const phases = ["down", "move", "up", "cancel"];
  return () => {
    const size = 512;
    const ptr = api.blood_alloc(size, 16) >>> 0;
    if (!ptr) throw new Error("Cannot allocate frame");
    const h = api.fp_open();
    if (!h) { api.blood_free(ptr, size); throw new Error("Cannot create panel") }
    let closed = false;
    const check = () => { if (closed) throw new Error("Panel is closed") };
    const floats = n => new Float32Array(api.memory.buffer, ptr, n);
    function text(code=0,index=0) {
      check();
      const n = api.fp_text(h,code,index,ptr,size);
      if (!n) throw new Error("No panel text");
      return decoder.decode(new Uint8Array(api.memory.buffer,ptr,n));
    }
    function action(code,index=0) {
      check();
      return Number.isInteger(index) && index >= 0 && index <= 3 && !!api.fp_action(h,code,index);
    }
    function read(guide) {
      const a = floats(guide ? 68 : 20);
      const box = i => ({x:a[i],y:a[i+1],w:a[i+2],h:a[i+3]});
      const f = {moving:!!a[0],held:!!a[1],dragging:!!a[2],detent:a[3],side:a[4],offset:a[5],
        arrow:a[6],radius:a[7],progress:a[8],tension:a[9],opacity:a[10],drawer:!!a[11],
        heights:[a[12],a[13],a[14]],bottom:a[15],body:box(16)};
      if (guide) Object.assign(f,{
        active:a[20],saved:a[21],scale:a[22],buttons:a[23],horizontal:!!a[24],
        pins:[box(25),box(29),box(33)],handle:box(37),heading:box(41),save:box(45),
        close:box(49),details:box(53),next:box(57),rows:box(61),rowAlpha:[a[65],a[66],a[67]]
      });
      return f;
    }
    const flags = v => +!!v.compact | (+!!v.reduced<<1);
    return {
      configure({mode=0,side=0,material=0,tint=-1,blur=-1,refraction=.92,liquid=.8,
                 width=300,drawerWidth=436,radius=29,arrow=12,inset=12,accent=0x286DBF}={}) {
        check();
        if (!api.fp_style(h,mode,side,material,tint,blur,refraction,liquid,width,drawerWidth,radius,arrow,inset,accent))
          throw new Error("Cannot configure panel");
      },
      preset(material) {
        check();
        api.fp_preset(material,ptr,2);
        const [tint,blur] = floats(2);
        return {material,tint:Math.round(tint*1000)/1000,blur};
      },
      literal:()=>text(),
      stop:i=>({title:text(1,i),distance:text(2,i),caption:text(3,i)}),
      input(phase,y,ms) {
        check();
        const code = phases.indexOf(phase);
        if (code < 0) throw new TypeError("Invalid pointer phase");
        return !!api.fp_input(h,code,y,ms);
      },
      show:d=>action(0,d), step:up=>action(up?2:1),
      pick:i=>action(3,i), next:()=>action(4), save:()=>action(5), details:()=>action(6),
      glass(luma,dark,opaque) {
        check();
        if (!api.fp_glass(h,luma,+!!dark | (+!!opaque<<1),ptr,8)) throw new Error("Cannot resolve glass");
        return floats(8).slice();
      },
      frame(v, anchor, [peek=104,medium=168,full=336]=[], ms=0) {
        check();
        if (!api.fp_frame(h,v.width,v.height,flags(v),ms,anchor.x,anchor.y,anchor.w||0,
                        anchor.h||0,peek,medium,full,ptr,20)) throw new Error("Cannot measure panel");
        return read(false);
      },
      guide(v,photo={},ms=0) {
        check();
        if (!api.fp_guide(h,v.width,v.height,flags(v),ms,photo.left||0,photo.top||0,
                        photo.width||0,photo.height||0,v.scale||1,ptr,68)) throw new Error("Cannot measure trail");
        return read(true);
      },
      close() {
        if (closed) return;
        closed=true; api.fp_close(h); api.blood_free(ptr,size);
      }
    };
  };
}
