function mountLedger(host,options={}){
  const core=createLedger(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("form");
  const canvas=document.createElement("canvas");
  root.className="glint ledger";form.className="glint-inputs";form.noValidate=true;canvas.className="glint-ink";
  canvas.setAttribute("aria-hidden","true");
  form.setAttribute("aria-label",options.label||options.model?.title||"Settings");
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
  filter.id="ledger-"+Math.random().toString(36).slice(2);
  filter.setAttribute("color-interpolation-filters","sRGB");
  matrix.setAttribute("type","matrix");filter.append(matrix);svg.append(filter);
  svg.setAttribute("aria-hidden","true");svg.setAttribute("width","0");svg.setAttribute("height","0");
  art.hidden=true;root.append(svg,art,canvas,form);host.append(root);
  const ink=sidebarInk(canvas,{
    "sun.max":"M17 12A5 5 0 1 1 7 12A5 5 0 1 1 17 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6.3 6.3M17.7 17.7L20 20M4 20L6.3 17.7M17.7 6.3L20 4",
    "speaker.wave.2":"M2 8H6L12 3V21L6 16H2ZM15 8Q19 12 15 16M18 5Q25 12 18 19",
    "moon":"M20.5 15.3A9 9 0 0 1 8.7 3.5A9.2 9.2 0 1 0 20.5 15.3Z",
    "battery.75percent":"M4 6H17Q19 6 19 8V16Q19 18 17 18H4Q2 18 2 16V8Q2 6 4 6ZM22 10V14M5.5 9.5V14.5M8.5 9.5V14.5M11.5 9.5V14.5",
    "person":"M16 7A4 4 0 1 1 8 7A4 4 0 1 1 16 7M4 21Q4 14 12 14Q20 14 20 21Z",
    "magnifyingglass":"M17 10A7 7 0 1 1 3 10A7 7 0 1 1 17 10M15 15L21.5 21.5",
    "xmark.circle.fill":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M9 9L15 15M9 15L15 9",
    "exclamationmark.circle":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 7V13M12 17V17.1",
    "arrow.uturn.backward":"M10 4L3.5 10L10 16M4 10H15A6 5.5 0 0 1 15 21H12",
    "plus":"M4 12H20M12 4V20",minus:"M4 12H20",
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
  const status=document.createElement("div");
  status.className="ledger-live";status.setAttribute("role","status");root.append(status);
  const composing=new WeakSet();
  let requestFocus="",revision=0;
  function editor(el){return el?.type==="search"||el?.type==="text"}
  function node(t){
    const el=document.createElement(t.role==="button"?"button":"input");
    el.type=({slider:"range",radio:"radio",switch:"checkbox",button:"button",search:"search",field:"text"})[t.role];
    el.dataset.id=t.id;el.dataset.kind=t.role;
    if(t.role==="switch")el.setAttribute("role","switch");
    if(t.role==="radio")el.name="ledger-"+t.field;
    if(editor(el)){
      el.spellcheck=false;el.autocomplete="off";el.enterKeyHint=el.type==="search"?"search":"done";
      el.setAttribute("data-1p-ignore","true");
    }
    return el;
  }
  function sync(f){
    const panel=f.panel,seen=new Set(),hadFocus=form.contains(document.activeElement);
    const built=new Map(f.fields.map(e=>[e.id,e]));
    settingFocus=true;
    for(const [index,t] of panel.targets.entries()){
      let el=nodes.get(t.id);
      if(!el||el.dataset.kind!==t.role){
        el?.remove();el=node(t);nodes.set(t.id,el);
      }
      if(form.children[index]!==el)form.insertBefore(el,form.children[index]??null);
      const b=sidebarBox(t.box,view);
      Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
      el.disabled=t.disabled;el.setAttribute("aria-label",t.label);
      const field=built.get(t.id);
      if(field){
        const r=sidebarBox(field.box,view);
        el.style.padding=[r.y-b.y,b.x+b.w-r.x-r.w,b.y+b.h-r.y-r.h,r.x-b.x].map(v=>Math.max(0,v)+"px").join(" ");
        el.style.fontSize=Math.max(16,field.size)+"px";
        if(!composing.has(el)&&el.value!==field.text)el.value=field.text;
        el.placeholder=field.hint;el.required=field.required;
        el.setAttribute("aria-invalid",String(!!field.issue));
        if(field.issue)el.setAttribute("aria-description",field.issue);else el.removeAttribute("aria-description");
      }else if(t.role==="slider"){
        el.min=t.min;el.max=t.max;el.step=t.steps?(t.max-t.min)/t.steps:"any";
        el.value=t.number;el.setAttribute("aria-valuetext",t.value);
      }else if(el.type==="radio"||el.type==="checkbox"){
        el.checked=t.selected;
        if(el.type==="radio"){el.tabIndex=t.selected?0:-1;el.setAttribute("aria-description",t.value)}
      }else if(t.id.startsWith(":section:")){
        el.setAttribute("aria-pressed",String(t.selected));
      }
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){el.remove();nodes.delete(id)}
    settingFocus=false;
    const target=requestFocus||(hadFocus?panel.focus:"");
    if(target&&!blocked()&&active===null&&document.activeElement!==nodes.get(target))focus(target);
    requestFocus="";
  }
  function paint(now){
    raf=0;
    if(closed||!view)return;
    const ms=last?Math.min(100,Math.max(0,now-last)):16;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame,finish,grade}=current,f=frame.panel;
    backdrop(settings.image);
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
    const result=core.send(kind,id,x,y,time);
    const {action,message}=result;
    if(message)status.textContent=message;
    if(action==="invalid"||action==="focus")requestFocus=result.focus;
    if(action==="section"||action==="page"||action==="sections")requestFocus="";
    schedule();
    if(revision!==result.revision){
      revision=result.revision;
      settings.onCommit?.(core.snapshot().saved,result);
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
    if(blocked()||e.button!==0||!e.isPrimary)return;
    if(active!==null){cancel();return}
    const el=e.target.closest("[data-id]");
    if(!el||el.disabled||editor(el))return;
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
    if(editor(e.target))return;
    if(blocked()||e.detail){e.preventDefault();return}
    if(e.target.tagName==="BUTTON")send("press",e.target.dataset.id);
  });
  listen(form,"change",e=>{
    const el=e.target;
    if(blocked()||el.disabled||editor(el)||active!==null)return;
    if(el.type==="range")send("set",el.dataset.id,el.valueAsNumber);
    else if(el.type==="radio")send("press",el.dataset.id);
    else send("set",el.dataset.id,+el.checked);
  });
  function changed(el){
    if(!blocked()&&editor(el)&&!composing.has(el))send("edit",{id:el.dataset.id,text:el.value});
  }
  listen(form,"compositionstart",e=>composing.add(e.target));
  listen(form,"input",e=>{if(!e.isComposing)changed(e.target)});
  listen(form,"compositionend",e=>{composing.delete(e.target);changed(e.target)});
  listen(form,"focusin",e=>{if(!settingFocus&&!blocked())send("focus",e.target.dataset.id)});
  listen(form,"focusout",e=>{
    if(!settingFocus&&!closed&&editor(e.target))send("blur",e.target.dataset.id);
    if(!settingFocus&&!closed&&!form.contains(e.relatedTarget))send("focus","");
  });
  listen(form,"submit",e=>{e.preventDefault();if(!blocked())send("key","apply")});
  const keys={ArrowLeft:"left",ArrowRight:"right",ArrowDown:"down",ArrowUp:"up",Home:"home",End:"end",
    PageUp:"pageup",PageDown:"pagedown",Enter:"enter"," ":"space",Escape:"escape"};
  listen(settings.globalKeys?window:form,"keydown",e=>{
    if(blocked()||e.defaultPrevented||e.isComposing||composing.has(e.target)||e.altKey)return;
    const edit=editor(e.target),meta=e.metaKey||e.ctrlKey;
    let key=keys[e.key];
    if(meta){
      if(e.key.toLowerCase()==="f")key="search";
      else if(e.key==="Enter"||e.key.toLowerCase()==="s")key="apply";
      else if(e.key.toLowerCase()==="z"&&!edit&&!e.shiftKey)key="undo";
      else return;
    }else if(!edit&&e.key==="/")key="search";
    else if(edit&&key!=="enter"&&key!=="escape")return;
    if(e.key==="Tab"&&active!==null)cancel();
    if(!key)return;
    e.preventDefault();
    if(e.repeat&&(key==="space"||key==="enter"||meta))return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(active!==null)cancel();
    if(e.target.dataset?.id)core.send("focus",e.target.dataset.id);
    const result=send("key",key);
    if(edit&&!result.focus)e.target.blur();
  });
  listen(window,"blur",()=>{release();send("suspend")});
  listen(document,"visibilitychange",()=>{if(document.hidden){release();send("suspend")}else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus(id){send("focus",id);focus(id)},
    snapshot:()=>core.snapshot(),
    configure(style={}){core.configure(style);schedule()},
    replace(model){core.replace(model);release();form.setAttribute("aria-label",model.title||"Settings");schedule()},
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
