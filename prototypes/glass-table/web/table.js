function mountCairn(host,options={}){
  const core=createCairn(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),stage=document.createElement("div");
  const canvas=document.createElement("canvas"),spacer=document.createElement("div");
  const controls=document.createElement("div"),live=document.createElement("span");
  root.className="cairn";root.tabIndex=-1;root.setAttribute("role","region");
  stage.className="cairn-surface";controls.className="cairn-access";
  canvas.setAttribute("aria-hidden","true");spacer.setAttribute("aria-hidden","true");
  live.className="cairn-live";live.setAttribute("role","status");live.setAttribute("aria-atomic","true");
  stage.append(canvas,controls,live);root.append(stage,spacer);host.append(root);
  const access=cairnAccess(controls);
  const events=new AbortController();
  const listen=(el,event,fn,extra)=>el.addEventListener(event,fn,{...extra,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion:reduce)"),opaque=matchMedia("(prefers-reduced-transparency:reduce)");
  const contrast=matchMedia("(prefers-contrast:more)"),touch=matchMedia("(pointer:coarse)");
  let closed=false,drawing=false,raf=0,last=0,current,view,moveFocus=false;
  let pointer=null,dirty=false;
  const blocked=()=>closed||options.blocked?.();
  function redraw(){
    if(!closed&&!raf)raf=requestAnimationFrame(draw);
  }
  const surface=cairnSurface(canvas,redraw,options);
  function draw(time=performance.now()){
    if(closed||drawing)return;
    if(raf)cancelAnimationFrame(raf);
    raf=0;
    const width=stage.clientWidth,height=stage.clientHeight;
    if(!width||!height)return;
    drawing=true;
    try{
      const rtl=getComputedStyle(root).direction==="rtl";
      const hinge=options.hinge||{};
      const scale=options.scale??(parseFloat(getComputedStyle(document.documentElement).fontSize)/16);
      view={width,height,offset:root.scrollTop,touch:touch.matches,scale,rtl,
        opaque:opaque.matches||contrast.matches||!!options.opaque,
        hinge:rtl&&hinge.w?{...hinge,x:width-hinge.x-hinge.w}:hinge};
      core.view(view);
      current=core.frame(last?Math.max(0,time-last):16,reduced.matches||!!options.reduced);
      const f=current.frame,active=controls.contains(document.activeElement)?document.activeElement.dataset.id:null;
      last=f.moving?time:0;
      root.setAttribute("aria-label",options.label||f.title);
      spacer.style.height=Math.ceil(Math.max(0,f.extent-height))+"px";
      if(f.jump&&Math.abs(f.offset-root.scrollTop)>.5)root.scrollTop=f.offset;
      surface.draw(current,view);
      access.update(f,view);
      if(f.message)live.textContent=f.message;
      if(moveFocus&&!blocked()){
        const target=access.get(f.focus);
        (target||root).focus({preventScroll:true});
      }else if(active&&!blocked()){
        // Reordering a surviving row can drop DOM focus in browsers
        // without state-preserving moves. Never steal focus from a host.
        const next=access.get(active)||root;
        if(document.activeElement!==next)next.focus({preventScroll:true});
      }
      moveFocus=false;
      if(f.moving)redraw();
    }finally{drawing=false}
  }
  function dispatch(kind,id="",input={}){
    if(blocked())return;
    const c=core.send(kind,id,input);
    if(!c.handled)return c;
    if(kind==="key"||input.keyboard)moveFocus=true;
    if(["focus","hover","blur"].includes(kind)){redraw();return c}
    draw();
    if(c.action==="copy"){
      if(options.onCopy)options.onCopy(c.text);
      else if(navigator.clipboard)navigator.clipboard.writeText(c.text).catch(e=>options.onError?.(e));
    }
    if(!["hover","blur","focus"].includes(c.action))options.onChange?.(c);
    return c;
  }
  const idOf=e=>e.target.closest?.("button[data-id]")?.dataset.id||"";
  listen(root,"scroll",()=>{
    if(pointer&&Math.abs(root.scrollTop-pointer.offset)>2)dirty=true;
    redraw();
  },{passive:true});
  listen(stage,"pointerdown",e=>{
    dirty=false;
    pointer=e.isPrimary&&e.button===0?{id:idOf(e),x:e.clientX,y:e.clientY,offset:root.scrollTop}:null;
  });
  listen(stage,"pointermove",e=>{
    if(pointer&&Math.hypot(e.clientX-pointer.x,e.clientY-pointer.y)>8)dirty=true;
  },{passive:true});
  // A release outside the original button may never generate a click.
  // Keep its record for click validation, but stop suppressing Tab focus.
  listen(window,"pointerup",e=>{if(pointer&&e.isPrimary)pointer.released=true},{capture:true});
  listen(stage,"pointercancel",()=>{pointer=null;dirty=true});
  listen(stage,"pointerover",e=>{
    if(e.pointerType==="mouse"&&!e.buttons&&!blocked())dispatch("hover",idOf(e));
  });
  listen(stage,"pointerleave",()=>{if(!blocked())dispatch("hover")});
  listen(controls,"click",e=>{
    const id=idOf(e),keyboard=e.detail===0;
    const ok=keyboard||(!dirty&&pointer?.id===id&&Math.abs(root.scrollTop-pointer.offset)<=2);
    pointer=null;
    if(!id||!ok||blocked())return;
    if(keyboard)core.send("focus",id);
    dispatch("press",id,{command:e.metaKey||e.ctrlKey,shift:e.shiftKey,keyboard});
  });
  listen(root,"focusin",e=>{
    if(!drawing&&!blocked()&&idOf(e)&&(!pointer||pointer.released))dispatch("focus",idOf(e));
  });
  listen(root,"focusout",e=>{
    if(!drawing&&!closed&&!root.contains(e.relatedTarget)){core.send("blur");redraw()}
  });
  listen(root,"keydown",e=>{
    if(blocked()||e.defaultPrevented||e.altKey||e.isComposing)return;
    let key=e.key.toLowerCase();
    const command=e.metaKey||e.ctrlKey;
    if(key==="tab")return; // native Tab can always leave an embedded table
    if(key===" ")key="space";
    if(key.startsWith("arrow"))key=key.slice(5);
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(command&&!["a","c","up","down"].includes(key))return;
    if(e.repeat&&["space","enter"].includes(key)){e.preventDefault();return}
    const id=idOf(e);
    if(id&&id!==current.frame.focus)core.send("focus",id);
    if(dispatch("key","",{key,shift:e.shiftKey,command})?.handled)e.preventDefault();
  });
  const observer=new ResizeObserver(redraw);
  observer.observe(stage);
  for(const media of [touch,reduced,opaque,contrast])listen(media,"change",redraw);
  listen(window,"resize",redraw);
  draw();
  return {
    get state(){return current},
    get element(){return root},
    snapshot:()=>core.snapshot(),
    configure(style={}){core.configure(style);redraw()},
    update(model){core.update(model);redraw()},
    focus(id){
      if(blocked()||!access.get(id))return false;
      pointer=null;moveFocus=true;core.send("focus",id);draw();return true;
    },
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      surface.close();root.remove();core.close();
    }
  };
}
