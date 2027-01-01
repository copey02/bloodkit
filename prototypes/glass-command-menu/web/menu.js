function mountChord(host,options={}){
  const core=createChord(options.catalog??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("div");
  const canvas=document.createElement("canvas");
  root.className="glint chord";form.className="glint-inputs";canvas.className="glint-ink";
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

  const make=(name,role)=>{
    const el=document.createElement("div");
    el.className=name;el.setAttribute("role",role);return el;
  };
  const live=make("chord-live","status"),list=make("chord-items","listbox");
  const main=make("chord-items","menu"),sub=make("chord-items","menu");
  list.id=filter.id+"-results";main.id=filter.id+"-main";sub.id=filter.id+"-sub";
  list.setAttribute("aria-label","Commands");main.setAttribute("aria-label","Actions");
  sub.setAttribute("aria-label","More actions");live.setAttribute("aria-atomic","true");
  form.append(list,main,sub);root.append(live);
  root.tabIndex=-1;form.setAttribute("role","group");
  const ink=sidebarInk(canvas,{
    "magnifyingglass":"M17 10a7 7 0 1 1-14 0a7 7 0 0 1 14 0M15 15L21.4 21.4",
    "pin":"M13.5 2L22 10.5M15 3.5L9 9.5L4.5 10L14 19.5L14.5 15L20.5 9M9 15L2 22",
    "arrow.up":"M12 20V4L5 11M12 4L19 11",
    "arrow.down":"M12 4V20L5 13M12 20L19 13",
    "return":"M21 5V11Q21 15 17 15H3.5M8.5 10L3.5 15L8.5 20",
    "camera.filters":"M17.3 8A5.3 5.3 0 1 1 6.7 8A5.3 5.3 0 1 1 17.3 8M13 15.8A5.3 5.3 0 1 1 2.4 15.8A5.3 5.3 0 1 1 13 15.8M21.6 15.8A5.3 5.3 0 1 1 11 15.8A5.3 5.3 0 1 1 21.6 15.8",
    "leaf":"M4 18C-1 5 12 8 20.8 2.3Q24 22 6 19M2 22Q5 14 15 11",
    "ellipsis.circle":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M7.2 12H7.7M11.8 12H12.2M16.3 12H16.8",
    "circle":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12",
    "circle.lefthalf.filled":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 2V22M9 3V21M6 5V19M3.5 8V16",
    "moon":"M21 15Q15 17 10 12Q6 8 8 3A9.5 9.5 0 1 0 21 15Z",
    "sun.max":"M17 12A5 5 0 1 1 7 12A5 5 0 1 1 17 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6.3 6.3M17.7 17.7L20 20M4 20L6.3 17.7M17.7 6.3L20 4",
    "checkmark":"M3.8 12.1L9.7 18.2L20.7 5.3",
    "chevron.up":"M5 15L12 8L19 15",
    "command":"M8 8H5A3 3 0 1 1 8 5V19A3 3 0 1 1 5 16H19A3 3 0 1 1 16 19V5A3 3 0 1 1 19 8Z",
    "trash":"M3.5 6H20.5M9 6V4Q9 2.5 10.5 2.5H13.5Q15 2.5 15 4V6M5.5 6L6.5 19Q6.6 21.5 9 21.5H15Q17.4 21.5 17.5 19L18.5 6M10 10V17M14 10V17",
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
    // Safari can shrink only the visual viewport for its software keyboard.
    // Keep photo sampling in the full canvas and lay controls above the keys.
    const vv=window.visualViewport;
    const available=vv&&settings.fitKeyboard&&vv.scale===1?
      vv.offsetTop+vv.height-root.getBoundingClientRect().top:height;
    const visible=Math.min(height,Math.max(112,available));
    const next={width,height,visible,rtl,hinge,scale,touch:settings.touch??!fine.matches};
    if(active!==null&&view&&(width!==view.width||height!==view.height||visible!==view.visible||rtl!==view.rtl))cancel();
    root.dir=rtl?"rtl":"ltr";
    view=next;schedule();
  }
  let composing=false,imeEnd=-1e6,nodeID=0;
  let requested=options.autofocus?":search":"",lastMode="",returnTo=null;
  let revision=0,touchEnd=-1e6,keyboard=false;
  function blocked(){return closed||!view||!!settings.blocked?.()}
  function focus(id){
    const el=nodes.get(id)??root;
    if(blocked()||el.disabled||el===document.activeElement)return;
    settingFocus=true;el.focus({preventScroll:true});settingFocus=false;
  }
  function control(t){
    const search=t.role==="textbox";
    const el=document.createElement(search?"input":"button");
    el.type=search?"text":"button";el.id=filter.id+"-"+(++nodeID);el.dataset.id=t.id;
    if(t.id===":context"){
      el.setAttribute("aria-haspopup","menu");el.setAttribute("aria-keyshortcuts","Shift+F10");
    }
    if(t.id===":palette")el.setAttribute("aria-keyshortcuts","Meta+K");
    if(search){
      el.setAttribute("role","combobox");el.setAttribute("aria-controls",list.id);
      el.setAttribute("aria-expanded","true");el.setAttribute("aria-autocomplete","list");
      el.autocomplete="off";el.spellcheck=false;el.autocapitalize="off";
      el.setAttribute("autocorrect","off");el.enterKeyHint="search";
      el.placeholder=options.placeholder||"Search commands…";
    }
    return el;
  }
  function sync(f,snap){
    const seen=new Set(),inside=root.contains(document.activeElement);
    const entering=snap.mode!==lastMode;
    form.setAttribute("aria-label",settings.label||snap.caption);
    const menus={option:list,main,sub};
    const order=new Map();
    settingFocus=true;
    for(const t of f.targets){
      const parent=menus[t.field]||form;
      let el=nodes.get(t.id);
      if(!el){el=control(t);nodes.set(t.id,el)}
      const index=order.get(parent)??0;
      order.set(parent,index+1);
      if(parent.children[index]!==el)parent.insertBefore(el,parent.children[index]??null);
      const b=sidebarBox(t.box,view);
      Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
      el.dataset.field=t.field;el.disabled=t.disabled;
      el.setAttribute("aria-label",t.label);
      if(t.role==="textbox"){
        if(!composing&&el.value!==t.value)el.value=t.value;
        el.style.fontSize=t.number+"px";
      }else{
        const option=parent===list,menu=parent===main||parent===sub;
        el.tabIndex=menu||option?-1:0;
        el.setAttribute("role",option?"option":menu?(t.role==="checkbox"?"menuitemcheckbox":"menuitem"):"button");
        if(t.value&&t.value!==":branch"){
          const shortcut=[...t.value].map(k=>({"⌘":"Meta","⇧":"Shift","⌥":"Alt","⌃":"Control"})[k]||k).join("+");
          el.setAttribute("aria-keyshortcuts",shortcut);
        }else if(t.id!==":palette"&&t.id!==":context")el.removeAttribute("aria-keyshortcuts");
        if(option)el.setAttribute("aria-selected",String(t.id===snap.active));
        else el.removeAttribute("aria-selected");
        if((menu||option)&&t.role==="checkbox")el.setAttribute("aria-checked",String(t.selected));
        else el.removeAttribute("aria-checked");
        if(menu&&t.value===":branch"){
          el.setAttribute("aria-haspopup","menu");
          el.setAttribute("aria-expanded",String(t.selected));
          if(t.selected)el.setAttribute("aria-controls",sub.id);
          else el.removeAttribute("aria-controls");
        }else{
          if(t.id!==":context")el.removeAttribute("aria-haspopup");
          el.removeAttribute("aria-expanded");el.removeAttribute("aria-controls");
        }
      }
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){el.remove();nodes.delete(id)}
    for(const group of [list,main,sub])group.hidden=!order.has(group)&&!(group===list&&snap.mode==="palette");
    const editor=nodes.get(":search"),selected=nodes.get(snap.active);
    if(editor&&selected)editor.setAttribute("aria-activedescendant",selected.id);
    else editor?.removeAttribute("aria-activedescendant");
    if(!editor)composing=false;
    settingFocus=false;
    if(!blocked()){
      if(requested&&nodes.has(requested)&&(!view.touch||requested!==":search"||lastMode))focus(requested);
      else if(snap.mode==="context"&&(entering||keyboard))focus(snap.active);
      else if(inside&&snap.mode==="palette"&&keyboard&&editor)focus(":search");
      else if(snap.mode==="idle"&&entering&&lastMode&&keyboard){
        if(returnTo?.isConnected&&!root.contains(returnTo))returnTo.focus({preventScroll:true});
        else focus(lastMode==="context"?":context":":palette");
        returnTo=null;
      }
    }
    requested="";keyboard=false;lastMode=snap.mode;
  }
  function paint(now){
    raf=0;
    if(closed||!view)return;
    const ms=last?Math.min(200,Math.max(0,now-last)):0;
    core.view({...view,height:view.visible,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame:f,finish,grade,snapshot}=current;
    backdrop(settings.image??settings.images?.[snapshot.file]);
    const values=glintMatrix(grade).join(" ");
    if(values!==previous){matrix.setAttribute("values",values);previous=values}
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    // Keep the lift cabin in the portrait crop. The lens samples the
    // same coordinates as the visible photograph.
    const lift=image!==blank&&image.src===settings.images?.Lift;
    const extra=lift?Math.max(0,view.height*image.naturalWidth/image.naturalHeight-view.width):0;
    const anchor=view.rtl ? .07 : .93;
    art.style.objectPosition=lift?(view.rtl?"7% 50%":"93% 50%"):"50% 50%";
    view.crop={x:-extra*anchor,y:0,width:view.width+extra,height:view.height,image};
    surface.draw({...f,grade},view,finish,scale);
    ink(f,view,scale);sync(f,snapshot);
    last=f.moving||active!==null?now:0;
    if(f.moving)schedule();
    settings.onFrame?.(current);
  }
  function send(kind,id="",x=0,y=0){
    const result=core.send(kind,id,x,y);
    schedule();
    if(result.message)live.textContent=result.message;
    if(result.action===":focus"||kind==="show"){
      requested=":search";
      // Safari only presents its keyboard during a user activation.
      if(view?.touch&&kind!=="show"){cancelAnimationFrame(raf);paint(performance.now())}
    }
    if(!result.action||result.action===":focus")return result;
    const snap=core.snapshot();
    if(snap.revision!==revision){
      revision=snap.revision;
      settings.onRecent?.([...snap.recent]);
      root.dispatchEvent(new CustomEvent("command",{detail:result.action,bubbles:true}));
      settings.onCommand?.(result.action,snap);
    }
    if(result.action===":undo")settings.onUndo?.();
    if(result.action===":redo")settings.onRedo?.();
    settings.onAction?.({...result,...snap});
    return result;
  }
  function point(e){
    const b=root.getBoundingClientRect();
    const x=(e.clientX-b.left)*view.width/b.width,y=(e.clientY-b.top)*view.height/b.height;
    return [view.rtl?view.width-x:x,y];
  }
  function release(){
    const id=active;active=null;
    if(id!==null&&root.hasPointerCapture(id))root.releasePointerCapture(id);
  }
  function cancel(){release();send("cancel")}
  const isText=el=>el?.tagName==="INPUT"&&el.type==="text";
  listen(root,"contextmenu",e=>{
    if(blocked()||!current||!view||isText(e.target))return;
    e.preventDefault();
    if(active===null&&e.timeStamp-touchEnd>500&&core.snapshot().mode!=="context")
      send("menu","",...point(e));
  });
  listen(root,"pointerdown",e=>{
    if(blocked()||!current||!e.isPrimary||isText(e.target))return;
    if(active!==null){cancel();return}
    if(!view)return;
    const right=e.button===2||e.button===0&&e.ctrlKey;
    if(!right&&e.button!==0)return;
    e.preventDefault();
    active=e.pointerId;root.setPointerCapture(active);
    send(right?"context":e.pointerType==="mouse"?"down":"hold","",...point(e));
  });
  listen(root,"pointermove",e=>{
    if(blocked()||!current||!view)return;
    if(active===e.pointerId)send("move","",...point(e));
    else if(active===null&&e.pointerType==="mouse"&&e.timeStamp-touchEnd>50)send("hover","",...point(e));
  });
  listen(root,"pointerleave",()=>{if(active===null&&!blocked()&&current)send("hover","",-1,-1)});
  listen(root,"pointerup",e=>{
    if(e.pointerId!==active)return;
    if(e.pointerType!=="mouse")touchEnd=e.timeStamp;
    release();if(blocked())send("cancel");else send("up","",...point(e));
  });
  for(const name of ["pointercancel","lostpointercapture"])
    listen(root,name,e=>{if(active===e.pointerId)cancel()});
  // Pointer capture owns press-drag-release. A synthesized activation
  // from VoiceOver or a keyboard carries no mouse click count.
  listen(form,"click",e=>{
    if(blocked()||isText(e.target)||e.detail||e.target.disabled)return;
    if(e.target.dataset.id){keyboard=true;send("press",e.target.dataset.id)}
  });
  listen(form,"focusin",e=>{
    if(!settingFocus&&!blocked()&&e.target.dataset.id)send("focus",e.target.dataset.id);
  });
  listen(form,"focusout",e=>{
    if(!settingFocus&&!blocked()&&!form.contains(e.relatedTarget))send("focus","");
  });
  listen(form,"compositionstart",()=>{composing=true});
  listen(form,"compositionend",e=>{
    composing=false;imeEnd=e.timeStamp;
    if(!blocked())send("filter",e.target.value);
  });
  listen(form,"input",e=>{
    if(!blocked()&&!composing&&!e.isComposing&&isText(e.target))send("filter",e.target.value);
  });
  const keys={ArrowUp:"up",ArrowDown:"down",ArrowLeft:"left",ArrowRight:"right",Escape:"escape",
    Enter:"enter"," ":"space",Home:"home",End:"end",Tab:"tab"};
  listen(document,"keydown",e=>{
    if(e.defaultPrevented||blocked()||!current||e.isComposing||composing||e.keyCode===229||e.timeStamp-imeEnd<5)return;
    const inside=root.contains(e.target);
    if(!inside&&(!settings.globalKeys||e.target.isContentEditable||/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName)))return;
    const snap=core.snapshot(),palette=snap.mode==="palette",text=isText(e.target);
    let key=keys[e.key];
    if(e.metaKey||e.ctrlKey){
      if(text&&e.key.toLowerCase()==="z")return;
      const combo=(e.shiftKey?"⇧":"")+(e.altKey?"⌥":"")+"⌘"+e.key.toUpperCase();
      if(!["⌘K","⌘Z","⇧⌘Z",...shortcuts].includes(combo))return;
      key=combo;
    }else if(e.key==="F10"&&e.shiftKey)key="context";
    else if(e.altKey||(!inside&&snap.mode==="idle"))return;
    else if(e.key==="Tab"&&e.shiftKey)key="backtab";
    else if(text&&["left","right","home","end","space"].includes(key))return;
    else if(snap.mode==="context"&&e.key.length===1&&e.key!==" "){
      e.preventDefault();keyboard=true;send("type",e.key);return;
    }else if(!key)return;
    if((key==="tab"||key==="backtab")&&snap.mode==="idle")return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(!text&&inside&&(key==="enter"||key==="space")&&e.target.tagName==="BUTTON"&&
       (snap.mode==="idle"||palette&&e.target.dataset.field!=="option"))return;
    e.preventDefault();
    if(e.repeat&&!["up","down"].includes(key))return;
    if(active!==null)cancel();
    if(!inside)returnTo=document.activeElement;
    keyboard=true;send("key",key);
  });
  let wheel=0,stamp=0;
  listen(root,"wheel",e=>{
    if(blocked()||e.ctrlKey||!e.deltaY||active!==null||current?.snapshot.mode!=="palette")return;
    e.preventDefault();
    if(stamp&&e.timeStamp-stamp>130||e.deltaY*wheel<0)wheel=0;
    stamp=e.timeStamp;wheel+=e.deltaY*(e.deltaMode?24:1);
    if(Math.abs(wheel)>=24){send("scroll","",Math.sign(wheel));wheel=0}
  },{passive:false});
  listen(document,"pointerdown",e=>{
    if(!blocked()&&current&&!root.contains(e.target)&&current.snapshot.mode!=="idle")send("suspend");
  });
  listen(window,"blur",()=>{if(active!==null)cancel()});
  listen(document,"visibilitychange",()=>{if(document.hidden){cancel();last=0}else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  if(window.visualViewport){
    listen(window.visualViewport,"resize",resize);
    listen(window.visualViewport,"scroll",resize);
  }
  const shortcuts=new Set();
  function bindings(catalog){
    shortcuts.clear();
    if(catalog){for(const row of catalog.items??[])if(row.keys)shortcuts.add(row.keys)}
    else for(const key of ["⇧⌘F","⇧⌘P","⌘1","⌘2","⌘3"])shortcuts.add(key);
  }
  bindings(options.catalog);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus,
    snapshot(){return core.snapshot()},
    show(query=""){returnTo=document.activeElement;send("show",query,1)},
    context(x,y){returnTo=document.activeElement;send("menu","keyboard",x,y)},
    dismiss(){send("suspend")},
    feedback(text,undo=false){send("feedback",text,+undo)},
    configure(style={}){core.configure(style);schedule()},
    restore(ids){core.restore(ids);schedule()},
    replace(catalog){core.replace(catalog);bindings(catalog);release();schedule()},
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
