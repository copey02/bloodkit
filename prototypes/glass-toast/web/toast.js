Object.assign(icons, {
  replay:'<path d="M3 10a9 9 0 1 1 1.5 7M3 3v7h7"/>',
  close:'<path d="m6 6 12 12M6 18 18 6" stroke-width="2.6"/>',
  info:'<circle cx="12" cy="12" r="9.3"/><path d="M12 11v5.5M12 7.3v.1" stroke-width="2.25"/>',
  loading:'<circle cx="12" cy="12" r="8.5" opacity=".2"/><path d="M12 3.5a8.5 8.5 0 0 1 8.5 8.5"/>',
  success:'<circle cx="12" cy="12" r="11" fill="currentColor" stroke="none"/><path d="m7.3 12.4 3 3.1 6.6-7" stroke="var(--check,white)" stroke-width="2.25"/>',
  error:'<circle cx="12" cy="12" r="11" fill="currentColor" stroke="none"/><path d="M12 6.6v6.3M12 16.8v.2" stroke="white" stroke-width="2.35"/>'
});

function markInk(accent) {
  const linear = n => n<=.04045 ? n/12.92 : ((n+.055)/1.055)**2.4;
  const channel = shift => linear(((accent>>shift)&255)/255);
  return .2126*channel(16)+.7152*channel(8)+.0722*channel(0)>.30 ? "black" : "white";
}

function mountCenter(root, center, host) {
  const media = matchMedia("(prefers-reduced-motion: reduce)");
  const flat = matchMedia("(prefers-reduced-transparency: reduce)");
  const contrast = matchMedia("(prefers-contrast: more)");
  const nodes = new Map(), live = root.querySelector("[role=status]"), bridge = root.querySelector(".bridge");
  const controller = new AbortController(), signal = controller.signal;
  const canvas = canvasGlass(), meter=photoMeter();
  let paneHeight, frame, style, pointer, speed=1, raf=0, timer=0, last=0, hovered=false, focused=false, editing=false;
  const clear=document.createElement("button");
  clear.className="clear-all";clear.textContent="Clear All";clear.hidden=true;
  root.append(clear);
  clear.onclick=()=>{beforeInput();land();center.clear();focusBack?.focus({preventScroll:true});update()};
  let target=0;
  let lastNotice="", lastKey, focusBack;
  // What the last input was. A change made with a key lands on the next frame.
  let keys=false, still=false;
  const update = () => { if (!raf && !document.hidden) raf = requestAnimationFrame(draw) };
  function land() { if (keys) still=true }
  function advance(ms) {
    const segments=window.viewport?.segments || window.visualViewport?.segments;
    let fold=host.fold?.()||{};
    if(!host.fold&&segments?.length===2){
      const [a,b]=Array.from(segments).sort((a,b)=>a.x-b.x||a.y-b.y);
      const r=root.getBoundingClientRect();
      fold=a.right<=b.left?{fold_x:(a.right+b.x)/2-r.left}:{fold_y:(a.bottom+b.y)/2-r.top};
    }
    paneHeight=fold.fold_y?fold.fold_y-6:root.clientHeight;
    return center.frame({ ...fold,width:root.clientWidth, height:root.clientHeight, reduced:media.matches || still,
      rtl:getComputedStyle(root).direction==="rtl", scale:host.scale() }, ms*speed);
  }
  function tick(now) {
    const ms = last && now>last ? now-last : 0;
    last = Math.max(now,last);
    return advance(ms);
  }
  // Time spent waiting for a deadline belongs to the old state. Otherwise
  // a tap after a second at rest can consume the whole exit or fan animation.
  function beforeInput() {
    if (last && !frame?.moving) tick(performance.now());
  }
  function pause() {
    beforeInput();
    center.pause(hovered || focused || editing || document.hidden);
    if (style.stack===0 && (hovered || focused)) center.expand(true);
    update();
  }
  function unhover() {
    if (pointer) return;
    if (hovered && !focused) center.expand(false);
    hovered=false;
    pause();
  }
  addEventListener("keydown", () => { keys=true }, {capture:true,signal});
  for (const type of ["pointerdown","pointermove"]) addEventListener(type, () => { keys=false }, {capture:true,signal});
  root.addEventListener("pointerenter", e => {
    if (e.pointerType!=="mouse") return;
    hovered=true; pause();
  }, {signal});
  root.addEventListener("pointerleave", e => { if (e.pointerType==="mouse") unhover() }, {signal});
  root.addEventListener("focusin", () => { focused=true; beforeInput(); land(); pause() }, {signal});
  root.addEventListener("focusout", e => {
    if (root.contains(e.relatedTarget)) return;
    focused=false; beforeInput(); land(); if (!hovered) center.expand(false); pause();
  }, {signal});
  function cancel() {
    if (!pointer) return;
    center.input(pointer.id,"cancel",0,0,performance.now());
    const {element, pid} = pointer;
    pointer=null; element.removeAttribute("data-press");
    if (element.hasPointerCapture(pid)) element.releasePointerCapture(pid);
    update();
  }
  function returnFocus(el) {
    if (el.contains(document.activeElement)) focusBack?.focus({preventScroll:true});
  }
  function makeNode(id) {
    const el = document.createElement("div");
    el.className = "toast"; el.dataset.id = id;
    el.innerHTML = '<canvas aria-hidden="true"></canvas><div class="ink">'+
      '<button type="button" class="dismiss"><span class="glyph previous"></span><span class="glyph current"></span><span class="close"></span></button>'+
      '<div class="label"><span class="previous" aria-hidden="true"></span><span class="current"></span><small></small><time></time><progress max="1" aria-label="Progress"></progress></div>'+
      '<button type="button" class="action"><span></span></button></div>';
    const find = sel => el.querySelector(sel);
    find(".close").append(symbol("close",15));
    const dismiss=find(".dismiss"), label=find(".label"), action=find(".action");
    const dismissNow = () => { beforeInput(); land(); returnFocus(el); center.dismiss(id); update() };
    dismiss.onclick = e => { if (e.detail===0) dismissNow() };
    action.onclick = () => {
      beforeInput();
      if (center.action(id)) { returnFocus(el); update() }
    };
    const toggle = () => {
      if (frame.count>1 && style.stack===0) { beforeInput(); land(); center.expand(!frame.expanded); update() }
    };
    label.onclick = e => { if (e.detail===0) toggle() };
    label.onkeydown = e => {
      if (e.key==="Enter" || e.key===" ") { e.preventDefault(); toggle() }
    };
    el.onpointerdown = e => {
      if (pointer || !e.isPrimary || e.button!==0 || action.contains(e.target) || !el.hasAttribute("data-ready")) return;
      e.preventDefault();
      beforeInput();
      el.setPointerCapture(e.pointerId);
      pointer={element:el, pid:e.pointerId, id, x:e.clientX, y:e.clientY, dismiss:dismiss.contains(e.target), moved:false};
      el.toggleAttribute("data-press",pointer.dismiss);
      center.input(id,"down",e.clientX,e.clientY,e.timeStamp);
      update();
    };
    el.onpointermove = e => {
      if (e.pointerId!==pointer?.pid) return;
      if (Math.max(Math.abs(e.clientX-pointer.x),Math.abs(e.clientY-pointer.y))>=5) { pointer.moved=true; el.removeAttribute("data-press") }
      center.input(id,"move",e.clientX,e.clientY,e.timeStamp);
      update();
    };
    el.onpointerup = e => {
      if (e.pointerId!==pointer?.pid) return;
      const p=pointer;
      pointer=null; el.removeAttribute("data-press");
      const tap=!p.moved && Math.hypot(e.clientX-p.x,e.clientY-p.y)<5;
      if (tap && (p.dismiss || (hovered && style.stack===0))) {
        center.input(id,"cancel",0,0,e.timeStamp);
        if (p.dismiss) dismissNow();
      } else if (center.input(id,"up",e.clientX,e.clientY,e.timeStamp)) returnFocus(el);
      if (!root.matches(":hover") && e.pointerType==="mouse") unhover();
      update();
    };
    el.onpointercancel = el.onlostpointercapture = e => { if (e.pointerId===pointer?.pid) cancel() };
    root.append(el);
    return {el, dismiss, label, action, actionLabel:action.firstChild, ink:find(".ink"), surface:find("canvas"),
      title:find(".label .current"), previous:find(".label .previous"),
      glyph:find(".glyph.current"), old:find(".glyph.previous")};
  }
  function glyph(el, kind, angle, alpha) {
    if (el.dataset.kind!==String(kind)) {
      el.dataset.kind=kind;
      el.replaceChildren(symbol(["info","loading","success","error"][kind],24));
    }
    el.style.opacity=alpha;
    el.style.transform="rotate("+ (kind===1?angle:0) +"turn) scale(" + (.72+.28*alpha) + ")";
  }
  function setText(el, str) { if (el.textContent!==str) el.textContent=str }
  function paint(n, p, view) {
    const {el, ink, label, dismiss, action} = n;
    const opaque=flat.matches || contrast.matches;
    const glass=center.glass(opaque?-1:meter(view,p),host.dark(),opaque);
    el.toggleAttribute("data-light-ink",!glass[3]);
    const interactive=p.interactive || p.held;
    if (!interactive && !p.held && p.closing) returnFocus(el);
    el.inert=!interactive;
    el.toggleAttribute("data-ready",interactive);
    el.toggleAttribute("data-held",p.held);
    el.style.transform="translate3d("+(p.x-p.w/2)+"px,"+(p.y-p.h/2)+"px,0)";
    el.style.width=p.w+"px"; el.style.height=p.h+"px"; el.style.borderRadius=p.radius+"px";
    el.style.fontSize=15*view.scale+"px";
    el.style.setProperty("--action-size",Math.min(p.h-16,44)+"px");
    el.style.setProperty("--action-radius",Math.max(5,p.radius-(p.h-Math.min(p.h-16,44))/2)+"px");

    ink.style.opacity=p.ink;
    glyph(n.glyph,p.kind,p.spin,p.mix);
    glyph(n.old,p.oldKind,p.spin,1-p.mix);
    dismiss.setAttribute("aria-label","Dismiss "+p.title);
    const expandable=frame.count>1 && style.stack===0;
    if (expandable) {
      label.tabIndex=0;
      label.setAttribute("role","button");
      label.setAttribute("aria-expanded",String(frame.expanded));
    } else {
      label.removeAttribute("role"); label.removeAttribute("tabindex"); label.removeAttribute("aria-expanded");
    }
    el.toggleAttribute("data-morph",p.ink<1 || p.mix<1);
    const rich=!!p.body && p.h>=63;
    el.toggleAttribute("data-rich",rich);
    const body=label.querySelector("small"),stamp=label.querySelector("time"),bar=label.querySelector("progress");
    setText(body,p.body);setText(stamp,p.stamp);
    stamp.hidden=!rich||p.fraction>=0||p.w<340;
    body.hidden=!rich;bar.hidden=!rich||p.fraction<0;
    if(!bar.hidden)bar.value=p.fraction;
    label.setAttribute("aria-label",[p.title,p.body].filter(Boolean).join(". "));
    setText(n.title,p.title); setText(n.previous,p.previous); setText(n.actionLabel,p.action);
    n.previous.style.opacity=1-p.mix; n.title.style.opacity=p.mix;
    const offset=media.matches?0:6;
    n.previous.style.transform="translateY("+(-p.mix*offset)+"px)";
    n.title.style.transform="translateY("+((1-p.mix)*offset)+"px)";
    action.hidden=!p.action || p.actionWidth<=14;
    action.style.opacity=p.mix;
    action.style.width=p.actionWidth+"px";
    action.disabled=p.mix<.6 || p.actionWidth<44 || !interactive;
    const engine=host.renderer() || canvas;
    if (engine!==n.engine) {
      n.engine=engine;
      const next=n.surface.cloneNode(false);
      n.surface.replaceWith(next); n.surface=next;
    }
    // Keep animation affordable on software-only high-DPI displays. The
    // settled frame redraws at full resolution. Text always stays native.
    const moving=frame.moving || frame.held;
    const ratio=engine===canvas && moving ? Math.min(devicePixelRatio,frame.cards.length>1?1:1.25) : devicePixelRatio;
    try { engine.draw(n.surface,p,view,glass,ratio,opaque) }
    catch (error) { if (engine===canvas) throw error; host.fallback() }
  }
  function draw(now) {
    raf=0; clearTimeout(timer);
    if (document.hidden || !root.clientWidth || !root.clientHeight) { last=0; return }
    frame=tick(now); still=false;
    const current=new Set(frame.cards.map(p=>p.id));
    for (const [key,n] of nodes) if (!current.has(key)) {
      returnFocus(n.el); n.el.remove(); nodes.delete(key);
    }
    const view={width:host.image.clientWidth,height:host.image.clientHeight,image:host.image,scale:host.scale()};
    const shown=frame.cards.filter(p=>!p.closing);
    const newest=shown.at(-1);
    if (newest && (lastNotice!==frame.announcement || lastKey!==newest.id)) {
      lastNotice=frame.announcement; lastKey=newest.id;
      live.replaceChildren(document.createTextNode(lastNotice));
    }
    for (const [z,p] of frame.cards.entries()) {
      if (!nodes.has(p.id)) nodes.set(p.id,makeNode(p.id));
      const node=nodes.get(p.id);
      node.el.style.zIndex=z+1;
      paint(node,p,view);
    }
    // Bridge the air between hovering cards so crossing a gap doesn't collapse the fan.
    bridge.hidden=shown.length<2 || style.stack!==0;
    if (!bridge.hidden) {
      const l=Math.min(...shown.map(p=>p.x-p.w/2)), t=Math.min(...shown.map(p=>p.y-p.h/2));
      const r=Math.max(...shown.map(p=>p.x+p.w/2)), b=Math.max(...shown.map(p=>p.y+p.h/2));
      Object.assign(bridge.style,{left:l+"px",top:t+"px",width:r-l+"px",height:b-t+"px"});
    }
    let bare=shown.length<2 || !(frame.expanded||style.stack===1);
    clear.toggleAttribute("data-still",keys);
    if(!bare){
      const low=Math.min(...shown.map(p=>p.y-p.h/2)),high=Math.max(...shown.map(p=>p.y+p.h/2));
      const y=style.origin<3?high+6:low-50;
      bare=y<0||y+44>paneHeight;
      if(!bare&&!bridge.hidden){
        bridge.style.top=Math.min(low,y)+"px";
        bridge.style.height=Math.max(high,y+44)-Math.min(low,y)+"px";
      }
      clear.style.top=y+"px";clear.style.left=(newest.x-48)+"px";
    }
    if(clear.hidden!==bare)clear.hidden=bare;
    if(target){
      const node=nodes.get(target);
      if(!node)target=0;
      else if(node.el.hasAttribute("data-ready")){node.dismiss.focus({preventScroll:true});target=0}
    }
    if(host.onClosed)for(const event of center.takeClosed())host.onClosed(event);
    if (pointer && !frame.held) cancel();
    if (frame.moving) update();
    else if (frame.next>0) timer=setTimeout(update,Math.ceil(frame.next/speed));
    else if(shown.some(p=>p.body)) timer=setTimeout(update,60000/speed);
    else last=0;
  }
  document.addEventListener("visibilitychange", () => {
    beforeInput();
    last=0; cancel(); pause();
    if (document.hidden) { cancelAnimationFrame(raf); raf=0; clearTimeout(timer) }
  }, {signal});
  window.addEventListener("blur", cancel, {signal});
  for (const pref of [media,flat,contrast]) pref.addEventListener("change",update,{signal});
  return {
    configure(values, playback=1) {
      beforeInput();
      if (style?.origin!==values.origin) cancel();
      style={...values}; speed=playback;
      root.style.setProperty("--success","#"+style.accent.toString(16).padStart(6,"0"));
      root.style.setProperty("--check",markInk(style.accent));
      center.configure(style); update();
    },
    edit(on) { editing=on; pause() },
    play(sample,pin,button) {
      cancel(); focusBack=button; center.play(sample,pin); last=performance.now(); update();
    },
    navigate(forward){beforeInput();land();target=center.navigate(forward);update()},
    progress(id,f){beforeInput();const ok=center.progress(id,f);update();return ok},
    clear(){center.clear();update()},
    // Escape lands at once. A host that dismisses on its own gets the exit.
    dismiss() {
      const p=frame?.cards.find(c=>!c.closing && nodes.get(c.id).el.contains(document.activeElement)) ||
              frame?.cards.find(c=>!c.closing && c.slot===0);
      if (p) { beforeInput(); land(); center.dismiss(p.id); update() }
    },
    show(notice) {
      beforeInput();
      const ok=center.show(notice);
      if (ok) { last=performance.now(); update() }
      return ok;
    },
    get frame() { return frame },
    update, cancel,
    close() {
      cancel(); controller.abort(); cancelAnimationFrame(raf); clearTimeout(timer);
      for (const {el} of nodes.values()) el.remove();
      clear.remove();center.close();
    }
  };
}
