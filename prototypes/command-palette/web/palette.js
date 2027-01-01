function mountPalette(stage,trigger,model,host) {
  const card=stage.querySelector('[role="dialog"]'),input=card.querySelector("input");
  const results=card.querySelector('[role="listbox"]');
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const contrast=matchMedia("(prefers-reduced-transparency: reduce), (prefers-contrast: more), (forced-colors: active)");
  const abort=new AbortController();
  const listen=(el,key,fn)=>el.addEventListener(key,fn,{signal:abort.signal});
  let frame,raf=0,last=0,pointer=null,disposed=false,focus=false,composing=false,opened=false;
  let wheel=0,wheelAt=0;
  const plate=paletteSurface(stage,card,model,{...host,composing:()=>composing});
  const rtl=()=>getComputedStyle(stage).direction==="rtl";
  function update() {
    if (!disposed && !raf) raf=requestAnimationFrame(paint);
  }
  function bounds() {
    const r=stage.getBoundingClientRect();
    model.view({width:r.width,height:r.height,touch:host.touch(),hinge:host.hinge?.(r)});
    return r;
  }
  function paint(now) {
    raf=0;
    const r=bounds(),view=host.backdrop();
    if (!view.image.complete || !view.image.naturalWidth) return;
    const before=frame;
    frame=model.frame(last?Math.max(0,now-last):0,reduced.matches,host.speed());
    last=frame.moving?now:0;
    if (frame.moving) update();
    plate.draw(frame,{view,dx:r.left-view.left,dy:r.top-view.top,width:r.width,rtl:rtl(),opaque:contrast.matches});
    trigger.setAttribute("aria-expanded",String(opened));
    trigger.hidden=opened || !frame.trigger.w;
    const b=frame.trigger;
    Object.assign(trigger.style,{left:(rtl()?r.width-b.x-b.w:b.x)+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px",
      opacity:Math.max(0,1-frame.progress*1.35)});
    if (focus) {
      const target=opened?input:trigger;
      if (!host.editing(document.activeElement)) target.focus({preventScroll:true});
      focus=false;
    }
    if (opened && (frame.query!==before?.query || frame.count!==before?.count || !before?.opened))
      host.announce(frame.count===1?"1 result":frame.count+" results");
    host.present(frame);
  }
  function dispatch(kind,fields={}) {
    const result=model.send(kind,fields);
    opened=result.opened;
    if (kind==="show") {
      composing=false;
      focus=!host.touch() || !!fields.keyboard;
      input.value=fields.value||"";
    } else if (!opened && card.contains(document.activeElement)) {
      composing=false;input.blur();focus=true;
    }
    update();
    if (result.id) host.run(result);
    return result;
  }
  function key(value) { dispatch("key",{value}) }
  function release() {
    const id=pointer;
    pointer=null;
    if (id!==null && stage.hasPointerCapture(id)) stage.releasePointerCapture(id);
  }
  function cancel() { release(); dispatch("cancel") }
  function where(e) {
    const r=bounds();
    return {x:rtl()?r.right-e.clientX:e.clientX-r.left,y:e.clientY-r.top};
  }
  listen(stage,"pointerdown",e=>{
    if (!e.isPrimary || pointer!==null) { cancel();return }
    if (e.button!==0 || !opened || e.target===input) return;
    if (card.contains(e.target)) e.preventDefault();
    if (e.target.closest("button")) return;
    if (e.target.closest(".search")) { input.focus({preventScroll:true}); return }
    pointer=e.pointerId; stage.setPointerCapture(pointer);
    dispatch("down",where(e));
  });
  listen(stage,"pointermove",e=>{
    if (e.pointerId===pointer) dispatch("move",where(e));
    else if (pointer===null && e.pointerType==="mouse" && opened && results.contains(e.target))
      dispatch("hover",where(e));
  });
  listen(stage,"pointerup",e=>{
    if (e.pointerId!==pointer) return;
    release(); dispatch("up",where(e));
  });
  for (const event of ["pointercancel","lostpointercapture"]) listen(stage,event,e=>{
    if (pointer===e.pointerId) cancel();
  });
  listen(results,"click",e=>{
    const option=e.target.closest('[role="option"]');
    if (e.detail===0 && option && !option.hasAttribute("aria-disabled")) dispatch("pick",{value:option.dataset.id});
  });
  listen(card,"wheel",e=>{
    if (e.ctrlKey || !e.deltaY || !opened) return;
    e.preventDefault();
    if (e.timeStamp-wheelAt>170 || wheel*e.deltaY<0) wheel=0;
    wheelAt=e.timeStamp;wheel+=e.deltaY*(e.deltaMode===1?16:1);
    if (Math.abs(wheel)>=28) { dispatch("scroll",{value:wheel>0?"down":"up"}); wheel=0 }
  });
  const edit=()=>{ if (opened && !composing) dispatch("query",{value:input.value}) };
  listen(input,"compositionstart",()=>{ composing=true });
  listen(input,"compositionend",()=>{ composing=false; edit() });
  listen(input,"input",edit);
  listen(input,"keydown",e=>{
    if (e.isComposing || composing || e.keyCode===229 || e.altKey || e.metaKey || e.ctrlKey) return;
    const command={ArrowUp:"up",ArrowDown:"down",Home:"home",End:"end",Enter:"enter",Escape:"escape",
      Tab:e.shiftKey?"backtab":"tab"}[e.key];
    if (!command) return;
    e.preventDefault();
    if (!e.repeat || (command!=="enter"&&command!=="escape")) key(command);
  });
  listen(document,"keydown",e=>{
    if (e.defaultPrevented || e.isComposing || composing || e.keyCode===229 || e.altKey || host.editing(e.target)) return;
    if (e.metaKey || e.ctrlKey) {
      const code=e.key.toLowerCase();
      const id=e.shiftKey?{g:"style",c:"copy",f:"favorite"}[code]:code==="o"?"open":"";
      if (!e.shiftKey && code==="k") {
        e.preventDefault();
        if (!e.repeat) {
          if (opened) key("escape");
          else dispatch("show",{keyboard:true});
        }
      } else if (id && host.shortcuts) {
        e.preventDefault();
        if (!e.repeat) dispatch("shortcut",{value:id});
      }
    } else if (e.key==="Escape" && opened) {
      e.preventDefault(); if (!e.repeat) key("escape");
    }
  });
  listen(trigger,"click",e=>dispatch("show",{keyboard:!e.detail}));
  listen(card.querySelector("#clear"),"click",()=>{
    if (!input.value) key("escape");
    else { input.value=""; composing=false; edit(); input.focus({preventScroll:true}) }
  });
  for (const [id,value] of [["up","up"],["down","down"],["group","tab"],["run","enter"]])
    listen(card.querySelector("#"+id),"click",()=>key(value));
  listen(window,"blur",cancel);
  listen(reduced,"change",update);listen(contrast,"change",update);
  const resize=new ResizeObserver(update);
  resize.observe(stage);
  return {
    dispatch,cancel,update,get frame(){return frame},
    close(){
      if (disposed) return;
      disposed=true;abort.abort();release();resize.disconnect();cancelAnimationFrame(raf);
      plate.close();model.close();
    }
  };
}
