function mountHarbor(host,options={}){
  const core=createHarbor(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("div");
  const canvas=document.createElement("canvas");
  root.className="glint harbor";form.className="glint-inputs";canvas.className="glint-ink";
  canvas.setAttribute("aria-hidden","true");
  form.setAttribute("aria-label",options.label||"Document tabs");
  const events=new AbortController(),nodes=new Map();
  const listen=(node,event,fn,extra)=>node.addEventListener(event,fn,{...extra,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion:reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency:reduce)");
  const contrast=matchMedia("(prefers-contrast:more)");
  const fine=matchMedia("(hover:hover) and (pointer:fine)");
  const blank={naturalWidth:1,naturalHeight:1};
  let settings={...options},image=blank,src,art=new Image(),view,current,active=null;
  let closed=false,settingFocus=false,raf=0,last=0,previous="";
  const svgNS="http://www.w3.org/2000/svg";
  const svg=document.createElementNS(svgNS,"svg"),filter=document.createElementNS(svgNS,"filter");
  const matrix=document.createElementNS(svgNS,"feColorMatrix");
  filter.id="harbor-"+Math.random().toString(36).slice(2);
  filter.setAttribute("color-interpolation-filters","sRGB");
  matrix.setAttribute("type","matrix");filter.append(matrix);svg.append(filter);
  svg.setAttribute("aria-hidden","true");svg.setAttribute("width","0");svg.setAttribute("height","0");
  art.hidden=true;root.append(svg,art,canvas,form);host.append(root);
  const pin="M8 3H16L15 6V11L19 15H5L9 11V6ZM12 15V22";
  const ink=sidebarInk(canvas,{
    "square.on.square":"M4.7 8.5H12.7Q15.5 8.5 15.5 11.3V19.3Q15.5 22 12.7 22H4.7Q2 22 2 19.3V11.3Q2 8.5 4.7 8.5ZM8.5 5V4.5Q8.5 2 11 2H19Q22 2 22 5V13Q22 15.5 19.5 15.5H19",
    "sun.max":"M17 12A5 5 0 1 1 7 12A5 5 0 1 1 17 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6.3 6.3M17.7 17.7L20 20M4 20L6.3 17.7M17.7 6.3L20 4",
    "speaker.wave.2":"M2 8H6L12 3V21L6 16H2ZM15 8Q19 12 15 16M18 5Q25 12 18 19",
    "speaker.slash":"M2 8H6L12 3V21L6 16H2ZM16 9L22 15M16 15L22 9",
    "arrow.left":"M21 12H3M10 5L3 12L10 19","arrow.right":"M3 12H21M14 5L21 12L14 19",
    "pin.fill":pin+"M10 5H14V13H10ZM12 5V13",pin,
    doc:"M5 2H14L20 8V22H5ZM14 2V8H20",plus:"M3 12H21M12 3V21",checkmark:"M3 13L9 19L21 5",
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
    photo.style.filter="url(#"+filter.id+")";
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
  const mode=matchMedia("(prefers-color-scheme:dark)");
  function resize(){
    if(closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    if(!width||!height)return;
    const rtl=settings.rtl??(getComputedStyle(host).direction==="rtl");
    const raw=settings.hinge??{};
    const hinge=rtl&&raw.w?sidebarBox(raw,{width,rtl}):raw;
    const scale=settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16);
    const next={width,height,rtl,hinge,scale,dark:settings.dark??mode.matches,touch:settings.touch??!fine.matches};
    if(active!==null)cancel();
    root.dir=rtl?"rtl":"ltr";
    view=next;schedule();
  }
  function focus(id){
    const el=nodes.get(id);
    if(!el||el.disabled||closed)return;
    settingFocus=true;el.focus({preventScroll:true});settingFocus=false;
  }
  const status=document.createElement("div"),tabs=document.createElement("div");
  status.className="harbor-live";status.setAttribute("role","status");root.append(status);
  tabs.setAttribute("role","tablist");tabs.setAttribute("aria-label",settings.label||"Documents");
  form.append(tabs);
  let requestFocus="",revision=0;
  function sync(frame){
    const panel=frame.panel,seen=new Set(),hadFocus=form.contains(document.activeElement);
    const modal=frame.menu||!!frame.pending;
    settingFocus=true;
    tabs.hidden=modal||!frame.active;
    form.setAttribute("role",frame.pending?"alertdialog":frame.menu?"dialog":"group");
    if(modal)form.setAttribute("aria-modal","true");else form.removeAttribute("aria-modal");
    form.setAttribute("aria-label",frame.pending?"Discard unsaved changes?":frame.menu?"Open tabs":settings.label||"Document tabs");
    let item=0,button=1;
    for(const t of panel.targets){
      const tab=t.role==="tab",container=tab?tabs:form;
      const index=tab?item++:button++;
      let el=nodes.get(t.id);
      if(!el){
        el=document.createElement("button");el.type="button";
        el.dataset.id=t.id;el.dataset.kind=t.role;
        if(tab)el.setAttribute("role","tab");
        nodes.set(t.id,el);
      }
      if(container.children[index]!==el)container.insertBefore(el,container.children[index]??null);
      const box=sidebarBox(t.box,view);
      Object.assign(el.style,{left:box.x+"px",top:box.y+"px",width:box.w+"px",height:box.h+"px"});
      el.disabled=t.disabled;el.setAttribute("aria-label",t.label);
      if(tab){
        el.tabIndex=t.selected?0:-1;
        el.setAttribute("aria-selected",String(t.selected));
      }else if(t.role==="option"||t.id.startsWith("pin:")||t.id==="tool:favorite"){
        el.setAttribute("aria-pressed",String(t.selected));
      }
      if(t.id===":menu")el.setAttribute("aria-haspopup","dialog");
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){el.remove();nodes.delete(id)}
    settingFocus=false;
    const target=requestFocus||(hadFocus?panel.focus:"");
    if(target&&!blocked()&&active===null&&document.activeElement!==nodes.get(target))focus(target);
    if(active===null)requestFocus="";
  }
  function paint(now){
    raf=0;
    if(closed||!view)return;
    const ms=last?Math.min(100,Math.max(0,now-last)):16;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame,finish,grade}=current,f=frame.panel;
    revision=f.revision;
    backdrop(typeof settings.image==="function"?settings.image(current):settings.image);
    root.dataset.mode=view.dark?"dark":"light";
    root.dataset.modal=frame.pending?"confirm":frame.menu?"menu":"";
    const caption=frame.layout.caption;
    root.style.setProperty("--shade",Math.max(0,caption.y-96)+"px");
    root.toggleAttribute("data-photo",!!current.photo);
    const values=glintMatrix(grade).join(" ");
    if(previous!==values){matrix.setAttribute("values",values);previous=values}
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    view.crop={x:0,y:0,width:view.width,height:view.height,image};
    surface.draw({...f,grade},view,finish,scale);
    ink(f,view,scale);sync(frame);
    last=f.moving||active!==null?now:0;
    if(f.moving)schedule();
    settings.onFrame?.(current);
  }
  function send(kind,id="",x=0,y=0,time){
    if(closed)return;
    const result=core.send(kind,id,x,y,time);
    const {action,message}=result;
    if(message)status.textContent=message;
    if(action&&result.focus)requestFocus=result.focus;
    if(kind==="focus"&&!id)requestFocus="";
    schedule();
    if(revision!==result.revision){
      revision=result.revision;
      settings.onChange?.(core.snapshot(),result);
    }
    if(action)settings.onAction?.(result);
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
  listen(root,"pointerdown",e=>{
    if(blocked())return;
    if(active!==null){cancel();return}
    if(!e.isPrimary)return;
    const el=e.target.closest("[data-id]");
    if(!el&&!root.dataset.modal)return;
    if(e.button===1){e.preventDefault();send("middle","",...point(e));return}
    if(e.button!==0||el?.disabled)return;
    e.preventDefault();
    if(el)focus(el.dataset.id);
    active=e.pointerId;root.setPointerCapture(active);
    root.dataset.drag=el?.dataset.kind||"outside";
    send("down","",...point(e));
  });
  listen(root,"auxclick",e=>{if(e.button===1)e.preventDefault()});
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
  for(const name of ["pointercancel","lostpointercapture"])listen(root,name,e=>{if(active===e.pointerId)cancel()});
  // Captured pointers commit once on release. Accessibility activations
  // and independent keyboard clicks arrive without a click count.
  listen(form,"click",e=>{
    if(blocked()||e.detail){e.preventDefault();return}
    if(e.target.tagName==="BUTTON")send("press",e.target.dataset.id);
  });
  listen(form,"focusin",e=>{if(!settingFocus&&!blocked())send("focus",e.target.dataset.id)});
  listen(form,"focusout",e=>{if(!settingFocus&&!closed&&!form.contains(e.relatedTarget))send("focus","")});
  const arrows={ArrowLeft:"left",ArrowRight:"right",ArrowDown:"down",ArrowUp:"up",Home:"home",End:"end",
    PageUp:"pageup",PageDown:"pagedown",Enter:"enter"," ":"space",Escape:"escape"};
  listen(settings.globalKeys?window:form,"keydown",e=>{
    if(blocked()||e.defaultPrevented||e.isComposing||e.altKey)return;
    let key=arrows[e.key];
    const command=e.metaKey||e.ctrlKey;
    if(command){
      const k=e.key.toLowerCase();
      if(e.ctrlKey&&k==="tab")key=e.shiftKey?"previous":"next";
      else if(!e.shiftKey&&/^[1-9]$/.test(k))key=k;
      else if(e.shiftKey)key=k==="g"?"style":null;
      else key=({t:"new",w:"close",s:"save"})[k];
    }else if(e.key==="Tab"&&root.dataset.modal)key=e.shiftKey?"backtab":"tab";
    else if(e.key==="Tab"&&active!==null)cancel();
    if(!key)return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(e.shiftKey&&(key==="left"||key==="right"))key=key==="left"?"earlier":"later";
    e.preventDefault();
    if(e.repeat&&(key==="space"||key==="enter"||command))return;
    if(active!==null)cancel();
    if(e.target.dataset?.id&&!requestFocus)core.send("focus",e.target.dataset.id);
    send("key",key);
  });
  listen(window,"blur",()=>{release();send("suspend")});
  listen(document,"visibilitychange",()=>{if(document.hidden){release();send("suspend")}else resize()});
  for(const query of [reduced,opaque,contrast,fine,mode])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus(id){send("focus",id);focus(id)},
    snapshot:()=>core.snapshot(),
    configure(style={}){core.configure(style);schedule()},
    replace(model){core.replace(model);release();requestFocus="";schedule()},
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
