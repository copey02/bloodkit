function mountLoom(host,options={}){
  const core=createLoom(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("div");
  const canvas=document.createElement("canvas");
  root.className="glint loom";form.className="glint-inputs";canvas.className="glint-ink";
  canvas.setAttribute("aria-hidden","true");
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

  const live=document.createElement("div");
  live.className="loom-live";live.setAttribute("role","status");live.setAttribute("aria-atomic","true");
  root.append(live);root.tabIndex=-1;
  const ink=sidebarInk(canvas,{
    "sidebar.right":"M5 3.8H19Q22 3.8 22 7V17Q22 20.2 19 20.2H5Q2 20.2 2 17V7Q2 3.8 5 3.8ZM15 4V20M18 8H19M18 11H19",
    "chevron.up":"M4.5 15.5L12 8L19.5 15.5",
    "ellipsis":"M4 12H4.6M11.7 12H12.3M19.4 12H20",
    "sun.horizon":"M2 16H22M6 16A6 6 0 0 1 18 16M6.5 20H17.5M12 3V6M4 6L6 8M20 6L18 8M1 11L3 12M21 12L23 11",
    "leaf":"M4 18C-1 5 12 8 20.8 2.3Q24 22 6 19M2 22Q5 14 15 11",
    "sun.max":"M17.3 12A5.3 5.3 0 1 1 6.7 12A5.3 5.3 0 1 1 17.3 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6 6M18 18L20 20M4 20L6 18M18 6L20 4",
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
    if(!width||!height){
      if(active!==null)cancel();
      view=null;last=0;return;
    }
    const rtl=settings.rtl??(getComputedStyle(host).direction==="rtl");
    const raw=settings.hinge??{};
    const hinge=rtl&&raw.w?sidebarBox(raw,{width,rtl}):raw;
    const scale=settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16);
    const next={width,height,rtl,hinge,scale,phone:!!settings.phone,touch:settings.touch??!fine.matches};
    if(active!==null&&view&&(width!==view.width||height!==view.height||rtl!==view.rtl||scale!==view.scale||
      next.phone!==view.phone||next.touch!==view.touch||JSON.stringify(hinge)!==JSON.stringify(view.hinge)))cancel();
    root.dir=rtl?"rtl":"ltr";
    view=next;schedule();
  }
  let lastModal="",keyboard=false,trap=false;
  function blocked(){return closed||!view||!!settings.blocked?.()}
  function focus(id){
    const el=nodes.get(id)??root;
    if(blocked()||el.disabled||document.activeElement===el)return;
    el.focus({preventScroll:true});
  }
  function control(t){
    const adjustable=t.role==="slider";
    const edge=t.id==="leading"||t.id==="trailing";
    const el=document.createElement(edge?"div":adjustable?"input":"button");
    el.dataset.id=t.id;
    if(edge){
      el.tabIndex=0;el.setAttribute("role","separator");el.setAttribute("aria-orientation","vertical");
    }else el.type=adjustable?"range":"button";
    return el;
  }
  function sync(f,snapshot){
    const modal=snapshot.modal;
    form.setAttribute("aria-label",snapshot.caption||"Workspace");
    form.setAttribute("role",modal?"dialog":"group");
    if(modal)form.setAttribute("aria-modal","true");else form.removeAttribute("aria-modal");
    const seen=new Set();
    settingFocus=true;
    let cursor=form.firstElementChild;
    for(const t of f.targets){
      let el=nodes.get(t.id);
      if(!el){el=control(t);nodes.set(t.id,el)}
      if(el!==cursor)form.insertBefore(el,cursor);
      cursor=el.nextElementSibling;
      const b=sidebarBox(t.box,view);
      Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
      el.disabled=t.disabled;
      el.setAttribute("aria-label",t.label);
      if(t.role==="slider"){
        if(el.type==="range"){el.min=t.min;el.max=t.max;el.step=1;el.value=t.number}
        for(const [attr,value] of [["min",t.min],["max",t.max],["now",t.number],["text",t.value]])
          el.setAttribute("aria-value"+attr,String(value));
      }else if(["sidebar","inspector"].includes(t.id)||t.id.startsWith("group-")){
        el.setAttribute("aria-expanded",String(t.id.startsWith("group-")?t.value==="expanded":t.selected));
      }else if(t.id.startsWith("item-")){
        if(t.selected)el.setAttribute("aria-current","true");else el.removeAttribute("aria-current");
      }else if(t.id.startsWith("tool-"))el.setAttribute("aria-pressed",String(t.selected));
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){el.remove();nodes.delete(id)}
    const changed=modal!==lastModal;
    if(!blocked()){
      if((keyboard||changed)&&nodes.has(f.focus))focus(f.focus);
      else if(modal&&(!trap||changed)&&nodes.has("close"))focus("close");
      else if(!modal&&lastModal)focus(lastModal);
      if(keyboard&&f.focus===""&&!modal&&!lastModal&&root.contains(document.activeElement))focus("");
    }
    settingFocus=false;
    trap=!!modal&&form.contains(document.activeElement);
    lastModal=modal;keyboard=false;
  }
  function paint(now){
    raf=0;
    if(closed||!view)return;
    const ms=last?Math.min(200,Math.max(0,now-last)):0;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame:f,finish,grade,snapshot}=current;
    backdrop(settings.image??settings.images?.[snapshot.file]);
    const values=glintMatrix(grade).join(" ");
    if(values!==previous){matrix.setAttribute("values",values);previous=values}
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    const b=sidebarBox(snapshot.backdrop,view);
    Object.assign(art.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
    view.crop={x:b.x,y:b.y,width:b.w,height:b.h,image};
    surface.draw({...f,grade},view,finish,scale);
    ink(f,view,scale);sync(f,snapshot);
    last=f.moving||active!==null?now:0;
    if(f.moving)schedule();
    settings.onFrame?.(current);
  }
  function send(kind,id="",x=0,y=0,seconds=performance.now()/1000){
    const result=core.send(kind,id,x,y,seconds);
    schedule();
    if(result.message&&kind!=="move")live.textContent=result.message;
    if(result.action){
      const detail={...result,snapshot:core.snapshot()};
      root.dispatchEvent(new CustomEvent("loomaction",{detail,bubbles:true}));
      settings.onAction?.(detail);
    }
    return result;
  }
  function release(){
    const id=active;active=null;delete root.dataset.drag;
    if(id!==null&&root.hasPointerCapture(id))root.releasePointerCapture(id);
  }
  function cancel(){release();send("cancel")}
  function point(kind,e){
    const b=root.getBoundingClientRect();
    if(!b.width||!b.height||blocked()){cancel();return}
    const x=(e.clientX-b.left)*view.width/b.width;
    const y=(e.clientY-b.top)*view.height/b.height;
    send(kind,"",view.rtl?view.width-x:x,y,e.timeStamp/1000);
  }
  listen(root,"pointerdown",e=>{
    if(blocked()||!current||e.button!==0)return;
    if(active!==null){cancel();return}
    if(!e.isPrimary)return;
    e.preventDefault();keyboard=false;
    // Pointer input clears Blood's keyboard focus. Release the old DOM
    // control too, so returning to that slider fires focusin again.
    focus("");
    active=e.pointerId;root.setPointerCapture(active);
    root.dataset.drag=e.target.getAttribute("role")==="separator"?"separator":e.target.type==="range"?"slider":"press";
    point("down",e);
  });
  listen(root,"pointermove",e=>{
    if(blocked()||!current)return;
    if(active===e.pointerId)point("move",e);
    else if(active===null&&e.pointerType==="mouse")point("hover",e);
  });
  listen(root,"pointerup",e=>{
    if(e.pointerId!==active)return;
    release();point("up",e);
  });
  for(const name of ["pointercancel","lostpointercapture"])
    listen(root,name,e=>{if(active===e.pointerId)cancel()});
  listen(root,"pointerleave",()=>{if(active===null&&!blocked()&&current)send("hover","",-1,-1)});
  listen(form,"click",e=>{
    if(blocked()||e.target.disabled)return;
    e.preventDefault();
    if(!e.detail&&e.target.type==="button"&&e.target.dataset.id){
      keyboard=true;send("press",e.target.dataset.id);
    }
  });
  listen(form,"input",e=>{
    if(blocked()||e.target.type!=="range")return;
    send("set",e.target.dataset.id,+e.target.value);
  });
  listen(form,"focusin",e=>{
    if(!settingFocus&&!blocked()&&e.target.dataset.id)send("focus",e.target.dataset.id);
  });
  listen(form,"focusout",e=>{
    if(!settingFocus&&!blocked()&&!form.contains(e.relatedTarget))send("focus","");
  });
  const keys={ArrowUp:"up",ArrowDown:"down",ArrowLeft:"left",ArrowRight:"right",Escape:"escape",
    Enter:"enter"," ":"space",Home:"home",End:"end",Tab:"tab",PageUp:"pageup",PageDown:"pagedown",
    F6:"pane","[":"narrower","]":"wider","{":"less","}":"more",s:"sidebar",i:"inspector",f:"favorite",v:"focus",g:"style"};
  listen(document,"keydown",e=>{
    if(e.defaultPrevented||blocked()||!current||e.isComposing||e.keyCode===229)return;
    const inside=root.contains(e.target);
    if(!inside&&e.target.closest?.(".loom"))return;
    if(!inside&&(!settings.globalKeys||e.target.isContentEditable||/^(INPUT|BUTTON|TEXTAREA|SELECT)$/.test(e.target.tagName)))return;
    let key=keys[e.key]??keys[e.key.toLowerCase()];
    if(e.metaKey||e.ctrlKey||e.altKey){
      if(e.metaKey&&e.ctrlKey&&e.key.toLowerCase()==="s")key="sidebar";
      else if(e.metaKey&&e.altKey&&e.key.toLowerCase()==="i")key="inspector";
      else return;
    }
    if(!key)return;
    // Some keyboard layouts keep the unshifted bracket in KeyboardEvent.key.
    if(e.shiftKey&&key==="wider")key="more";
    if(e.shiftKey&&key==="narrower")key="less";
    if(key==="tab"){
      if(!lastModal&&!settings.globalKeys)return;
      if(e.shiftKey)key="backtab";
    }
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    e.preventDefault();
    if(e.repeat&&!["up","down","left","right","wider","narrower","less","more"].includes(key))return;
    if(active!==null){cancel();if(key==="escape")return}
    keyboard=true;send("key",key);
  });
  function leave(e){
    if(blocked()||!current?.snapshot.modal||root.contains(e.target))return;
    // An ancestor or a second split can take focus without the closing
    // drawer pulling it back on the next animation frame.
    lastModal="";keyboard=false;trap=false;
    send("suspend");
  }
  listen(document,"pointerdown",leave,{capture:true});
  listen(document,"focusin",leave);
  listen(window,"blur",()=>{if(active!==null)cancel()});
  listen(document,"visibilitychange",()=>{if(document.hidden){cancel();last=0}else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus,
    snapshot(){return core.snapshot()},
    configure(style={}){core.configure(style);release();schedule()},
    replace(model){core.replace(model);release();schedule()},
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
