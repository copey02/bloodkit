// Thin DOM adapter. The host supplies the labels, icons, backdrop and actions.
// Pointer position is local to the leading edge, including in right-to-left layouts.
function mountSegments(create,root,{
  label,items,mode=0,choice=0,style,paint,measure=()=>({available:root.clientWidth}),
  onChange=()=>{},onPreview=()=>{},speed=()=>1
}) {
  const state=create(items.length,choice);
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const rail=document.createElement("div");
  rail.className="segments";
  rail.setAttribute("role","radiogroup");
  rail.setAttribute("aria-label",label);
  let pointer=null,rect,rtl,last=0,request=0,replay=0,current,closed=false,layout;
  const buttons=items.map(({name,icon},i)=>{
    const b=document.createElement("button");
    b.type="button";b.className="option";b.setAttribute("role","radio");
    b.setAttribute("aria-label",name);
    if(mode===1)b.title=name;
    const content=document.createElement("span");
    if(mode!==0)content.append(icon(mode===1?22:18));
    if(mode!==1){
      const text=document.createElement("b");text.textContent=name;
      content.append(text);
    }
    b.append(content);rail.append(b);
    // Keyboard, switch control and assistive clicks have no pointer sequence.
    b.onclick=e=>{if(e.detail===0)send("select",{index:i})};
    return b;
  });
  root.replaceChildren(rail);

  function draw(now=performance.now()) {
    if(closed||!layout)return;
    const dt=last?Math.max(0,now-last):0;
    last=Math.max(last,now);
    const f=state.draw(dt*speed(),reduced.matches);
    if(rtl)f.cx=f.width-f.cx;
    rail.hidden=f.slot<=0;
    if(!current||current.choice!==f.choice)buttons.forEach((b,i)=>{
      b.tabIndex=f.choice===i?0:-1;
      b.setAttribute("aria-checked",String(f.choice===i));
    });
    if(!current||current.preview!==f.preview)onPreview(f.preview);
    rail.toggleAttribute("data-held",f.held);
    rail.toggleAttribute("data-drag",f.dragging);
    for(const [i,b] of buttons.entries()){
      const at=f.pad+((rtl?buttons.length-1-i:i)+.5)*f.slot;
      const weight=f.slot>0?Math.max(0,1-Math.abs(at-f.cx)/f.slot):0;
      const scale=reduced.matches?1:1+weight*f.lift*.064;
      b.firstElementChild.style.transform="scale("+scale+")";
    }
    current=f;
    if(!rail.hidden)paint(rail,f);
    if(f.moving && !request)request=requestAnimationFrame(t=>{request=0;draw(t)});
    if(!request)last=0;
  }

  function send(kind,point) {
    if(closed)return;
    const changed=state.input(kind,point);
    draw();
    if(changed>=0)onChange(changed);
  }
  function release() {
    const id=pointer;
    pointer=null;
    if(id!==null&&rail.hasPointerCapture(id))rail.releasePointerCapture(id);
  }
  function cancel(){
    if(pointer===null&&!replay)return;
    cancelAnimationFrame(replay);replay=0;
    release();send("cancel");
  }
  function resize(next=style) {
    if(closed)return;
    cancel();
    style=next;
    const font=getComputedStyle(rail);
    rtl=font.direction==="rtl";
    const ctx=document.createElement("canvas").getContext("2d");
    ctx.font="520 "+font.fontSize+" "+font.fontFamily;
    const widest=Math.max(0,...items.map(item=>ctx.measureText(item.name).width));
    const input={...measure(),mode,widest,font:parseFloat(font.fontSize)};
    state.layout(input,next);
    const f=state.draw();
    Object.assign(rail.style,{width:f.width+"px",height:f.height+"px",paddingInline:f.pad+"px",borderRadius:f.radius+"px"});
    rail.style.setProperty("--pad",f.pad+"px");rail.style.setProperty("--corner",Math.max(2,f.radius-f.pad)+"px");
    rail.toggleAttribute("data-stack",f.stacked);
    layout=input;
    draw();
  }
  function point(e) {
    return {x:(rtl?rect.right-e.clientX:e.clientX-rect.left)*current.width/rect.width,
      y:(e.clientY-rect.top)*current.height/rect.height,touch:e.pointerType!=="mouse"};
  }
  rail.onpointerdown=e=>{
    if(pointer!==null||e.button!==0||!e.isPrimary||e.ctrlKey)return;
    e.preventDefault();
    cancel();
    pointer=e.pointerId;rect=rail.getBoundingClientRect();
    rail.setPointerCapture(pointer);
    send("down",point(e));
    buttons[current.choice]?.focus({preventScroll:true});
  };
  rail.onpointermove=e=>{if(e.pointerId===pointer)send("move",point(e))};
  rail.onpointerup=e=>{
    if(e.pointerId!==pointer)return;
    release();send("up",point(e));
    buttons[current.choice]?.focus({preventScroll:true});
  };
  rail.onlostpointercapture=rail.onpointercancel=e=>{if(e.pointerId===pointer)cancel()};
  rail.onkeydown=e=>{
    if(e.metaKey||e.altKey||e.ctrlKey)return;
    const action={ArrowLeft:rtl?"next":"previous",ArrowRight:rtl?"previous":"next",
      ArrowUp:"previous",ArrowDown:"next",Home:"first",End:"last",Escape:"cancel"}[e.key];
    if(!action)return;
    e.preventDefault();e.stopPropagation();cancel();send(action);
    buttons[current.choice]?.focus({preventScroll:true});
  };
  const preferenceChanged=()=>draw();
  reduced.addEventListener("change",preferenceChanged);
  addEventListener("blur",cancel);
  resize(style);
  return {
    resize,draw:()=>draw(),literal:()=>state.literal(),get frame(){return current},
    replay(){
      if(closed||rail.hidden||items.length<2)return;
      cancel();
      const x=current.pad+(current.choice+.5)*current.slot, y=current.cy;
      // A timed scrub previews the neighbouring item without committing a change.
      const distance=(current.choice===items.length-1?-1:1)*current.slot;
      const start=performance.now();
      send("down",{x,y});
      function tick(now) {
        const elapsed=(now-start)*speed();
        if(elapsed>=570){cancel();return}
        const t=reduced.matches?1:Math.min(1,Math.max(0,(elapsed-100)/320));
        send("move",{x:x+distance*t*t*(3-2*t),y});
        replay=requestAnimationFrame(tick);
      }
      replay=requestAnimationFrame(tick);
    },
    close(){
      if(closed)return;
      closed=true;release();cancelAnimationFrame(request);cancelAnimationFrame(replay);
      reduced.removeEventListener("change",preferenceChanged);
      removeEventListener("blur",cancel);state.close();rail.remove();
    }
  };
}
