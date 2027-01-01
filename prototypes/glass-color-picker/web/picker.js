function mountOpal(host,options={}){
  const core=createOpal(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("form");
  const canvas=document.createElement("canvas");
  root.className="glint";form.className="glint-inputs";canvas.className="glint-ink";
  canvas.setAttribute("aria-hidden","true");
  form.setAttribute("aria-label",options.label||"Color and swatches");
  const events=new AbortController(),nodes=new Map();
  const listen=(node,event,fn,extra)=>node.addEventListener(event,fn,{...extra,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion:reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency:reduce)");
  const contrast=matchMedia("(prefers-contrast:more)");
  const fine=matchMedia("(hover:hover) and (pointer:fine)");
  const blank={naturalWidth:1,naturalHeight:1};
  let settings={...options},image=blank,src,art=new Image(),view,current,active=null;
  let closed=false,settingFocus=false,raf=0,last=0,composing=false;
  const live=document.createElement("div");
  live.className="opal-live";live.setAttribute("role","status");live.setAttribute("aria-atomic","true");
  art.hidden=true;root.classList.add("opal");root.append(art,canvas,form,live);host.append(root);
  const ink=sidebarInk(canvas,{
    "chevron.up.chevron.down":"M5 9L12 3L19 9M5 15L12 21L19 15",
    "plus":"M12 4V20M4 12H20","minus":"M4 12H20",
    "plus.circle":"M2 12a10 10 0 1 1 20 0a10 10 0 1 1-20 0M12 7V17M7 12H17",
    "checkmark":"M4 12L10 18L20 5",
    "arrow.uturn.backward":"M9 3L3 9L9 15M4 9H15a6 6 0 0 1 0 12H9",
    "doc.on.doc":"M8 4Q8 2 10 2H19Q21 2 21 4V14Q21 16 19 16H17M3 10Q3 8 5 8H13Q15 8 15 10V20Q15 22 13 22H5Q3 22 3 20Z",
    ...options.symbols
  });
  const surface=controlSurface(root,schedule,(renderer,error)=>{
    root.dataset.renderer=renderer;settings.onRenderer?.(renderer,error);
  },settings.renderer!=="canvas");
  function schedule(){
    if(!closed&&!raf)raf=requestAnimationFrame(paint);
  }
  function backdrop(url){
    if(src===url)return;
    src=url;
    function clear(){surface.image(null,()=>{image=blank;art.hidden=true})}
    if(!url){clear();return}
    const photo=new Image();
    photo.alt="";photo.draggable=false;photo.className="glint-photo";photo.crossOrigin="anonymous";
    photo.onload=()=>{
      if(closed||src!==url)return;
      surface.image(photo,()=>{
        if(closed||src!==url)return;
        art.replaceWith(photo);image=art=photo;
      });
    };
    photo.onerror=()=>{
      if(closed||src!==url)return;
      clear();settings.onImageError?.(url);
    };
    photo.src=url;
  }
  function resize(){
    if(closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    if(!width||!height)return;
    const rtl=settings.rtl??(getComputedStyle(host).direction==="rtl");
    const raw=settings.hinge??{};
    const hinge=rtl&&raw.w?sidebarBox(raw,{width,rtl}):raw;
    const scale=settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16);
    const next={width,height,rtl,hinge,scale,touch:settings.touch??!fine.matches};
    if(active!==null)cancel();
    root.dir=rtl?"rtl":"ltr";
    view=next;schedule();
  }
  function focus(id){
    const el=nodes.get(id);
    if(!el||el.disabled||closed)return;
    settingFocus=true;el.focus({preventScroll:true});settingFocus=false;
  }
  function input(t){
    const type=t.role==="slider"?"range":t.role==="textbox"?"text":"button";
    const el=document.createElement(type==="button"?"button":"input");
    el.type=type;
    if(type==="text"){
      el.dir="ltr";el.autocomplete="off";el.spellcheck=false;el.autocapitalize="off";
      el.setAttribute("autocorrect","off");el.enterKeyHint="done";el.maxLength=96;
    }
    el.dataset.id=t.id;el.dataset.kind=t.role;el.dataset.field=t.field;
    return el;
  }
  function sync(f){
    const seen=new Set(),inside=root.contains(document.activeElement);
    const state=current.snapshot;
    let index=0;
    settingFocus=true;
    for(const t of f.targets){
      let el=nodes.get(t.id);
      if(!el){el=input(t);nodes.set(t.id,el)}
      if(form.children[index]!==el)form.insertBefore(el,form.children[index]??null);
      index++;
      const b=sidebarBox(t.box,view);
      Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
      el.disabled=t.disabled;
      el.setAttribute("aria-label",t.label);
      if(t.role==="slider"){
        el.min=t.min;el.max=t.max;el.step="any";el.value=t.number;
        el.setAttribute("aria-valuetext",t.value);
        el.setAttribute("aria-orientation",t.id==="brightness"?"vertical":"horizontal");
      }else if(t.role==="toggle"){
        el.setAttribute("aria-pressed",String(t.selected));
        if(t.field==="mode")el.tabIndex=t.selected?0:-1;
      }else if(t.role==="textbox"){
        el.setAttribute("aria-invalid",String(state.invalid));
        if(!composing&&el.value!==t.value)el.value=t.value;
        el.style.fontSize=t.number+"px";
      }
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){el.remove();nodes.delete(id)}
    settingFocus=false;
    if(inside&&!settings.blocked?.()&&active===null&&f.focus&&document.activeElement!==nodes.get(f.focus))focus(f.focus);
  }
  const grade={saturation:1,gain:1,offset:0,warmth:0};
  function paint(now){
    raf=0;
    if(closed||!view)return;
    const ms=last?Math.min(100,Math.max(0,now-last)):16;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame:f,finish,ramps,snapshot}=current;
    backdrop(settings.image);
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    view.crop={x:0,y:0,width:view.width,height:view.height,image};
    surface.draw({...f,grade,ramps,sample:snapshot.sample},view,finish,scale);
    ink(f,view,scale);sync(f);
    last=f.moving||active!==null?now:0;
    if(f.moving)schedule();
    settings.onFrame?.(current);
  }
  let known=core.snapshot();
  function emit(name,detail,callback){
    root.dispatchEvent(new CustomEvent(name,{detail,bubbles:true}));
    callback?.(detail);
  }
  function send(kind,id="",x=0,y=0,now){
    const result=core.send(kind,id,x,y,now);
    schedule();
    if(result.message)live.textContent=result.message;
    if(result.action){
      const prev=known,state=core.snapshot();
      known=state;
      // A keyboard nudge and a new text selection can happen before the
      // next paint. Never replace a fresh selection with the previous frame.
      const editor=nodes.get("value");
      if(editor&&!composing&&!state.editing&&editor.value!==state.value)editor.value=state.value;
      const rgba=state.model.rgba;
      if(rgba!==prev.model.rgba)emit("colorinput",rgba,settings.onInput);
      if(state.palette_revision!==prev.palette_revision)emit("swatchchange",[...state.model.swatches],settings.onSwatches);
      else if(state.revision!==prev.revision)emit("colorchange",rgba,settings.onChange);
      settings.onAction?.({...result,...state});
    }
    return result;
  }
  function point(e){
    const b=root.getBoundingClientRect();
    const x=(e.clientX-b.left)*view.width/b.width,y=(e.clientY-b.top)*view.height/b.height;
    return [view.rtl?view.width-x:x,y,e.timeStamp/1000];
  }
  function release(){
    const id=active;
    active=null;delete root.dataset.drag;
    if(id!==null&&root.hasPointerCapture(id))root.releasePointerCapture(id);
  }
  function cancel(){
    release();send("cancel");
  }
  function blocked(){return closed||!current||!!settings.blocked?.()}
  listen(form,"submit",e=>e.preventDefault());
  // Chromium can run a range input's default touch handler even after
  // pointerdown has been canceled. Only the Blood rail owns that touch.
  // Keyboard and assistive technology keep the native input path.
  listen(form,"touchstart",e=>{
    if(!blocked()&&e.target.type==="range"&&e.touches.length===1&&e.cancelable)e.preventDefault();
  },{passive:false});
  listen(root,"pointerdown",e=>{
    if(blocked()||e.button!==0||!e.isPrimary)return;
    if(active!==null){cancel();return}
    const el=e.target.closest("[data-id]");
    if(!el||el.disabled)return;
    if(el.type==="text")return;
    e.preventDefault();
    if(el.dataset.id==="done"){
      send("finish");
      nodes.get("value")?.blur();
      return;
    }
    if(document.activeElement===nodes.get("value"))nodes.get("value").blur();
    focus(el.dataset.id);
    active=e.pointerId;root.setPointerCapture(active);root.dataset.drag=el.dataset.kind;
    send("down","",...point(e));
  });
  listen(root,"pointermove",e=>{
    if(blocked())return;
    if(active===e.pointerId)send("move","",...point(e));
    else if(active===null&&fine.matches&&e.pointerType==="mouse")send("hover","",...point(e));
  });
  listen(root,"pointerleave",()=>{if(active===null&&!closed)send("hover","",-1,-1)});
  listen(root,"pointerup",e=>{
    if(e.pointerId!==active)return;
    release();if(blocked())send("cancel");else send("up","",...point(e));
  });
  for(const name of ["pointercancel","lostpointercapture"])
    listen(root,name,e=>{if(active===e.pointerId)cancel()});
  // Pointer capture owns pointer commits. Native click/change handles
  // assistive technology and the browser's independent activation path.
  listen(form,"click",e=>{
    if(e.target.type==="text")return;
    if(blocked()||e.detail){e.preventDefault();return}
    if(e.target.tagName==="BUTTON")send("press",e.target.dataset.id);
  });
  listen(form,"change",e=>{
    const el=e.target;
    if(blocked()||el.disabled||active!==null)return;
    if(el.type==="range")send("set",el.dataset.id,el.valueAsNumber);
  });
  listen(form,"focusin",e=>{
    if(settingFocus||blocked())return;
    send("focus",e.target.dataset.id);
  });
  listen(form,"focusout",e=>{
    if(settingFocus||closed)return;
    if(e.target.type==="text"){
      if(composing){composing=false;send("edit",e.target.value)}
      send("finish");
    }
    if(!form.contains(e.relatedTarget))send("focus","");
  });
  listen(form,"compositionstart",()=>{composing=true});
  listen(form,"compositionend",e=>{composing=false;if(!blocked())send("edit",e.target.value)});
  listen(form,"input",e=>{
    if(e.target.type==="text"&&!blocked()&&!e.isComposing&&!composing)send("edit",e.target.value);
  });
  const keys={ArrowLeft:"left",ArrowRight:"right",ArrowDown:"down",ArrowUp:"up",Home:"home",End:"end",
    PageUp:"pageup",PageDown:"pagedown",Enter:"enter"," ":"space",Escape:"escape",Delete:"delete",Backspace:"delete"};
  listen(form,"keydown",e=>{
    if(blocked()||e.altKey||e.isComposing||composing)return;
    if(e.target.type==="text"){
      if(e.key==="Enter"||e.key==="Escape"){
        e.preventDefault();send("finish","",+(e.key==="Escape"));e.target.blur();send("focus","format");focus("format");
      }
      return;
    }
    if(e.metaKey||e.ctrlKey){
      const cmd={z:e.shiftKey?"redo":"undo",y:"redo",c:"copy",s:"save"}[e.key.toLowerCase()];
      if(cmd){e.preventDefault();if(!e.repeat)send("key",cmd)}
      return;
    }
    let key=keys[e.key];
    if(e.key==="Tab"&&active!==null)cancel();
    if(!key)return;
    e.preventDefault();
    if(e.repeat&&["enter","space","delete"].includes(key))return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(active!==null)cancel();
    if(!core.snapshot().focus)core.send("focus",e.target.dataset.id);
    send("key",key);
  });
  let previousWheel=0;
  listen(form,"wheel",e=>{
    if(blocked()||e.ctrlKey||e.target.type!=="range"||!e.deltaY||active!==null)return;
    e.preventDefault();
    if(previousWheel&&e.timeStamp-previousWheel<48)return;
    previousWheel=e.timeStamp;
    send("adjust",e.target.dataset.id,e.deltaY<0?1:-1);
  },{passive:false});
  listen(window,"blur",()=>{release();send("suspend")});
  listen(document,"visibilitychange",()=>{if(document.hidden){release();send("suspend")}else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus(id){send("focus",id);focus(id)},
    snapshot(){return core.snapshot()},
    configure(style={}){core.configure(style);schedule()},
    replace(model){core.replace(model);known=core.snapshot();release();schedule()},
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
