function mountGlint(host,options={}){
  const core=createGlint(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("form");
  const canvas=document.createElement("canvas");
  root.className="glint";form.className="glint-inputs";canvas.className="glint-ink";
  canvas.setAttribute("aria-hidden","true");
  form.setAttribute("aria-label",options.label||options.model?.title||"Adjustments");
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
  filter.id="glint-"+Math.random().toString(36).slice(2);
  filter.setAttribute("color-interpolation-filters","sRGB");
  matrix.setAttribute("type","matrix");filter.append(matrix);svg.append(filter);
  svg.setAttribute("aria-hidden","true");svg.setAttribute("width","0");svg.setAttribute("height","0");
  art.hidden=true;root.append(svg,art,canvas,form);host.append(root);
  const ink=sidebarInk(canvas,{
    eye:"M1 12Q11.8 -4.4 23 12Q12 28.4 1 12ZM15.6 12A3.6 3.6 0 1 1 8.4 12A3.6 3.6 0 1 1 15.6 12",
    "arrow.counterclockwise":"M3.5 10a8.6 8.6 0 1 1 1.3 7.4M3.5 3.6V10H10",
    "wand.and.stars":"M3 19L14 8L17 11L6 22ZM11 11L14 14M6 2V8M3 5H9M19 2V6M17 4H21M19 15V21M16 18H22",
    drop:"M12 1.6C10.2 6.5 4.6 10.2 4.6 15A7.4 7.4 0 1 0 19.4 15C19.4 10.2 13.8 6.5 12 1.6ZM8 15Q8 18 10.8 18.8",
    "sun.max":"M17 12A5 5 0 1 1 7 12A5 5 0 1 1 17 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6.3 6.3M17.7 17.7L20 20M4 20L6.3 17.7M17.7 6.3L20 4",
    checkmark:"M3.8 12.1L9.7 18.2L20.7 5.3",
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
  function input(t){
    const button=t.role==="button"||t.role==="toggle";
    const el=document.createElement(button?"button":"input");
    el.type=button?"button":t.role==="slider"?"range":t.role==="radio"?"radio":"checkbox";
    el.dataset.id=t.id;el.dataset.kind=t.role;
    if(t.role==="switch")el.setAttribute("role","switch");
    // A raw field name like "children" can shadow a form property.
    if(t.role==="radio")el.name="glint-"+t.field;
    return el;
  }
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
      el.disabled=t.disabled;
      el.setAttribute("aria-label",t.label);
      if(t.role==="slider"){
        el.min=t.min;el.max=t.max;el.step=t.steps?(t.max-t.min)/t.steps:"any";
        el.value=t.number;
        el.setAttribute("aria-valuetext",t.value);
      }else if(t.role==="toggle")el.setAttribute("aria-pressed",String(t.selected));
      else if(el.tagName==="INPUT"){
        el.checked=t.selected;
        if(t.role==="radio"){
          el.tabIndex=t.selected?0:-1;el.setAttribute("aria-description",t.value);
        }
      }
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){el.remove();nodes.delete(id)}
    settingFocus=false;
    if(inside&&!settings.blocked?.()&&active===null&&f.focus&&document.activeElement!==nodes.get(f.focus))focus(f.focus);
  }
  function paint(now){
    raf=0;
    if(closed||!view)return;
    const ms=last?Math.min(100,Math.max(0,now-last)):16;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame:f,finish,grade,file}=current;
    backdrop(settings.image??settings.images?.[file]);
    const values=glintMatrix(grade).join(" ");
    if(previous!==values){matrix.setAttribute("values",values);previous=values}
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    view.crop={x:0,y:0,width:view.width,height:view.height,image};
    surface.draw({...f,grade},view,finish,scale);
    ink(f,view,scale);sync(f);
    last=f.moving||active!==null?now:0;
    if(f.moving)schedule();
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
  function blocked(){return closed||!current||!!settings.blocked?.()}
  listen(form,"submit",e=>e.preventDefault());
  listen(root,"pointerdown",e=>{
    if(blocked()||e.button!==0||!e.isPrimary)return;
    if(active!==null){cancel();return}
    const el=e.target.closest("[data-id]");
    if(!el||el.disabled)return;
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
    if(el.type==="range")send("set",el.dataset.id,el.valueAsNumber);
    else if(el.type==="radio")send("press",el.dataset.id);
    else send("set",el.dataset.id,+el.checked);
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
  listen(document,"visibilitychange",()=>{if(document.hidden){release();send("suspend")}else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus(id){send("focus",id);focus(id)},
    set(id,value){core.set(id,value);schedule()},
    enable(id,enabled){core.enable(id,enabled);schedule()},
    configure(style={}){core.configure(style);schedule()},
    replace(model){core.replace(model);release();form.setAttribute("aria-label",model.title||"Controls");schedule()},
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
