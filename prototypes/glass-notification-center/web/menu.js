function mountChord(host,{images,renderer,fold}={}){
  const core=createChord(),root=document.createElement("section"),photo=new Image();
  const canvas=document.createElement("canvas"),controls=document.createElement("div");
  const seam=document.createElement("div"),live=document.createElement("output"),buttons=new Map();
  root.className="glint chime";root.setAttribute("aria-label","Notification Center");
  controls.className="glint-inputs";canvas.className="glint-ink";
  photo.className="glint-photo";photo.alt="";seam.className="fold";
  root.append(photo,canvas,controls,seam,live);host.append(root);
  const ink=sidebarInk(canvas,{
    "message.fill":"M5 17C-1 12 3 3 12 3S25 15 17 18Q13 20 9 19L4 22Z",
    envelope:"M2 5H22V19H2ZM2 6L12 14L22 6",
    calendar:"M3 5H21V21H3ZM3 10H21M8 3V7M16 3V7M8 14H10M14 14H16",
    xmark:"M5 5L19 19M5 19L19 5",checkmark:"M3 12L10 19L21 5",
    "chevron.up":"M4 16L12 8L20 16","chevron.down":"M4 8L12 16L20 8",
    photo:"M3 5H21V19H3ZM3 16L9 10L14 15L17 12L21 16M17 8A1 1 0 1 1 15 8A1 1 0 1 1 17 8"
  });
  function place(node,b){
    Object.assign(node.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
  const follow=()=>buttons.get(hot)?.focus({preventScroll:true});
  let sorting=false;
  let ready=false,closed=false,raf=0,frame,hot="",over="",keyed="",held=false;
  const surface=controlSurface(root,schedule,name=>root.dataset.renderer=name,renderer!=="canvas");
  const contrast=matchMedia("(prefers-contrast:more), (prefers-reduced-transparency:reduce)");
  function schedule(){if(!closed&&!raf)raf=requestAnimationFrame(()=>{raf=0;paint()})}
  function paint(kind=0,text=""){
    if(!ready||closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    const hinge=fold==="book"?{x:width/2-12,y:0,w:24,h:height}:
      fold==="tabletop"?{x:0,y:height/2-12,w:width,h:24}:null;
    seam.hidden=!hinge;if(hinge)place(seam,hinge);
    const view={width,height,touch:!!hinge||matchMedia("(pointer: coarse)").matches,reduced:matchMedia("(prefers-reduced-motion:reduce)").matches,hinge:hinge||{},opaque:contrast.matches,crop:{x:0,y:0,width,height,image:photo}};
    const result=core.step(view,kind,text);
    const {frame:f,finish,notice}=result;
    frame=f;hot=result.hot;if(f.moving)schedule();
    root.setAttribute("aria-label",result.description);
    const scale=Math.min(3,devicePixelRatio);
    root.dataset.light=finish.style.light;
    surface.draw({...f,grade:{saturation:1,gain:1,offset:0,warmth:0}},view,finish,scale);
    ink(f,view,scale);
    const seen=new Set();
    const previous=document.activeElement;
    for(const t of f.targets){
      seen.add(t.id);
      let node=buttons.get(t.id);
      if(!node){
        node=document.createElement("button");node.type="button";node.dataset.id=t.id;
        // Keyboard clicks carry no detail, and their changes land at once.
        node.onclick=e=>{paint(e.detail?2:8,t.id);if(!e.detail)follow()};
        node.onfocus=()=>{if(!sorting&&node.matches(":focus-visible")){keyed=t.id;if(hot!==t.id)paint(1,t.id)}};
        // A press blurs the last control; only a keyboard highlight leaves with it.
        node.onblur=()=>{if(keyed===t.id&&!sorting){keyed="";if(node.isConnected&&hot===t.id)paint(1,"")}};
        controls.append(node);buttons.set(t.id,node);
      }
      node.setAttribute("aria-label",t.label);node.disabled=t.disabled;
      if(["check0","check1","focus"].includes(t.id))node.setAttribute("aria-pressed",t.selected);
      if(t.id.startsWith("group"))node.setAttribute("aria-expanded",t.label==="Show less");
      place(node,t.box);
    }
    for(const [id,node] of buttons)if(!seen.has(id)){buttons.delete(id);node.remove()}
    // Tab follows what is on screen, also after rows come and go.
    const order=f.targets.map(t=>buttons.get(t.id));
    if(order.some((node,i)=>controls.children[i]!==node)){
      sorting=true;controls.append(...order);previous?.focus?.({preventScroll:true});sorting=false;
    }
    if(live.textContent!==notice)live.textContent=notice;
  }
  root.onkeydown=e=>{
    const key={ArrowUp:"up",ArrowDown:"down",ArrowLeft:"left",ArrowRight:"right",
      PageUp:"pageup",PageDown:"pagedown",Escape:"escape"}[e.key];
    if(key){e.preventDefault();paint(5,key);follow()}
  };
  let start;
  root.onwheel=e=>{
    if(Math.abs(e.deltaY)<3)return;
    e.preventDefault();paint(3,e.deltaY>0?"next":"prev");
  };
  root.addEventListener("pointerdown",e=>{
    held=!!e.target.dataset.id;
    if(held&&!e.button)paint(7,e.target.dataset.id);
  });
  // Hover follows a mouse that moved, so a control gliding under a still pointer lights nothing.
  root.addEventListener("pointermove",e=>{
    if(e.pointerType==="touch")return;
    const next=e.target.dataset.id||"";
    if(next!==over||(next&&next!==hot&&!e.buttons)){over=next;paint(6,next)}
  });
  root.onpointerleave=e=>{if(e.pointerType!=="touch"){over="";paint(6,"")}};
  for(const name of ["pointerup","pointercancel"])root.addEventListener(name,e=>{
    paint(7,"");if(e.pointerType==="touch")paint(6,"");
  });
  root.onpointerdown=e=>{if(e.pointerType==="touch")start=e.clientY};
  root.onpointermove=e=>{
    if(start!==undefined&&Math.abs(start-e.clientY)>38){
      root.setPointerCapture(e.pointerId);paint(7,"");paint(2,start>e.clientY?"next":"prev");start=undefined;
    }
  };
  root.onpointerup=root.onpointercancel=()=>{start=undefined};
  const observer=new ResizeObserver(schedule);observer.observe(host);
  contrast.addEventListener("change",schedule);
  photo.onload=()=>{if(!closed)surface.image(photo,()=>{ready=true;paint()})};
  photo.src=images.Coast;
  const timer=setInterval(schedule,1000);
  return {get frame(){return frame},close(){
    closed=true;clearInterval(timer);observer.disconnect();contrast.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
