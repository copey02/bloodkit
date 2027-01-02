// A native dialog owns document modality. Inline previews scope the
// barrier to the host, leaving surrounding documentation interactive.
let nextModal=0;
function mountModal(host,options={}){
  const core=createModal(options.model??null);
  try{
    if(options.style)core.configure(options.style);
    if(options.open)core.send(options.open==="alert"?"confirm":"open");
  }catch(error){core.close();throw error}
  const root=document.createElement("div");
  root.className="vesper";
  host.append(root);
  function child(tag,name){
    const el=document.createElement(tag);
    el.className=name;root.append(el);
    return el;
  }
  let art=child("img","vesper-photo");
  art.alt="";art.draggable=false;art.hidden=true;art.crossOrigin="anonymous";
  const shade=child("div","vesper-shade"),canvas=child("canvas","vesper-ink");
  canvas.setAttribute("aria-hidden","true");
  const ink=sidebarInk(canvas,{
    sunrise:"M2 18H22M6 21H18M6 17A6 6 0 0 1 18 17M12 2V8M8.8 5.2L12 2L15.2 5.2M3.3 8.4L5.3 10.3M20.7 8.4L18.7 10.3M1.5 13.5L3.2 14M22.5 13.5L20.8 14",
    plus:"M4 12H20M12 4V20",minus:"M4 12H20",
    map:"M2 5L8.5 2.5L15.5 5L22 2.5V19L15.5 21.5L8.5 19L2 21.5ZM8.5 2.5V19M15.5 5V21.5",
    mappin:"M12 10V22M16.5 6A4.5 4.5 0 1 1 7.5 6A4.5 4.5 0 1 1 16.5 6",
    clock:"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 6V12L16 14",
    timer:"M21 14A9 9 0 1 1 3 14A9 9 0 1 1 21 14M10 1.5H14M12 2V5M12 14L15 10M19 7L21 5",
    trash:"M3 5H21M9 5V2.5H15V5M5 5L6 20Q6 22 8 22H16Q18 22 18 20L19 5M10 9L10.3 18M14 9L13.7 18",
    "chevron.up":"M4 16L12 8L20 16",
    "exclamationmark.triangle":"M10.6 3Q12 .5 13.4 3L22 19Q23 21.3 20.5 21.3H3.5Q1 21.3 2 19ZM12 9V14M12 17.3V17.7",
    archivebox:"M2 3H22V8H2ZM4 9V19Q4 21 6 21H18Q20 21 20 19V9M9 12H15",
    ...options.symbols
  });
  const dialog=child("dialog","vesper-dialog"),entry=child("div","vesper-entry");
  const name=document.createElement("div");
  name.className="vesper-name";name.hidden=true;name.setAttribute("aria-hidden","true");
  const desc=document.createElement("div");
  desc.className="vesper-description";desc.id="vesper-details-"+(++nextModal);
  dialog.append(desc);dialog.setAttribute("aria-describedby",desc.id);
  const events=new AbortController();
  const listen=(el,type,fn,opts)=>el.addEventListener(type,fn,{...opts,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency: reduce)");
  const contrast=matchMedia("(prefers-contrast: more)");
  const dark=matchMedia("(prefers-color-scheme: dark)");
  const coarse=matchMedia("(pointer: coarse)");
  const nodes=new Map(),blank={naturalWidth:1,naturalHeight:1};
  let image=blank,url,view,current,last=0,raf=0,active=null,closed=false,settingFocus=false;
  let settings={...options},restore=null,lastModal="";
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
    photo.alt="";photo.draggable=false;photo.className="vesper-photo";photo.crossOrigin="anonymous";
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
    const v={dark:settings.dark??dark.matches,width,height,rtl,hinge,touch:settings.touch??(coarse.matches||width<616),
      scale:settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16),
      opaque:settings.opaque??(opaque.matches||contrast.matches)};
    if(active!==null)release("cancel");
    view=v;placeDialog();schedule();
  }
  function crop(){
    const {width,height}=view;
    view.crop={x:0,y:0,width,height,image};
    position(art,{x:0,y:0,w:width,h:height});
  }
  function placeDialog(){
    if(!dialog.open||settings.inline)return;
    const r=root.getBoundingClientRect();
    position(dialog,{x:r.x,y:r.y,w:r.width,h:r.height});
    dialog.scrollTop=0;dialog.scrollLeft=0;
  }
  function focus(id){
    const el=nodes.get(id);
    if(!el||document.activeElement===el)return;
    settingFocus=true;el.focus({preventScroll:true});settingFocus=false;
  }
  function accessibility(f){
    const changed=lastModal!==f.modal;
    const wasInside=root.contains(document.activeElement);
    const modal=!!f.modal;
    const parent=modal?dialog:entry;
    const visible=new Set();
    settingFocus=true;
    if(!lastModal&&modal)restore=document.activeElement;
    if(!modal&&dialog.open)dialog.close();
    root.dataset.modal=f.modal;
    entry.hidden=modal;
    dialog.setAttribute("role",f.modal==="alert"?"alertdialog":"dialog");
    dialog.setAttribute("aria-modal",String(!settings.inline));
    dialog.setAttribute("aria-label",f.title);
    if(desc.textContent!==f.description)desc.textContent=f.description;
    for(const t of f.targets){
      visible.add(t.id);
      let el=nodes.get(t.id);
      if(!el){
        el=document.createElement("button");el.type="button";el.dataset.id=t.id;
        nodes.set(t.id,el);parent.append(el);
      }
      position(el,sidebarBox(t.box,view));
      el.setAttribute("aria-label",t.id==="open"&&f.description?t.label+", "+f.description:t.label);
      if(t.role==="choice")el.setAttribute("aria-pressed",String(t.selected));
      if(t.role==="toggle")el.setAttribute("aria-expanded",String(t.selected));
      if(t.id==="remove")el.setAttribute("aria-haspopup","dialog");
      el.autofocus=f.focus===t.id;
    }
    for(const [id,el] of nodes)if(!visible.has(id)){el.remove();nodes.delete(id)}
    if(modal&&!dialog.open){
      if(settings.inline)dialog.show();else dialog.showModal();
      placeDialog();
    }
    settingFocus=false;
    if(!modal&&changed&&restore?.isConnected&&!root.contains(restore)&&restore!==document.body){
      restore.focus({preventScroll:true});
    }else if((changed||wasInside||modal&&!settings.inline)&&!settings.blocked?.()&&!f.dragging){
      focus(f.focus);
    }
    lastModal=f.modal;
  }
  // Names for controls that only show a symbol. The first waits, its
  // neighbors do not, and the keyboard never waits.
  let named=null,nameTimer,nameEnd=-1e9,tabbed=false;
  function caption(id){
    const t=current?.frame.targets.find(t=>t.id===id);
    if(!t||t.role!=="button"||/^(plus|minus)-/.test(id))return "";
    const b=t.box,inside=i=>{const x=i.box.x+i.box.w/2,y=i.box.y+i.box.h/2;return x>b.x&&x<b.x+b.w&&y>b.y&&y<b.y+b.h};
    const marks=current.frame.ink.filter(inside);
    return marks.some(i=>i.kind==="icon")&&!marks.some(i=>i.kind==="text")?t.label:"";
  }
  function unname(){
    clearTimeout(nameTimer);
    if(!name.hidden)nameEnd=performance.now();
    name.hidden=true;named=null;
  }
  function show(still){
    const t=current.frame.targets.find(t=>t.id===named),text=caption(named);
    if(!text)return;
    const b=sidebarBox(t.box,view);
    (current.frame.modal?dialog:entry).append(name);
    name.textContent=text;name.toggleAttribute("data-still",still);name.hidden=false;
    const above=b.y-name.offsetHeight-8;
    name.style.left=Math.max(8,Math.min(b.x+(b.w-name.offsetWidth)/2,view.width-name.offsetWidth-8))+"px";
    name.style.top=(above<8?b.y+b.h+8:above)+"px";
  }
  function aim(id,still){
    if(id===named)return;
    unname();named=id;
    if(!id||!caption(id))return;
    if(still||performance.now()-nameEnd<300)show(true);
    else nameTimer=setTimeout(()=>{if(!closed)show(false)},500);
  }
  function paint(now){
    raf=0;
    if(!view||closed)return;
    core.view({...view,opaque:view.opaque||image===blank});
    current=core.frame(last?now-last:16.7,settings.reduced??reduced.matches);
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
    crop();
    shade.style.opacity=String(f.shade);
    const scale=Math.max(1,Math.min(2,devicePixelRatio||1));
    // Plates stack in the order they are made. Naming them by presentation
    // keeps an alert's buttons above the alert and not under it.
    surface.draw({...f,lenses:f.lenses.map(l=>({...l,id:f.modal+"-"+l.id}))},view,current.finish,scale);
    ink(f,view,scale);
    if(lastModal!==f.modal)unname();
    accessibility(f);
    if(tabbed&&!f.moving){tabbed=false;aim(f.focus,true)}
    root.dataset.file=file;
    root.toggleAttribute("data-moving",f.moving);
    options.onFrame?.(current);
    if(f.moving)schedule();
  }
  function send(...args){
    const result=core.send(...args);
    schedule();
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
    if(!view||settings.blocked?.()||!e.isPrimary||e.button!==0){
      if(active!==null)release("cancel");
      return;
    }
    e.preventDefault();active=e.pointerId;unname();
    root.dataset.drag=e.target.dataset.id||"surface";
    root.setPointerCapture(active);pointer(e,"down");
  });
  listen(root,"pointermove",e=>{
    if(!view||settings.blocked?.())return;
    if(active===e.pointerId)pointer(e,"move");
    else if(active===null&&e.pointerType!=="touch"){
      pointer(e,"hover");aim(e.target.dataset.id||null,false);
    }
  });
  listen(root,"pointerup",e=>{
    if(active!==e.pointerId)return;
    release();pointer(e,"up");
  });
  for(const event of ["pointercancel","lostpointercapture"])listen(root,event,e=>{
    if(active===e.pointerId)release("cancel");
  });
  listen(root,"pointerleave",()=>{if(active===null){send("hover","",-1,-1);unname()}});
  listen(root,"click",e=>{
    if(!e.detail&&e.target.dataset.id)send("press",e.target.dataset.id);
  });
  listen(root,"focusin",e=>{
    if(settingFocus)return;
    send("focus",e.target.dataset.id||"");tabbed=true;
  });
  listen(root,"focusout",e=>{
    if(!settingFocus&&e.relatedTarget&&!root.contains(e.relatedTarget))send("focus","");
  });
  listen(dialog,"cancel",e=>{e.preventDefault();send("key","escape")});
  listen(window,"scroll",placeDialog,{capture:true,passive:true});
  listen(window,"keydown",e=>{
    if(!current||settings.blocked?.()||e.defaultPrevented||e.isComposing||e.metaKey||e.altKey||e.ctrlKey)return;
    if(!root.contains(e.target)&&!(settings.globalKeys&&e.target===document.body))return;
    let key=({arrowup:"up",arrowdown:"down",arrowleft:"left",arrowright:"right",delete:"remove",
      enter:"enter"," ":"space",escape:"escape",tab:e.shiftKey?"backtab":"tab"})[e.key.toLowerCase()];
    if(!key||key==="tab"&&!current.frame.modal)return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    e.preventDefault();
    if(e.repeat&&["enter","space","escape","remove"].includes(key))return;
    if(active!==null)release();
    const id=e.target.dataset?.id;
    if(id&&id!==current.frame.focus&&["enter","space","tab","backtab"].includes(key))core.send("focus",id);
    unname();tabbed=["tab","backtab","left","right"].includes(key);
    send("key",key);
  });
  listen(window,"blur",()=>release("cancel"));
  listen(document,"visibilitychange",()=>{if(document.hidden)release("suspend");else size()});
  for(const mq of [dark,reduced,coarse,contrast,opaque])listen(mq,"change",size);
  const observer=new ResizeObserver(size);
  observer.observe(root);size();
  return {
    root,send,inspect(x,y){return send("inspect","",view.rtl?view.width-x:x,y)},open(){return send("open")},confirm(){return send("confirm")},dismiss(){return send("dismiss")},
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
      closed=true;clearTimeout(nameTimer);events.abort();observer.disconnect();cancelAnimationFrame(raf);
      if(dialog.open)dialog.close();surface.close();core.close();nodes.clear();root.remove();
    }
  };
}
