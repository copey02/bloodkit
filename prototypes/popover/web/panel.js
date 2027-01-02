// A glass layer behind ordinary DOM content. The frame can come from
// model.frame() with any anchor or from the trail demo's model.guide().
function mountPanel(stage,card,model,host) {
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const solid=matchMedia("(prefers-reduced-transparency: reduce), (prefers-contrast: more), (forced-colors: active)");
  const meter=photoMeter(),cpu=canvasGlass();
  const layers=[false,true].map(()=>{
    const canvas=document.createElement("canvas");
    canvas.className="optics";
    canvas.setAttribute("aria-hidden","true");
    canvas.hidden=true;
    stage.insertBefore(canvas,card);
    return canvas;
  });
  let raf=0,last=0,frame=null,disposed=false,held=null;
  function update() {
    if (!disposed && !raf) raf=requestAnimationFrame(paint);
  }
  function paint(now) {
    raf=0;
    if (disposed) return;
    const elapsed=last?Math.max(0,now-last)*host.speed():0;
    const rect=stage.getBoundingClientRect();
    const view=host.backdrop(), dx=rect.left-view.left, dy=rect.top-view.top;
    const v={width:stage.clientWidth,height:stage.clientHeight,compact:host.compact(),reduced:reduced.matches};
    const f=frame=host.measure(v,view,dx,dy,elapsed),r=f.body;
    last=f.moving?now:0;
    if (f.moving) update();
    const visible=f.opacity>0 && r.w>0 && r.h>0;
    card.hidden=!visible;
    let ink=true;
    if (visible) {
      const p={x:dx+r.x+r.w/2,y:dy+r.y+r.h/2,w:r.w,h:r.h,radius:f.radius,side:f.side,
        offset:f.offset,arrow:f.arrow,tension:f.tension,opacity:f.opacity};
      const sample=meter(view,p),opaque=solid.matches;
      const glass=model.glass(sample,host.dark(),opaque);
      ink=!!glass[3];
      card.toggleAttribute("data-dark-ink",ink);
      card.toggleAttribute("data-opaque",opaque);
      // Both layers use physical coordinates. An auto inset starts at the right in RTL.
      Object.assign(card.style,{left:"0",top:"0",width:r.w+"px",height:r.h+"px",borderRadius:f.radius+"px",
        transform:"translate3d("+r.x+"px,"+r.y+"px,0)",opacity:f.opacity});
      const gpu=host.renderer();
      const canvas=layers[+!!gpu];
      const scale=Math.min(2,devicePixelRatio||1);
      // Preserve pointer response on the software path. The final frame
      // always paints at full resolution after release.
      const ratio=gpu||(!f.moving&&!f.dragging)?scale:Math.min(1,scale);
      try { (gpu||cpu).draw(canvas,p,view,glass,ratio,opaque) }
      catch (error) {
        if (!gpu) throw error;
        host.fallback(error);
        update();
        return;
      }
      layers[+!gpu].hidden=true;
      canvas.hidden=false;
      canvas.style.left=r.x+r.w/2+"px";
      canvas.style.top=r.y+r.h/2+"px";
    } else for (const layer of layers) layer.hidden=true;
    host.content(f,ink);
    if (!f.held && held!==null) release();
    if (!f.moving && host.settled) host.settled(f);
  }
  const handle=host.handle;
  function release() {
    const id=held;
    held=null;
    if (id!==null && handle.hasPointerCapture(id)) handle.releasePointerCapture(id);
  }
  function drag(e,phase) {
    const y=e.clientY-stage.getBoundingClientRect().top;
    model.input(phase,y,e.timeStamp);
    update();
  }
  function press(e) {
    if (!e.isPrimary || e.button!==0 || held!==null || !frame?.drawer) return;
    e.preventDefault();
    held=e.pointerId;
    handle.setPointerCapture(held);
    drag(e,"down");
  }
  function move(e) {
    if (held===e.pointerId) drag(e,"move");
  }
  function end(e) {
    if (held===null || (e.pointerId!==undefined && held!==e.pointerId)) return;
    drag(e,e.type==="pointerup"?"up":"cancel");
    release();
  }
  const events=[[handle,"pointerdown",press],[handle,"pointermove",move],[handle,"pointerup",end],
    [handle,"pointercancel",end],[handle,"lostpointercapture",end],[window,"blur",end],
    [reduced,"change",update],[solid,"change",update]];
  for (const [target,name,fn] of events) target.addEventListener(name,fn);
  const observer=new ResizeObserver(update);
  observer.observe(stage);
  return {
    update, get frame(){return frame},
    close(){
      disposed=true; cancelAnimationFrame(raf); observer.disconnect();
      for (const [target,name,fn] of events) target.removeEventListener(name,fn);
      release();
      for (const layer of layers) layer.remove();
      model.close();
    }
  };
}
