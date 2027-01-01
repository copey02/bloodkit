// The DOM supplies real buttons, a range and pointer capture. Blood is
// the sole owner of hit testing, focus order, breakpoints and animation.
let nextSidebar=0;
function mountSidebar(host,options={}){
  const core=createSidebar(options.model??null);
  if(options.style)core.configure(options.style);
  const root=document.createElement("div");
  root.className="vantage";root.tabIndex=-1;
  root.setAttribute("aria-label",options.label||"Navigation and inspector");
  root.toggleAttribute("data-through",!!options.passThrough);
  host.append(root);
  function child(tag,name){
    const el=document.createElement(tag);
    el.className=name;root.append(el);
    return el;
  }
  let art=child("img","vantage-photo");
  art.alt="";art.draggable=false;art.hidden=true;art.crossOrigin="anonymous";
  const shade=child("div","vantage-shade"),canvas=child("canvas","vantage-ink");
  canvas.setAttribute("aria-hidden","true");
  const ink=sidebarInk(canvas,options.symbols);
  const desc=child("div","vantage-description");
  desc.id="vantage-details-"+(++nextSidebar);
  desc.setAttribute("aria-live","polite");desc.setAttribute("aria-atomic","true");
  const events=new AbortController();
  const listen=(el,type,fn)=>el.addEventListener(type,fn,{signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency: reduce)");
  const contrast=matchMedia("(prefers-contrast: more)");
  const coarse=matchMedia("(pointer: coarse)");
  const nodes=new Map(),blank={naturalWidth:1,naturalHeight:1};
  let image=blank,url,view,current,last=0,raf=0,active=null,closed=false,settingFocus=false;
  let settings={...options},restore="",lastModal="";
  const surface=sidebarSurface(root,schedule,(renderer,error)=>{
    root.dataset.renderer=renderer;options.onRenderer?.(renderer,error);
  },options.renderer!=="canvas");
  function schedule(){
    if(!raf&&!closed)raf=requestAnimationFrame(paint);
  }
  function backdrop(next){
    if(next===url)return;
    url=next;
    if(!next){
      surface.image(null,()=>{image=blank;art.hidden=true});
      return;
    }
    const photo=new Image();
    photo.alt="";photo.draggable=false;photo.className="vantage-photo";photo.crossOrigin="anonymous";
    photo.onload=()=>{
      if(closed||url!==next)return;
      surface.image(photo,()=>{
        art.replaceWith(photo);art=photo;image=photo;
      });
    };
    photo.onerror=()=>{
      if(closed||url!==next)return;
      surface.image(null,()=>{image=blank;art.hidden=true});
      options.onImageError?.(next);
    };
    photo.src=next;
  }
  function position(el,b){
    el.style.left=b.x+"px";el.style.top=b.y+"px";
    el.style.width=b.w+"px";el.style.height=b.h+"px";
  }
  function size(){
    if(closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    if(!width||!height)return;
    const rtl=settings.rtl??(getComputedStyle(root).direction==="rtl");
    const raw=settings.hinge||{};
    const hinge=rtl&&raw.w?sidebarBox(raw,{width,rtl}):raw;
    const v={width,height,rtl,hinge,touch:settings.touch??coarse.matches,
      scale:settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16),
      opaque:settings.opaque??(opaque.matches||contrast.matches)};
    if(active!==null)release("cancel");
    view=v;schedule();
  }
  function crop(f){
    const b=sidebarBox(f.layout.backdrop,view);
    view.crop={x:b.x,y:b.y,width:b.w,height:b.h,image};
    position(art,b);
  }
  function focus(id){
    const el=nodes.get(id)||root;
    if(document.activeElement===el)return;
    settingFocus=true;el.focus({preventScroll:true});settingFocus=false;
  }
  function accessibility(f){
    const visible=new Set();
    if(lastModal!==f.modal){
      if(f.modal)restore=f.modal==="info"?"info":"toggle";
      root.setAttribute("role",f.modal?"dialog":"group");
      root.toggleAttribute("data-modal",!!f.modal);
      if(f.modal)root.setAttribute("aria-modal","true");else root.removeAttribute("aria-modal");
      lastModal=f.modal;
    }else if(!root.hasAttribute("role"))root.setAttribute("role","group");
    const description=f.description||"";
    if(desc.textContent!==description)desc.textContent=description;
    let previous=desc;
    for(const t of f.targets){
      visible.add(t.id);
      let el=nodes.get(t.id);
      if(!el){
        const slider=t.role==="slider";
        el=document.createElement(slider?"input":"button");
        el.type=slider?"range":"button";el.dataset.id=t.id;
        if(slider){el.min=204;el.step=1}
        nodes.set(t.id,el);
      }
      if(previous.nextElementSibling!==el)previous.after(el);
      previous=el;
      position(el,sidebarBox(t.box,view));
      el.setAttribute("aria-label",t.label);el.title=t.label;
      if(t.role==="item"){
        if(t.selected)el.setAttribute("aria-current","page");else el.removeAttribute("aria-current");
      }
      if(t.role==="section"||t.role==="toggle")el.setAttribute("aria-expanded",String(t.selected));
      if(t.role==="tool"&&t.id==="tool-favorite")el.setAttribute("aria-pressed",String(t.selected));
      if(t.id==="close-info")el.setAttribute("aria-describedby",desc.id);
      if(t.role==="slider"){
        el.max=Math.floor(f.layout.max_width);el.value=Math.round(f.layout.sidebar.w);
        el.setAttribute("aria-valuetext",t.value);
      }
    }
    for(const [id,el] of nodes){
      if(!visible.has(id)){el.remove();nodes.delete(id)}
    }
    if(f.focus&&nodes.has(f.focus))focus(f.focus);
    else if(f.modal&&!root.contains(document.activeElement)&&f.targets.length)focus(f.targets[0].id);
    else if(!f.modal&&restore&&!f.moving){
      if(!f.focus)focus(restore);
      restore="";
    }
  }
  function paint(now){
    raf=0;
    if(!view||closed)return;
    core.view({...view,opaque:view.opaque||image===blank});
    current=core.frame(last?now-last:0,settings.reduced??reduced.matches);
    const {frame:f,finish,file}=current;
    last=f.moving?now:0;
    const path=file?settings.images?.[file]:settings.image;
    if(path!==url){
      backdrop(path);
      if(image===blank&&!finish.panel.opaque){
        core.view({...view,opaque:true});
        current=core.frame(0,settings.reduced??reduced.matches);
      }
    }
    crop(f);
    shade.style.opacity=String(f.shade);
    const scale=Math.max(1,Math.min(2,devicePixelRatio||1));
    surface.draw(f,view,current.finish,scale);
    ink(f,view,scale);
    accessibility(f);
    root.dataset.selected=f.selected;root.dataset.file=file;
    root.toggleAttribute("data-moving",f.moving);
    options.onFrame?.(current);
    if(f.moving)schedule();
  }
  function send(...args){
    const result=core.send(...args);
    schedule();
    if(result.action==="select")options.onSelect?.(result.selected);
    if(result.action)options.onCommand?.(result);
    return result;
  }
  function release(kind){
    const id=active;
    active=null;delete root.dataset.drag;
    if(id!==null&&root.hasPointerCapture(id))root.releasePointerCapture(id);
    if(kind)send(kind);
  }
  function pointer(e,kind){
    const b=root.getBoundingClientRect();
    const x=(e.clientX-b.x)*view.width/b.width,y=(e.clientY-b.y)*view.height/b.height;
    return send(kind,"",view.rtl?view.width-x:x,y,e.timeStamp/1000);
  }
  listen(root,"pointerdown",e=>{
    if(!view||!e.isPrimary||e.button!==0){
      if(active!==null)release("cancel");
      return;
    }
    e.preventDefault();focus("");active=e.pointerId;
    root.dataset.drag=e.target.dataset.id||"surface";
    root.setPointerCapture(active);pointer(e,"down");
  });
  listen(root,"pointermove",e=>{
    if(!view)return;
    if(active===e.pointerId)pointer(e,"move");
    else if(active===null&&e.pointerType!=="touch")pointer(e,"hover");
  });
  listen(root,"pointerup",e=>{
    if(active!==e.pointerId)return;
    release();pointer(e,"up");
  });
  for(const event of ["pointercancel","lostpointercapture"])listen(root,event,e=>{
    if(active===e.pointerId)release("cancel");
  });
  listen(root,"pointerleave",()=>{if(active===null)send("hover","",-1,-1)});
  listen(root,"click",e=>{
    if(!e.detail&&e.target.dataset.id)send("press",e.target.dataset.id);
  });
  listen(root,"input",e=>{if(e.target.type==="range")send("width","",+e.target.value)});
  listen(root,"focusin",e=>{
    if(!settingFocus)send("focus",e.target.dataset.id||"");
  });
  listen(root,"focusout",e=>{
    if(!settingFocus&&e.relatedTarget&&!root.contains(e.relatedTarget))send("focus","");
  });
  listen(window,"keydown",e=>{
    if(!current||e.defaultPrevented||e.isComposing||e.metaKey||e.altKey||e.ctrlKey)return;
    if(!root.contains(e.target)&&!(settings.globalKeys&&[document.body,document.documentElement].includes(e.target)))return;
    let key=({s:"sidebar",i:"inspector",f:"favorite","[":"narrower","]":"wider",
      arrowup:"up",arrowdown:"down",arrowleft:"left",arrowright:"right",home:"home",end:"end",
      enter:"enter"," ":"space",escape:"escape",tab:e.shiftKey?"backtab":"tab"})[e.key.toLowerCase()];
    if(!key||(key==="tab"&&!current.frame.modal))return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    e.preventDefault();
    if(e.repeat&&["sidebar","inspector","favorite","enter","space"].includes(key))return;
    if(active!==null)release();
    // A native dialog can restore focus without another focusin event.
    // Keep Enter, Space and Tab attached to the actual focused button.
    const target=e.target.dataset?.id;
    if(target&&target!==current.frame.focus&&["enter","space","tab","backtab"].includes(key))
      core.send("focus",target);
    send("key",key);
  });
  listen(window,"blur",()=>release("cancel"));
  listen(document,"visibilitychange",()=>{if(document.hidden)release("suspend");else size()});
  for(const mq of [reduced,coarse,contrast,opaque])listen(mq,"change",size);
  const observer=new ResizeObserver(size);
  observer.observe(root);size();
  return {
    root,send,
    focus(id){focus(id);send("focus",id||"")},
    get state(){return current},
    configure(style){core.configure(style);schedule()},
    update(changes){
      if(changes.model!==undefined)core.replace(changes.model);
      if(changes.style!==undefined)core.configure(changes.style);
      settings={...settings,...changes};size();
    },
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      surface.close();core.close();nodes.clear();root.remove();
    }
  };
}
