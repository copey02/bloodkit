// The host owns the artwork and destination content. Blood owns hit testing,
// selection, the spring and the material, including software-only viewers.
function mountTabs(root, bar, items, host) {
  const media = matchMedia("(prefers-reduced-motion: reduce)");
  const contrast = matchMedia("(prefers-contrast: more)");
  const flat = matchMedia("(prefers-reduced-transparency: reduce)");
  const controller = new AbortController(), {signal} = controller;
  const software = canvasGlass(), meter = photoMeter();
  let frame, raf=0, last=0, speed=1, pointer=null, engine, surfaces=[];
  let active=-1;
  function update() {
    if (!raf && !document.hidden && !signal.aborted) raf = requestAnimationFrame(draw);
  }
  function resetSurfaces(next) {
    for (const c of surfaces) c.remove();
    surfaces = Array.from({length:3}, () => {
      const c = document.createElement("canvas");
      c.setAttribute("aria-hidden","true");
      return c;
    });
    root.prepend(...surfaces);
    engine = next;
  }
  function paint(f, backdrop) {
    const next = host.renderer() || software;
    if (engine!==next) resetSurfaces(next);
    const opaque = flat.matches || contrast.matches;
    const view = {width:backdrop.w, height:backdrop.h, image:host.image};
    const ratio = engine===software && (f.moving || f.held) ? 1 : Math.min(3,devicePixelRatio);
    function region(r, lift=0) {
      return {x:r.x-backdrop.left, y:r.y-backdrop.top, w:r.w, h:r.h,
        radius:Math.min(r.w,r.h)/2, bx:0, by:0, br:0, tension:lift, opacity:1};
    }
    const main = region(f.plate), detached = region(f.detached);
    const luma = opaque ? -1 : meter(view,main);
    const glass = bar.glass(luma,host.dark(),opaque);
    function surface(i,box,p,material) {
      const canvas = surfaces[i];
      canvas.hidden = box.w===0;
      if (canvas.hidden) return;
      canvas.style.left = box.x+"px"; canvas.style.top = box.y+"px";
      engine.draw(canvas,p,view,material,ratio,opaque);
    }
    try {
      surface(0,f.plate,main,glass.plate);
      surface(1,f.detached,detached,glass.plate);
      surface(2,f.lens,region(f.lens,f.lift),glass.lens);
    } catch (error) {
      if (engine===software) throw error;
      host.fallback();
    }
    root.style.setProperty("--tab-ink",glass.plate[3]?"#0c1017":"#fff");
    root.style.setProperty("--tab-cut",glass.plate[3]?"#e8f5ff":"#102e4b");
  }
  function release() {
    if (pointer===null) return;
    const id=pointer; pointer=null;
    if (root.hasPointerCapture(id)) root.releasePointerCapture(id);
  }
  function cancel() {
    if (pointer===null) return;
    release(); bar.input("cancel",0,0,0); update();
  }
  function change(action,focus=false) {
    cancel(); wake();
    action();
    draw(performance.now());
    if (focus) buttons[frame.active]?.button.focus({preventScroll:true});
  }
  function wake() {
    // An old timestamp would advance the entire transition on its first tick.
    if (!frame?.moving) last=performance.now();
  }
  const buttons = items.map(({label, icon},i) => {
    const button = document.createElement("button"), group=document.createElement("span");
    button.type="button"; button.setAttribute("role","tab");
    button.setAttribute("aria-label",label);
    button.id=root.id+"-tab-"+i;
    button.setAttribute("aria-controls",host.panel.id);
    group.className="tab-content";
    const caption=document.createElement("span");
    caption.className="tab-caption"; caption.textContent=label;
    const glyph=host.symbol(icon);
    group.append(glyph,caption); button.append(group); root.append(button);
    button.addEventListener("click",e=>{
      // Keyboard, assistive technology and programmatic activation. A real
      // pointer commits only once, on release, possibly over a different tab.
      if (!e.detail) change(()=>bar.select(i),true);
    },{signal});
    return {button,group,glyph,caption};
  });
  function draw(now) {
    if (raf) cancelAnimationFrame(raf);
    raf=0;
    if (!host.image.complete || !host.image.naturalWidth) return;
    const dt = last ? Math.max(0,now-last) : 0;
    last = Math.max(last,now);
    const f = frame = bar.frame({width:root.clientWidth,height:root.clientHeight,
      reduced:media.matches,rtl:getComputedStyle(root).direction==="rtl",
      scale:host.scale(),...host.extent()},dt*speed);
    if (!f.held) release();
    if (active!==f.active && buttons[f.active]) {
      active=f.active;
      host.panel.setAttribute("aria-labelledby",buttons[active].button.id);
      host.onSelect?.(active);
    }
    const backdrop=host.present(f.crop);
    root.style.visibility=f.items.length?"visible":"hidden";
    if (!f.items.length) return;
    paint(f,backdrop);
    root.toggleAttribute("data-held",f.held && !f.outside);
    f.items.forEach((cell,i)=>{
      const {button,group,glyph,caption}=buttons[i], {hit:r}=cell;
      const detached=f.detached.w>0 && i===items.length-1;
      const label=!detached && f.font>0;
      Object.assign(button.style,{left:(r.x-r.w/2)+"px",top:(r.y-r.h/2)+"px",width:r.w+"px",height:r.h+"px"});
      group.style.marginLeft=(cell.x-r.x)*2+"px";
      group.style.width=Math.max(1,cell.w-8)+"px";
      group.style.fontSize=f.font+"px";
      const side=detached?f.icon+3:f.icon;
      glyph.setAttribute("width",side); glyph.setAttribute("height",side);
      caption.hidden=!label;
      button.title=label?"":items[i].label;
      button.setAttribute("aria-selected",String(f.active===i));
      button.tabIndex=f.active===i?0:-1;
      button.toggleAttribute("data-highlight",f.highlight===i);
    });
    if (f.moving) update();
  }
  function send(e,phase) {
    const rect=root.getBoundingClientRect();
    wake();
    bar.input(phase,e.clientX-rect.left,e.clientY-rect.top,e.timeStamp);
    update();
  }
  root.addEventListener("pointerdown",e=>{
    if (pointer!==null || !e.isPrimary || e.button!==0 || !e.target.closest('[role="tab"]')) return;
    e.preventDefault();
    pointer=e.pointerId; root.setPointerCapture(pointer); send(e,"down");
  },{signal});
  root.addEventListener("pointermove",e=>{ if(e.pointerId===pointer) send(e,"move") },{signal});
  root.addEventListener("pointerup",e=>{
    if (e.pointerId!==pointer) return;
    release(); send(e,"up");
    if (root.contains(document.activeElement)) change(()=>{},true);
  },{signal});
  for (const type of ["lostpointercapture","pointercancel"])
    root.addEventListener(type,e=>{ if(e.pointerId===pointer) cancel() },{signal});
  root.addEventListener("keydown",e=>{
    if (e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
    if (e.key==="Home" || e.key==="End") change(()=>bar.select(e.key==="Home"?0:items.length-1),true);
    else if (e.key==="ArrowLeft" || e.key==="ArrowRight") change(()=>bar.arrow(e.key==="ArrowRight"),true);
    else if (e.key==="Escape") cancel();
    else return;
    e.preventDefault();
  },{signal});
  for (const pref of [media,flat,contrast]) pref.addEventListener("change",update,{signal});
  addEventListener("blur",cancel,{signal});
  document.addEventListener("visibilitychange",()=>{
    if (document.hidden) { cancel(); cancelAnimationFrame(raf); raf=last=0 }
    else update();
  },{signal});
  const observer=new ResizeObserver(update);
  observer.observe(root);
  return {
    get frame(){return frame},
    configure(style,rate=1) { cancel(); speed=rate; bar.configure(style); update() },
    select(i) { change(()=>bar.select(i)) },
    arrow(right) { change(()=>bar.arrow(right)) },
    cancel, update,
    close() { cancel(); cancelAnimationFrame(raf); controller.abort(); observer.disconnect(); root.replaceChildren(); bar.close() }
  };
}
