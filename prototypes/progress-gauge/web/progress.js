function mountHalo(host,options={}){
  const core=createHalo(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("div");
  const canvas=document.createElement("canvas");
  root.className="halo";form.className="halo-inputs";canvas.className="halo-ink";
  canvas.setAttribute("aria-hidden","true");
  const live=document.createElement("span");
  live.className="halo-live";live.setAttribute("role","status");live.setAttribute("aria-atomic","true");
  if(!options.model){form.setAttribute("role","group");form.setAttribute("aria-label",options.label||"Downlink")}
  const events=new AbortController(),nodes=new Map();
  const listen=(node,event,fn,extra)=>node.addEventListener(event,fn,{...extra,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion:reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency:reduce)");
  const contrast=matchMedia("(prefers-contrast:more)");
  const fine=matchMedia("(hover:hover) and (pointer:fine)");
  const blank={naturalWidth:1,naturalHeight:1};
  let settings={...options},image=blank,src,art=new Image(),view,current,active=null;
  let closed=false,settingFocus=false,raf=0,last=0;
  const neutral="data:image/svg+xml,"+encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"><rect width="2" height="2" fill="#101722"/></svg>');
  art.hidden=true;root.append(art,canvas,form,live);host.append(root);
  const ink=sidebarInk(canvas,{
    "play.fill":"M5 3.8Q5 1.8 7 3L21 11Q22.5 12 21 13L7 21Q5 22.2 5 20.2Z",
    "pause.fill":"M5 3H10V21H5ZM14 3H19V21H14Z",
    "forward.end.fill":"M2 3L17 12L2 21ZM18 3H22V21H18Z",
    "wifi.slash":"M1 8Q3 6 5 6M9 5Q17 3 23 8M5 12Q7 10 10 10M14 10Q17 10 19 12M8 16Q12 13 16 16M12 20H12.2M2 2L22 22",
    "antenna.radiowaves.left.and.right":"M12 11V22M12 11H12.2M8 7Q4 11 8 15M16 7Q20 11 16 15M5 4Q-2 11 5 18M19 4Q26 11 19 18",
    "exclamationmark":"M12 3V14M12 20V20.5",
    "circle.dotted":"M12 2H12.2M12 22H12.2M2 12H2.2M22 12H22.2M5 5H5.2M19 19H19.2M5 19H5.2M19 5H19.2",
    cloud:"M6 19A4.5 4.5 0 0 1 5 10A6.5 6.5 0 0 1 17.6 9A5 5 0 0 1 18 19Z",
    "arrow.counterclockwise":"M3.5 10a8.6 8.6 0 1 1 1.3 7.4M3.5 3.6V10H10",
    "sun.max":"M17 12A5 5 0 1 1 7 12A5 5 0 1 1 17 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6.3 6.3M17.7 17.7L20 20M4 20L6.3 17.7M17.7 6.3L20 4",
    checkmark:"M3.8 12.1L9.7 18.2L20.7 5.3",
    ...options.symbols
  });
  const surface=haloSurface(root,schedule,(renderer,error)=>{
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
    photo.alt="";photo.draggable=false;photo.className="halo-photo";photo.crossOrigin="anonymous";
    photo.hidden=url===neutral;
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
    if(!width||!height){
      if(active!==null)cancel();
      view=null;last=0;return;
    }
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
    const el=document.createElement(t.role==="progress"?"div":t.role==="radio"?"input":"button");
    el.dataset.id=t.id;el.dataset.kind=t.role;
    if(t.role==="progress"){
      el.setAttribute("role","progressbar");
    }else if(t.role==="radio"){
      el.type="radio";el.name=group;
    }else el.type="button";
    return el;
  }
  const group="halo-"+Math.random().toString(36).slice(2);
  function sync(f){
    const seen=new Set(),inside=root.contains(document.activeElement);
    settingFocus=true;
    for(const [index,t] of f.targets.entries()){
      let el=nodes.get(t.id);
      if(!el||el.dataset.kind!==t.role){
        el?.remove();el=input(t);nodes.set(t.id,el);
      }
      if(form.children[index]!==el)form.insertBefore(el,form.children[index]??null);
      const b=sidebarBox(t.box,view);
      Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
      el.setAttribute("aria-label",t.label);
      if(t.role==="progress"){
        if(t.busy)el.removeAttribute("aria-valuenow");
        else el.setAttribute("aria-valuenow",String(Math.round(t.number*100)));
        el.setAttribute("aria-valuetext",t.value);
      }else{
        el.disabled=t.disabled;
        el.title=t.label;
        if(t.role==="radio"){
          el.checked=t.selected;el.tabIndex=t.selected?0:-1;
          el.setAttribute("aria-description",t.value);
        }
      }
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){el.remove();nodes.delete(id)}
    settingFocus=false;
    if(f.message)live.textContent=f.message;
    if(inside&&!settings.blocked?.()&&active===null&&f.focus&&document.activeElement!==nodes.get(f.focus))focus(f.focus);
  }
  function paint(now){
    raf=0;
    if(closed||!view||document.hidden){last=0;return}
    // Let the style editor repaint the preview without advancing the transfer.
    const paused=settings.blocked?.();
    const ms=paused?0:last?Math.min(60000,Math.max(0,now-last)):16;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame:f,finish,file}=current;
    backdrop(settings.image||settings.images?.[file]||neutral);
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    view.crop={x:0,y:0,width:view.width,height:view.height,image};
    surface.draw(f,view,finish,scale);
    ink(f,view,scale);sync(f);
    last=!paused&&(f.moving||active!==null)?now:0;
    if(f.moving&&!paused)schedule();
    settings.onFrame?.(current);
  }
  function send(kind,id="",x=0,y=0,now){
    const result=core.send(kind,id,x,y,now);
    schedule();
    if(result.action&&!result.action.startsWith(":"))settings.onChange?.(result);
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
  function blocked(){return closed||!current||!view||!!settings.blocked?.()}
  listen(root,"pointerdown",e=>{
    if(blocked()||e.button!==0||!e.isPrimary)return;
    if(active!==null){cancel();return}
    const el=e.target.closest("[data-id]");
    if(!el||el.disabled||el.dataset.kind==="progress")return;
    e.preventDefault();focus(el.dataset.id);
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
    if(blocked()||e.detail){e.preventDefault();return}
    if(e.target.tagName==="BUTTON")send("press",e.target.dataset.id);
  });
  listen(form,"change",e=>{
    const el=e.target;
    if(blocked()||el.disabled||active!==null)return;
    if(el.type==="radio")send("press",el.dataset.id);
  });
  listen(form,"focusin",e=>{if(!settingFocus&&!blocked())send("focus",e.target.dataset.id)});
  listen(form,"focusout",e=>{
    if(!settingFocus&&!closed&&!form.contains(e.relatedTarget))send("focus","");
  });
  const keys={ArrowLeft:"left",ArrowRight:"right",ArrowDown:"down",ArrowUp:"up",Home:"home",End:"end",
    PageUp:"pageup",PageDown:"pagedown",Enter:"enter"," ":"space",Escape:"escape"};
  listen(form,"keydown",e=>{
    if(blocked()||e.altKey||e.metaKey||e.ctrlKey)return;
    let key=keys[e.key];
    if(e.key==="Tab"&&active!==null)cancel();
    if(!key)return;
    e.preventDefault();
    if(e.repeat&&(key==="space"||key==="enter"))return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(active!==null)cancel();
    core.send("focus",e.target.dataset.id);
    send("key",key);
  });
  listen(window,"blur",()=>{release();send("suspend")});
  listen(document,"visibilitychange",()=>{if(document.hidden){last=0;release();send("suspend")}else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus(id){send("focus",id);focus(id)},
    set(value,state="active"){core.set(value,state);schedule()},
    update(model){core.update(model);schedule()},
    configure(style={}){core.configure(style);schedule()},
    viewport(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
