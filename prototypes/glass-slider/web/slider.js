// The adapter owns input capture and native range semantics. Blood owns the
// values, bounds, snap points, grab offset and motion of both handles.
function mountSlider(create, host, {
  spec, label, upperLabel, style, paint, format=String,
  onInput=()=>{}, onChange=()=>{}, speed=()=>1
}) {
  spec={min:0,max:1,...spec};
  const model=create(spec);
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const rail=document.createElement("div");
  rail.className="glass-slider";
  const bubble=document.createElement("output");
  bubble.className="dial-value";bubble.hidden=true;bubble.setAttribute("aria-hidden","true");
  rail.append(bubble);
  const controls=(spec.range?[label,upperLabel]:[label]).map((name,index)=>{
    const input=document.createElement("input");
    input.type="range";input.step="any";input.setAttribute("aria-label",name);
    // VoiceOver and switch controls can directly change the native input.
    input.oninput=()=>{
      const value=input.valueAsNumber;
      cancel();send("set",{x:value,upper:index===1});
    };
    input.onblur=()=>rail.removeAttribute('data-pointer');
    if(spec.toggle)input.setAttribute("role","switch");
    input.onkeydown=e=>{
      if(spec.toggle&&(e.key===" "||e.key==="Enter")){
        e.preventDefault();cancel();send("set",{x:1-current.low});return;
      }
      rail.removeAttribute('data-pointer');
      if(e.metaKey||e.altKey||e.ctrlKey||e.isComposing)return;
      if(e.key==="Escape"){e.preventDefault();cancel();return}
      const dir=rtl?-1:1;
      const by={ArrowLeft:-dir,ArrowRight:dir,ArrowDown:-1,ArrowUp:1,PageDown:-10,PageUp:10}[e.key];
      if(!by && e.key!=="Home" && e.key!=="End")return;
      e.preventDefault();e.stopPropagation();cancel();
      const upper=index===1;
      if(by)send("nudge",{x:e.shiftKey&&Math.abs(by)===1?10*by:by,upper});
      else send("set",{x:current.bounds[index][+(e.key==="End")],upper});
    };
    rail.append(input);
    return input;
  });
  host.replaceChildren(rail);
  let pointer=null,rect,rtl,current,request=0,replay=0,last=0,closed=false;
  function draw(now=performance.now()) {
    if(closed)return;
    const dt=last?Math.max(0,now-last):0;
    last=Math.max(last,now);
    const f=model.draw(dt*speed(),reduced.matches);
    f.rtl=rtl;
    if(rtl){
      f.a.x=f.width-f.a.x;f.b.x=f.width-f.b.x;
      f.start=f.width-f.start;f.end=f.width-f.end;
    }
    rail.hidden=!f.travel;
    rail.toggleAttribute("data-held",f.held);
    rail.toggleAttribute("data-fine",f.fine);
    rail.toggleAttribute("data-disabled",f.disabled);
    const changed=!current || current.low!==f.low || current.high!==f.high;
    if(current&&changed&&f.held&&!spec.range&&(spec.steps||spec.center&&f.low===0))navigator.vibrate?.(5);
    current=f;
    bubble.hidden=!f.held||!!spec.toggle;
    if(!bubble.hidden){
      const upper=f.active==="high";
      bubble.textContent=format(upper?f.high:f.low,+upper);
      bubble.style.left=Math.max(42,Math.min(f.width-42,upper?f.b.x:f.a.x))+"px";
    }
    controls.forEach((input,i)=>{
      const value=i?f.high:f.low;
      if(changed){
        input.min=f.bounds[i][0];input.max=f.bounds[i][1];
        if(spec.steps)input.step=(spec.max-spec.min)/spec.steps;
        input.value=value;
        if(spec.toggle)input.setAttribute("aria-checked",String(value>=.5));
        input.setAttribute("aria-valuetext",format(value,i));
        input.disabled=f.disabled;
      }
      const lens=i?f.b:f.a;
      input.style.transform="translateX("+(lens.x-22)+"px)";
    });
    if(changed)onInput(f);
    if(!rail.hidden)paint(rail,f);
    if(f.moving&&!request)request=requestAnimationFrame(t=>{request=0;draw(t)});
    if(!request)last=0;
  }
  function send(kind,point) {
    if(closed)return;
    const committed=model.input(kind,point);
    draw();
    if(committed)onChange(current);
  }
  function release() {
    const id=pointer;
    pointer=null;
    if(id!==null&&rail.hasPointerCapture(id))rail.releasePointerCapture(id);
  }
  function cancel() {
    if(closed)return;
    cancelAnimationFrame(replay);replay=0;release();
    if(current?.held)send("cancel");
  }
  function resize(next=style) {
    if(closed)return;
    cancel();
    style=next;rtl=getComputedStyle(host).direction==="rtl";
    if(spec.toggle)rail.style.width=matchMedia("(pointer: coarse)").matches?"64px":"54px";
    model.layout(spec.toggle?rail.clientWidth:host.clientWidth,style);
    const geometry=model.draw();
    rail.style.height=geometry.height+"px";
    draw();
  }
  function point(e) {
    return {
      x:(rtl?rect.right-e.clientX:e.clientX-rect.left)*current.width/rect.width,
      y:(e.clientY-rect.top)*current.height/rect.height,
      touch:e.pointerType!=="mouse",fine:e.shiftKey
    };
  }
  rail.onpointerdown=e=>{
    if(pointer!==null||e.button!==0||!e.isPrimary||e.ctrlKey||current.disabled)return;
    e.preventDefault();cancel();
    rect=rail.getBoundingClientRect();
    pointer=e.pointerId;rail.setPointerCapture(pointer);
    send("down",point(e));
    controls[+(current.active==="high")].focus({preventScroll:true});
    rail.setAttribute('data-pointer','');
  };
  rail.onpointermove=e=>{if(e.pointerId===pointer)send("move",point(e))};
  rail.onpointerup=e=>{
    if(e.pointerId!==pointer)return;
    release();send("up",point(e));
  };
  rail.onlostpointercapture=rail.onpointercancel=e=>{if(e.pointerId===pointer)cancel()};
  const preference=()=>{cancel();draw()};
  const hide=()=>{if(document.hidden)cancel()};
  const escape=e=>{if(e.key==="Escape")cancel()};
  reduced.addEventListener("change",preference);
  addEventListener("blur",cancel);
  addEventListener("keydown",escape);
  document.addEventListener("visibilitychange",hide);
  resize();
  return {
    resize, cancel, draw:()=>draw(), literal:()=>model.literal(),
    get frame(){return current},
    reset(low,high=0){cancel();send("reset",{x:low,y:high})},
    replay(){
      if(closed||rail.hidden||current.disabled)return;
      cancel();
      const f=current;
      const x=rtl?f.width-f.a.x:f.a.x;
      const from=x-f.inset;
      const right=spec.range?f.travel*(f.bounds[0][1]-spec.min)/(spec.max-spec.min):f.travel;
      const sign=from>right*.55?-1:1;
      const distance=sign*Math.min(.32*f.travel,sign<0?from:right-from);
      const start=performance.now();
      send("down",{x});
      function tick(t){
        const ms=(t-start)*speed();
        if(ms>=1060){cancel();return}
        const phase=Math.max(0,Math.min(1,(ms-90)/375,(970-ms)/325));
        const amount=reduced.matches?+(phase>.5):phase*phase*(3-2*phase);
        send("move",{x:x+distance*amount});
        replay=requestAnimationFrame(tick);
      }
      replay=requestAnimationFrame(tick);
    },
    close(){
      if(closed)return;
      cancel();closed=true;cancelAnimationFrame(request);
      reduced.removeEventListener("change",preference);
      removeEventListener("blur",cancel);
      removeEventListener("keydown",escape);
      document.removeEventListener("visibilitychange",hide);
      model.close();rail.remove();
    }
  };
}
