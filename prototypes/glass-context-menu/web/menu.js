function mountContextMenu(stage,trigger,model,host) {
  const [root,child]=stage.querySelectorAll('[role="menu"]');
  const plates=[root,child].map(card=>menuSurface(stage,card,model,host,child.id));
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const contrast=matchMedia("(prefers-reduced-transparency: reduce), (prefers-contrast: more), (forced-colors: active)");
  const abort=new AbortController();
  const listen=(el,key,fn)=>el.addEventListener(key,fn,{signal:abort.signal});
  let frame,raf=0,last=0,pointer=null,disposed=false,focus=false,composing=false,skipContext=0;
  const rtl=()=>getComputedStyle(stage).direction==="rtl";
  function update() {
    if (!disposed && !raf) raf=requestAnimationFrame(paint);
  }
  function bounds() {
    const r=stage.getBoundingClientRect();
    const hinge=host.hinge?.(r);
    model.view({width:r.width,height:r.height,touch:host.touch(),hinge});
    return r;
  }
  function paint(now) {
    raf=0;
    const r=bounds(),view=host.backdrop();
    const elapsed=last?Math.max(0,now-last):0;
    const before=frame;
    frame=model.frame(elapsed,reduced.matches,host.speed());
    const {layout,opened,moving,held,progress}=frame;
    last=moving?now:0;
    if (moving) update();
    const branch=layout.sub.body.w>0;
    const props={view,dx:r.left-view.left,dy:r.top-view.top,width:r.width,rtl:rtl(),opaque:contrast.matches,
      opened,held,progress,branch};
    plates[0].draw(layout.main,{...props,sub:false});
    plates[1].draw(layout.sub,{...props,sub:true});
    trigger.setAttribute("aria-expanded",String(opened));
    if (opened && !before?.opened && held) focus=true;
    if (opened && (focus || stage.contains(document.activeElement))) {
      const card=branch?child:root;
      if (card!==document.activeElement) card.focus({preventScroll:true});
      focus=false;
    }
    if (!held && pointer!==null) release();
    host.present(frame);
  }
  function dispatch(kind,fields={}) {
    const result=model.send(kind,fields);
    if (result.id) host.run(result);
    if (kind==="context" || kind==="show" || kind==="center") focus=true;
    if (!result.opened && (result.id||kind==="key" && fields.value==="escape")) {
      trigger.setAttribute("aria-expanded","false");
      trigger.focus({preventScroll:true});
    }
    update();return result;
  }
  function release() {
    const id=pointer;
    pointer=null;
    if (id!==null && stage.hasPointerCapture(id)) stage.releasePointerCapture(id);
  }
  function where(e) {
    const r=bounds();
    return {x:rtl()?r.right-e.clientX:e.clientX-r.left,y:e.clientY-r.top};
  }
  function down(e) {
    if (!e.isPrimary || pointer!==null) { cancel();return }
    const touch=e.pointerType!=="mouse";
    if (e.button!==2 && e.button!==0) return;
    const context=e.button===2||e.ctrlKey;
    if (!context&&!frame?.opened&&!touch) return;
    if (!touch || frame?.opened) e.preventDefault();
    if (context||touch) skipContext=performance.now()+1200;
    pointer=e.pointerId; stage.setPointerCapture(pointer);
    dispatch(context?"context":touch&&!frame?.opened?"hold":"down",where(e));
  }
  function move(e) {
    if (e.pointerId===pointer) dispatch("move",where(e));
    else if (pointer===null && e.pointerType==="mouse" && frame?.opened) dispatch("hover",where(e));
  }
  function up(e) {
    if (e.pointerId!==pointer) return;
    release(); dispatch("up",where(e));
  }
  function cancel() {
    release();
    if (!disposed) dispatch("cancel");
  }
  function context(e) {
    e.preventDefault();
    if (e.pointerType==="touch" || performance.now()<skipContext) return;
    if (e.clientX===0 && e.clientY===0) dispatch("center",{keyboard:true});
    else dispatch("show",where(e));
  }
  function key(e) {
    if (e.defaultPrevented || e.isComposing || composing ||
        /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.tagName) || e.target.isContentEditable) return;
    if (!host.shortcuts && e.target!==trigger && !stage.contains(e.target)) return;
    if (e.key==="ContextMenu" || e.shiftKey&&e.key==="F10") {
      e.preventDefault();skipContext=performance.now()+300;dispatch("center",{keyboard:true});return;
    }
    if (e.metaKey || e.ctrlKey) {
      const action=e.altKey?(e.code==="KeyI"?"info":""):e.shiftKey?(e.code==="KeyS"?"save":""):
        e.code==="KeyC"?"copy":"";
      if (action && frame?.opened && host.shortcuts) {
        e.preventDefault();dispatch("shortcut",{value:action});
      }
      return;
    }
    if (e.altKey) return;
    if (e.key==="Tab") {
      if (frame?.opened) { trigger.focus({preventScroll:true}); dispatch("key",{value:"dismiss"}) }
      return;
    }
    if (e.key==="Escape" && host.escape?.()) { e.preventDefault();return }
    if (e.key.toLowerCase()==="f" && host.shortcuts && (!frame?.opened ||
        (!frame.typing && !frame.layout.sub.body.w && !frame.layout.main.depth))) {
      if (!e.repeat) dispatch("shortcut",{value:"favorite"});
      e.preventDefault();return;
    }
    if (!frame?.opened) {
      if (e.target===trigger && ["ArrowUp","ArrowDown"].includes(e.key)) {
        e.preventDefault();dispatch("center",{keyboard:true});
        if (e.key==="ArrowUp") dispatch("key",{value:"end"});
      }
      return;
    }
    if (!stage.contains(e.target) && e.target!==document.body && e.target!==trigger) return;
    const keys={ArrowDown:"down",ArrowUp:"up",ArrowLeft:rtl()?"forward":"back",ArrowRight:rtl()?"back":"forward",
      Home:"home",End:"end",Enter:"enter",Escape:"escape"," ":"enter"};
    if (e.key===" " && frame.typing) { e.preventDefault();dispatch("type",{value:" "});return }
    if (Object.hasOwn(keys,e.key)) {
      e.preventDefault();
      if (e.repeat && ["Escape","Enter"," "].includes(e.key)) return;
      dispatch("key",{value:keys[e.key]});
    } else if (e.key.length===1 && !(host.shortcuts && /^[12]$/.test(e.key))) {
      e.preventDefault();dispatch("type",{value:e.key});
    }
  }
  function deactivate() {
    cancel();dispatch("key",{value:"dismiss"});last=0;
  }
  listen(stage,"pointerdown",down);listen(stage,"pointermove",move);listen(stage,"pointerup",up);
  listen(stage,"pointercancel",cancel);
  listen(stage,"pointerleave",e=>{if (e.pointerType==="mouse" && pointer===null && frame?.opened) dispatch("hover",where(e))});
  listen(stage,"lostpointercapture",e=>{if (e.pointerId===pointer) cancel()});
  listen(stage,"contextmenu",context);
  listen(stage,"click",e=>{
    // Keyboard and accessibility activation have no pointer sequence.
    const b=e.target.closest("button[data-index]");
    if (e.detail===0 && b) dispatch("pick",{child:b.dataset.panel==="sub",index:Number(b.dataset.index),keyboard:true});
  });
  listen(trigger,"click",e=>{
    if (host.restore?.()) return;
    if (frame?.opened) dispatch("key",{value:"dismiss"});
    else {
      const box=trigger.getBoundingClientRect(),r=bounds();
      dispatch("show",{keyboard:e.detail===0,x:rtl()?r.right-box.right:box.left-r.left,y:box.bottom<=r.top?0:box.top-r.top});
    }
  });
  listen(trigger,"contextmenu",e=>{ e.preventDefault(); dispatch("center") });
  listen(document,"keydown",key);
  listen(document,"compositionstart",()=>composing=true);
  listen(document,"compositionend",()=>setTimeout(()=>composing=false,5));
  listen(window,"blur",deactivate);
  listen(document,"visibilitychange",()=>{ if (document.hidden) deactivate() });
  listen(reduced,"change",update);listen(contrast,"change",update);
  const observer=new ResizeObserver(()=>{if(pointer!==null) cancel();update()});
  observer.observe(stage);
  return {update,dispatch,cancel,get frame(){return frame},
    close(){
      disposed=true;abort.abort();release();observer.disconnect();cancelAnimationFrame(raf);
      for(const plate of plates) plate.close();
      model.close();
    }};
}
