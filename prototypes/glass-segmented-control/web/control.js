// A mount owns one model, a radiogroup and its GPU resources. The host
// supplies a rectangle, an optional object-fit:cover image and callbacks.
function mountPrism(root,options) {
  const config={mode:0,label:"Choose one",items:[],...options};
  const model=createPrism(config.items,config.selected??0);
  const group=document.createElement("div");
  group.className="prism-clear";
  group.setAttribute("role",config.onToggle?"group":"radiogroup");
  const abort=new AbortController(),signal=abort.signal;
  const listen=(el,key,fn)=>el.addEventListener(key,fn,{signal});
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const solid=matchMedia("(prefers-reduced-transparency: reduce)");
  const contrast=matchMedia("(prefers-contrast: more)");
  const measure=document.createElement("canvas").getContext("2d");
  const surface=prismSurface(group,()=>draw(),config.onBackend,config.gpu!==false);
  let rtl,scale,view,mask,buttons=[],frame,pointer,pressRect;
  let request=0,last=0,closed=false,preview,sequence=0;
  root.append(group);
  // A filter fills like a drop from its center. The spring keeps its speed when it turns around.
  const fill={at:+!!config.pressed,speed:0};
  function flow(ms,snap) {
    const goal=+!!config.pressed,w=28,dt=ms/1000;
    if(snap) { fill.at=goal;fill.speed=0;return false }
    const d=fill.at-goal,k=fill.speed+d*w,decay=Math.exp(-w*dt);
    fill.at=goal+(d+k*dt)*decay;fill.speed=(fill.speed-k*w*dt)*decay;
    if(Math.abs(fill.at-goal)<.002&&Math.abs(fill.speed)<.05) { fill.at=goal;fill.speed=0;return false }
    return true;
  }
  // Symbols without a label get a name. The first waits, its neighbors follow at once.
  const tip=document.createElement("div");
  tip.className="prism-tip";tip.hidden=true;tip.setAttribute("aria-hidden","true");group.append(tip);
  let waiting=0,warm=-1e9;
  function unname() {
    clearTimeout(waiting);
    if(!tip.hidden) { tip.hidden=true;warm=performance.now() }
  }
  function name(i,now) {
    unname();
    if(closed||pointer!=null||config.onToggle||frame?.layout.rail.label) return;
    const show=()=>{
      const {hit,accessible}=mask.cells[i];
      tip.textContent=accessible;
      tip.toggleAttribute("data-instant",now||performance.now()-warm<300);
      tip.style.insetInlineStart=hit.x+hit.w/2+"px";tip.hidden=false;
    };
    if(now||performance.now()-warm<300) show();else waiting=setTimeout(show,500);
  }

  function readLayout() {
    if(closed) return;
    const box=root.getBoundingClientRect();
    rtl=getComputedStyle(root).direction==="rtl";
    scale=Math.min(3,Math.max(1,window.devicePixelRatio||1));
    const type=config.scale??parseFloat(getComputedStyle(document.documentElement).fontSize)/16;
    measure.font=prismFont(model.labelSize(type));
    let widest=0;
    for(const item of config.items) widest=Math.max(widest,measure.measureText(item.label).width);
    const hinge=typeof config.hinge==="function"?config.hinge(box):config.hinge;
    model.view({width:box.width,height:box.height,touch:matchMedia("(pointer: coarse)").matches,scale:type,hinge},widest);
    const next=model.frame(0,reduced.matches);
    const {body}=next.layout;
    if(!next.held && pointer!=null) release();
    group.hidden=!body.w;
    if(!group.hidden) {
      const x=rtl?box.width-body.x-body.w:body.x;
      Object.assign(group.style,{left:x+"px",top:body.y+"px",width:body.w+"px",height:body.h+"px"});
      const image=config.image;
      const rect=image?.getBoundingClientRect()||box;
      view={x:x+box.left-rect.left,y:body.y+box.top-rect.top,width:rect.width,height:rect.height,
        image:image||{naturalWidth:1,naturalHeight:1}};
      mask=prismMask(model,next.layout,config.items,scale,rtl,config.drawIcon);
      for(const [i,b] of buttons.entries()) {
        const {hit,accessible}=mask.cells[i];
        b.setAttribute("aria-label",accessible);
        const {pad}=next.layout.rail;
        b.style.padding=pad+"px 0";
        if(!i) b.style.paddingInlineStart=pad+"px";
        if(i===buttons.length-1) b.style.paddingInlineEnd=pad+"px";
        Object.assign(b.style,{insetInlineStart:hit.x+"px",width:hit.w+"px",height:hit.h+"px"});
      }
    }
    draw();
  }
  function refreshButtons() {
    const focused=group.contains(document.activeElement);
    for(const b of buttons) b.remove();
    buttons=config.items.map((item,i)=>{
      const b=document.createElement("button");
      b.className="option";b.type="button";if(!config.onToggle)b.setAttribute("role","radio");
      b.setAttribute("aria-disabled",String(!!item.disabled));
      b.onpointerenter=e=>{if(e.pointerType==="mouse")name(i,false)};
      b.onpointerleave=unname;b.onblur=unname;
      b.onfocus=()=>{if(b.matches(":focus-visible"))name(i,true)};
      // Keyboard clicks carry no detail. Their changes land at once.
      b.onclick=config.onToggle?e=>{config.onToggle(e);if(!e.detail){flow(0,true);draw()}}:(e=>{if(e.detail===0&&!item.disabled) navigate("select",i)});
      group.append(b);return b;
    });
    return focused;
  }
  function draw(now=performance.now()) {
    if(closed) return;
    const elapsed=last?Math.max(0,now-last):0;
    last=Math.max(last,now);
    frame=model.frame(elapsed*(config.speed?.()??1),reduced.matches);
    if(config.onToggle) {
      const flowing=flow(elapsed*(config.speed?.()??1),reduced.matches);
      frame.lens.moving||=flowing;frame.active=fill.at>.02;
      const size=Math.min(1,fill.at);
      frame.lens.width*=size;frame.lens.height*=.45+.55*size;
      frame.lens.radius=Math.min(frame.lens.width,frame.lens.height)/2;
    }
    const current=frame.active?frame.preview:null;
    if(current!==preview) { preview=current;config.onPreview?.(preview) }
    if(closed||group.hidden) { last=0;return }
    for(const [i,b] of buttons.entries()) {
      if(config.onToggle){
        b.setAttribute("aria-pressed",String(!!config.pressed));
        continue;
      }
      const checked=frame.active && i===frame.choice;
      if(b.getAttribute("aria-checked")!==String(checked)) {
        b.tabIndex=checked?0:-1;b.setAttribute("aria-checked",String(checked));
      }
    }
    group.toggleAttribute("data-held",frame.held);
    const mirrored=rtl?{...frame,lens:{...frame.lens,cx:frame.layout.body.w-frame.lens.cx}}:frame;
    const flat=!config.image || !!config.opaque || solid.matches || contrast.matches;
    surface.draw(model,mirrored,view,mask,scale,config.grade?.(current)??0,!!config.dark,flat);
    if(frame.lens.moving&&!request) request=requestAnimationFrame(t=>{request=0;draw(t)});
    if(!request) last=0;
  }
  function send(kind,fields) {
    const changed=model.send(kind,fields);
    draw();
    if(changed!=null) config.onChange?.(changed);
  }
  function release() {
    const id=pointer;pointer=null;
    if(id!=null&&group.hasPointerCapture(id)) group.releasePointerCapture(id);
  }
  function stopReplay() {
    if(!sequence) return;
    clearTimeout(sequence);sequence=0;model.send("cancel");
  }
  function cancel() {
    stopReplay();
    release();
    if(!closed) send("cancel");
  }
  function focus() {
    if(!closed&&frame.active) buttons[frame.choice]?.focus({preventScroll:true});
  }
  function navigate(action,index=0) {
    stopReplay();release();send(action,{index});focus();
  }
  function point(e) {
    return {x:rtl?pressRect.right-e.clientX:e.clientX-pressRect.left,
      y:e.clientY-pressRect.top,touch:e.pointerType!=="mouse"};
  }
  listen(group,"pointerdown",e=>{
    unname();
    if(config.onToggle||e.button!==0) return;
    e.preventDefault();
    if(pointer!=null || !e.isPrimary) {cancel();return}
    stopReplay();
    pressRect=group.getBoundingClientRect();
    send("down",point(e));
    if(!closed&&frame.held) { pointer=e.pointerId;group.setPointerCapture(pointer) }
  });
  listen(group,"pointermove",e=>{if(pointer===e.pointerId) send("move",point(e))});
  listen(group,"pointerup",e=>{
    if(pointer!==e.pointerId) return;
    const moveFocus=group.contains(document.activeElement);
    release();send("up",point(e));
    if(moveFocus) focus();
  });
  for(const key of ["pointercancel","lostpointercapture"]) listen(group,key,e=>{
    if(pointer===e.pointerId) cancel();
  });
  listen(window,"blur",cancel);
  listen(document,"visibilitychange",()=>{if(document.hidden) cancel()});
  listen(document,"keydown",e=>{
    if(config.onToggle)return;
    if(e.key==="Escape" && (pointer!=null||sequence)) { cancel();return }
    if(group.hidden||e.metaKey||e.ctrlKey||e.altKey||e.isComposing||e.defaultPrevented) return;
    const local=group.contains(e.target);
    if(!local && (!config.shortcuts || ![document.body,root].includes(e.target))) return;
    const action={ArrowLeft:rtl?"next":"previous",ArrowRight:rtl?"previous":"next",
      ArrowUp:"previous",ArrowDown:"next",Home:"first",End:"last"}[e.key];
    if(!action) return;
    e.preventDefault();navigate(action);
  });
  function replay() {
    if(closed||group.hidden||!frame.active||reduced.matches) return;
    cancel();
    const home=frame.choice;
    const destinations=buttons.map((_,i)=>i).filter(i=>i!==home&&!config.items[i].disabled);
    // Synthetic presses exercise the same spring. They never commit a selection.
    function step() {
      const i=destinations.shift();
      model.send("cancel");
      if(i==null) { sequence=0;draw();return }
      const {hit}=model.cell(i);
      send("down",{x:hit.x+hit.w/2,y:hit.h/2});
      sequence=setTimeout(step,470/(config.speed?.()||1));
    }
    step();
  }
  function update(patch={}) {
    if(closed) return;
    const replace="items" in patch || "selected" in patch;
    if(replace||"mode" in patch) stopReplay();
    if(replace) model.items(patch.items??config.items,patch.selected);
    Object.assign(config,patch);
    group.setAttribute("aria-label",config.label);
    model.configure({...config.style,mode:config.mode});
    const refocus=replace&&refreshButtons();
    readLayout();
    if("image" in patch) surface.image(config.image);
    if(refocus) focus();
  }
  function close() {
    if(closed) return;
    closed=true;clearTimeout(sequence);clearTimeout(waiting);cancelAnimationFrame(request);
    abort.abort();observer.disconnect();release();
    group.remove();surface.close();model.close();
  }
  const observer=new ResizeObserver(readLayout);
  try {
    refreshButtons();update();surface.image(config.image);
    observer.observe(root);
    for(const pref of [solid,contrast,reduced]) listen(pref,"change",()=>{cancel();readLayout()});
    listen(window,"resize",readLayout);
    document.fonts.ready.then(()=>{if(!closed) readLayout()});
  } catch(error) { close();throw error }
  return {get value(){return frame.active?frame.choice:null},get frame(){return frame},
    update,replay,cancel,close,literal:model.literal};
}
