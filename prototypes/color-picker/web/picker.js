// The embedding host owns its backdrop, clipboard and optional demo tools.
function mountIris(stage,model,host) {
  const card=stage.querySelector(".iris");
  stage.classList.add("iris-stage");
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const contrast=matchMedia("(prefers-reduced-transparency: reduce), (prefers-contrast: more), (forced-colors: active)");
  const abort=new AbortController();
  const listen=(el,key,fn)=>el.addEventListener(key,fn,{signal:abort.signal});
  const plate=irisSurface(stage,card,model,host);
  const rtl=()=>getComputedStyle(stage).direction==="rtl";
  let frame,raf=0,last=0,pointer=null,disposed=false;
  function update() {
    if (!disposed && !raf) raf=requestAnimationFrame(paint);
  }
  function bounds() {
    const r=stage.getBoundingClientRect();
    model.view({width:r.width,height:r.height,touch:host.touch?.(),hinge:host.hinge?.(r),scale:host.scale?.()||1});
    return r;
  }
  function paint(now) {
    raf=0;
    const r=bounds(),view=host.backdrop();
    if (!view.image.complete || !view.image.naturalWidth) return;
    const before=frame;
    frame=model.frame(last?now-last:0,reduced.matches);
    last=frame.moving?now:0;
    if (frame.moving) update();
    plate.draw(frame,{view,dx:r.left-view.left,dy:r.top-view.top,width:r.width,rtl:rtl(),opaque:contrast.matches});
    host.present?.(frame);
    if (!before) return;
    if (before.rgba!==frame.rgba) host.input?.(frame.rgba);
    if (before.revision!==frame.revision) host.change?.(frame.rgba);
  }
  function dispatch(kind,fields={}) {
    const copied=model.send(kind,fields);
    if (copied) host.copy(copied);
    update();
    return copied;
  }
  function release() {
    const id=pointer;pointer=null;
    if (id!==null && card.hasPointerCapture(id)) card.releasePointerCapture(id);
  }
  function cancel() { release();dispatch("cancel") }
  function where(e) {
    const r=bounds();
    return {x:rtl()?r.right-e.clientX:e.clientX-r.left,y:e.clientY-r.top};
  }
  listen(card,"pointerdown",e=>{
    if (!e.isPrimary || pointer!==null) { cancel();return }
    const el=e.target.closest("[data-id]");
    if (e.button!==0 || !el || el.tagName==="BUTTON") return;
    e.preventDefault();
    pointer=e.pointerId;card.setPointerCapture(pointer);
    dispatch("down",where(e));
  });
  listen(card,"pointermove",e=>{
    if (e.pointerId===pointer) dispatch("move",where(e));
  });
  listen(card,"pointerup",e=>{
    if (e.pointerId!==pointer) return;
    release();dispatch("up",where(e));
  });
  for (const event of ["pointercancel","lostpointercapture"]) listen(card,event,e=>{
    if (pointer===e.pointerId) cancel();
  });
  listen(card,"click",e=>{
    const button=e.target.closest("button");
    if (button) dispatch("activate",{value:button.dataset.id});
  });
  listen(card,"input",e=>{
    if (e.target.dataset.axis) dispatch("set",{value:e.target.dataset.axis,x:e.target.valueAsNumber});
  });
  listen(card,"keydown",e=>{
    if (e.defaultPrevented || e.isComposing || e.altKey || e.ctrlKey || e.metaKey) return;
    let axis=e.target.dataset.axis;
    if (!axis) return;
    const sign=rtl()?-1:1;
    const step=e.shiftKey?10:1;
    const delta={ArrowLeft:-step*sign,ArrowRight:step*sign,ArrowUp:step,ArrowDown:-step,PageUp:10,PageDown:-10}[e.key];
    if (!delta && e.key!=="Home" && e.key!=="End") return;
    e.preventDefault();
    if (e.target.closest(".field") && e.key.startsWith("Arrow")) {
      axis=["ArrowUp","ArrowDown"].includes(e.key)?"value":"saturation";
      card.querySelector('[data-axis="'+axis+'"]').focus({preventScroll:true});
    }
    if (delta) dispatch("adjust",{value:axis,x:delta});
    else dispatch("set",{value:axis,x:e.key==="Home"?0:axis==="hue"?360:100});
  });
  const keyboard=host.shortcuts?document:card;
  listen(keyboard,"keydown",e=>{
    if (e.defaultPrevented || e.isComposing || e.altKey || host.editing?.(e.target)) return;
    const cmd=e.ctrlKey||e.metaKey;
    if (e.key==="Escape") {
      e.preventDefault();if (pointer!==null) cancel();else dispatch("activate",{value:"spectrum"});
    } else if (cmd && !e.shiftKey && ["z","c"].includes(e.key.toLowerCase())) {
      e.preventDefault();
      if (!e.repeat) dispatch("activate",{value:e.key.toLowerCase()==="c"?"copy":"undo"});
    }
  });
  listen(keyboard,"paste",e=>{
    if (e.defaultPrevented || host.editing?.(e.target)) return;
    const value=e.clipboardData?.getData("text/plain");
    if (value && dispatch("paste",{value})!==null) e.preventDefault();
  });
  listen(window,"blur",cancel);
  listen(reduced,"change",update);listen(contrast,"change",update);
  const observer=new ResizeObserver(update); observer.observe(stage);
  update();
  return {get frame(){return frame},dispatch,cancel,update,close(){
    if (disposed) return;
    disposed=true;abort.abort();observer.disconnect();release();
    cancelAnimationFrame(raf);plate.close();model.close();
    stage.classList.remove("iris-stage");
  }};
}
