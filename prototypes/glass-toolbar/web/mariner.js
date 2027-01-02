// The host owns the surrounding window, content and optional opposite pane.
// All coordinates are in logical points.
function mountMariner(host,options={}){
  const core=createMariner(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("form");
  const canvas=document.createElement("canvas"),paper=document.createElement("div");
  const photos=document.createElement("div"),content=document.createElement("div"),auxiliary=document.createElement("div");
  root.className="glint mariner";form.className="glint-inputs";form.noValidate=true;
  canvas.className="glint-ink";canvas.setAttribute("aria-hidden","true");
  photos.className="mariner-photos";photos.setAttribute("aria-hidden","true");
  paper.className="mariner-paper";content.className=auxiliary.className="mariner-content";
  form.setAttribute("aria-label",options.label||options.model?.title||"Photos");
  const dark=matchMedia("(prefers-color-scheme: dark)");
  const events=new AbortController(),nodes=new Map();
  const listen=(node,event,fn,extra)=>node.addEventListener(event,fn,{...extra,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion:reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency:reduce)");
  const contrast=matchMedia("(prefers-contrast:more)");
  const fine=matchMedia("(hover:hover) and (pointer:fine)");
  // Give both samplers a real 1 px source before a wallpaper arrives.
  // Its grade is the same solid paper that sits under the toolbar.
  const blank=Object.assign(document.createElement("canvas"),{
    width:1,height:1,naturalWidth:1,naturalHeight:1,src:"mariner-paper"
  });
  let settings={...options},image=blank,src,art=new Image(),view,current,active=null;
  let closed=false,settingFocus=false,raf=0,last=0;

  art.hidden=true;root.append(art,paper,photos,canvas,form,content,auxiliary);host.append(root);
  const ink=sidebarInk(canvas,{
    "square.grid.2x2":"M3 3H10V10H3ZM14 3H21V10H14ZM3 14H10V21H3ZM14 14H21V21H14Z",
    "list.bullet":"M2.8 5H3M2.8 12H3M2.8 19H3M8 5H21M8 12H21M8 19H21",
    "rectangle.split.3x1":"M4 4H20Q22 4 22 6V18Q22 20 20 20H4Q2 20 2 18V6Q2 4 4 4ZM8.6 4V20M15.4 4V20",
    "rectangle.bottomthird.inset.filled":"M4.5 3.5H19.5Q22 3.5 22 6V14Q22 16 19.5 16H4.5Q2 16 2 14V6Q2 3.5 4.5 3.5ZM3 20H6M10.5 20H13.5M18 20H21",
    "clock":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 6V12L16 14.5",
    "magnifyingglass":"M17 10A7 7 0 1 1 3 10A7 7 0 1 1 17 10M15 15L21.5 21.5",
    "xmark.circle.fill":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M9 9L15 15M9 15L15 9",
    "doc.text":"M5 2H14L20 8V22H5ZM14 2V8H20M9 12H16M9 16H16",
    "star":"M12 2L15 8.5L22 9.5L17 14L18.3 21.5L12 18L5.7 21.5L7 14L2 9.5L9 8.5Z",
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
    function clear(){surface.image(blank,()=>{
      if(closed||src!==url)return;
      image=blank;art.hidden=true;
    })}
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

  function place(el,box){
    const b=sidebarBox(box,view);
    Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
  function scene({frame,images,style}){
    const {layout:l,appearance}=frame;
    root.style.borderRadius=(settings.window===false?0:style.radius)+"px";
    root.style.setProperty("--mariner-accent","#"+style.accent.toString(16).padStart(6,"0"));
    root.dataset.appearance=appearance.dark?"dark":"light";
    root.toggleAttribute("data-contrast",appearance.contrast);
    root.toggleAttribute("data-drawer",l.drawer);
    const side=sidebarBox(l.side,view);
    art.style.clipPath="inset("+[side.y,view.width-side.x-side.w,view.height-side.y-side.h,side.x].map(x=>Math.max(0,x)+"px").join(" ")+")";
    place(paper,l.paper);place(content,l.content);place(auxiliary,l.auxiliary);
    auxiliary.hidden=!l.auxiliary.w||!l.auxiliary.h;
    content.inert=auxiliary.inert=l.drawer;
    if(!settings.images)return;
    for(const [i,item] of images.entries()){
      let img=photos.children[i];
      if(!img){
        img=document.createElement("img");
        img.alt="";img.draggable=false;photos.append(img);
      }
      const src=settings.images[item.name];
      if(img.dataset.name!==item.name||img.getAttribute("src")!==src){
        img.dataset.name=item.name;
        if(src)img.src=src;else img.removeAttribute("src");
      }
      place(img,item.box);
      img.style.borderRadius=item.radius+"px";
      img.style.objectFit=item.fit?"contain":"cover";
      img.classList.toggle("selected",item.selected);
    }
    while(photos.children.length>images.length)photos.lastChild.remove();
  }
  function resize(){
    if(closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    if(!width||!height)return;
    const rtl=settings.rtl??(getComputedStyle(host).direction==="rtl");
    const raw=settings.hinge??{};
    const hinge=rtl&&raw.w?sidebarBox(raw,{width,rtl}):raw;
    const scale=settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16);
    const next={width,height,rtl,hinge,scale,touch:settings.touch??(!fine.matches||width<520)};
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
  status.className="mariner-live";status.setAttribute("role","status");root.append(status);
  const composing=new WeakSet();
  let requestFocus="",revision=core.snapshot().revision;
  function editor(el){return el?.type==="search"||el?.type==="text"}
  function node(t){
    const el=document.createElement(t.role==="button"?"button":"input");
    el.type=({slider:"range",radio:"radio",switch:"checkbox",button:"button",search:"search",field:"text"})[t.role];
    el.dataset.id=t.id;el.dataset.kind=t.role;
    if(t.role==="switch")el.setAttribute("role","switch");
    if(t.role==="radio")el.name="mariner-"+t.field;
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
      el.disabled=t.disabled;el.title=t.role==="search"?"":t.label;el.setAttribute("aria-label",t.label);
      const field=built.get(t.id);
      if(field){
        const r=sidebarBox(field.box,view);
        el.style.padding=[r.y-b.y,b.x+b.w-r.x-r.w,b.y+b.h-r.y-r.h,r.x-b.x].map(v=>Math.max(0,v)+"px").join(" ");
        el.style.fontSize=Math.max(view.touch?16:13,field.size)+"px";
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
      }else if(t.id===":toggle"){
        el.setAttribute("aria-expanded",String(f.open));
      }else if(t.id.startsWith(":nav:")||t.id.startsWith("photo-")||t.id==="favorite"){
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

    const touch=view.touch;
    core.view({...view,lights:settings.lights&&!touch,dark:settings.dark??dark.matches,
      contrast:contrast.matches||!!settings.contrast,opaque:!!settings.opaque||opaque.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame,finish}=current,f=frame.panel;
    backdrop(settings.image||"");scene(current);
    const neutral={saturation:0,gain:0,offset:frame.appearance.dark?.12:1,warmth:0};
    const grade=image===blank?neutral:{saturation:1,gain:1,offset:0,warmth:0};
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    view.crop={x:0,y:0,width:view.width,height:view.height,image};
    surface.draw({...f,grade,paper:neutral},view,finish,scale);
    ink(f,view,scale);sync(frame);
    last=f.moving||active!==null?now:0;
    if(f.moving)schedule();
    settings.onFrame?.(current);
  }
  function send(kind,id="",x=0,y=0,time){
    const result=core.send(kind,id,x,y,time);
    const {action,message}=result;
    if(message)status.textContent=message;
    if(action==="focus"||action==="search"||action==="sidebar")requestFocus=result.focus;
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
    if(blocked()||e.button!==0||!e.isPrimary)return;
    if(active!==null){cancel();return}
    const el=form.contains(e.target)?e.target.closest("[data-id]"):null;
    if(!el){
      if(current.frame.layout.drawer){e.preventDefault();send("down","",...point(e))}
      return;
    }
    if(el.disabled||editor(el))return;
    e.preventDefault();if(el.dataset.id!==":clear")focus(el.dataset.id);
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

  listen(form,"submit",e=>{e.preventDefault();if(!blocked())send("key","enter")});
  const keys={ArrowLeft:"left",ArrowRight:"right",ArrowDown:"down",ArrowUp:"up",Home:"home",End:"end",
    PageUp:"pageup",PageDown:"pagedown",Enter:"enter"," ":"space",Escape:"escape"};
  const commands={KeyF:"search",Digit1:"icons",Digit2:"list",Digit3:"columns",Digit4:"gallery",
    BracketLeft:"back",BracketRight:"forward"};
  listen(settings.globalKeys?window:form,"keydown",e=>{
    if(blocked()||e.defaultPrevented||e.isComposing||composing.has(e.target))return;
    const edit=editor(e.target),meta=e.metaKey||e.ctrlKey;
    let key=keys[e.key];
    if(meta){
      if(e.altKey&&e.code==="KeyS")key="sidebar";
      else if(e.shiftKey&&e.code==="KeyG")key="style";
      else if(e.shiftKey||e.altKey)return;
      else key=commands[e.code];
    }else if(e.altKey)return;
    else if(!edit&&e.key==="/")key="search";
    else if(edit&&key!=="enter"&&key!=="escape")return;
    if(e.key==="Tab"&&active!==null)cancel();
    if(!key)return;
    e.preventDefault();
    if(e.repeat&&(key==="space"||key==="enter"||meta))return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(active!==null){cancel();if(key==="escape")return}
    if(e.target.dataset?.id)core.send("focus",e.target.dataset.id);
    const result=send("key",key);
    if(edit&&!result.focus)e.target.blur();
  });
  listen(window,"blur",()=>{release();send("suspend")});
  listen(document,"visibilitychange",()=>{if(document.hidden){release();send("suspend")}else resize()});
  for(const query of [reduced,opaque,contrast,fine,dark])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,content,auxiliary,get state(){return current},send,focus(id){send("focus",id);focus(id)},
    snapshot:()=>core.snapshot(),
    configure(style={}){core.configure(style);schedule()},
    replace(model){
      core.replace(model);release();requestFocus="";
      revision=core.snapshot().revision;
      form.setAttribute("aria-label",settings.label||model.title);
      schedule();
    },
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
