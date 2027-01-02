function mountChord(host,{images,renderer,fold}={}){
  const core=createChord(),root=document.createElement("section"),photo=new Image();
  const canvas=document.createElement("canvas"),controls=document.createElement("div");
  const seam=document.createElement("div"),live=document.createElement("output"),buttons=new Map();
  root.className="glint horizon";root.setAttribute("aria-label","Horizon Screen");
  controls.className="glint-inputs";canvas.className="glint-ink";
  photo.className="glint-photo";photo.alt="";seam.className="fold";
  root.append(photo,canvas,controls,seam,live);host.append(root);
  const ink=sidebarInk(canvas,{
    "message.fill":"M5 17C-1 12 3 3 12 3S25 15 17 18Q13 20 9 19L4 22Z",
    envelope:"M2 5H22V19H2ZM2 6L12 14L22 6",
    lock:"M5 10H19V21H5ZM8 10V7A4 4 0 1 1 16 7V10",
    "lock.open":"M5 10H19V21H5ZM8 10V7A4 4 0 1 1 16 7",
    // Nested outlines, so stroked symbols read as solid.
    "pause.fill":"M7 5H10V19H7ZM8.5 6V18M14 5H17V19H14ZM15.5 6V18",
    "play.fill":"M6 4L20 12L6 20ZM7.5 7L16 12L7.5 17ZM9 10L12.5 12L9 14Z",
    "music.note":"M9 18V6L20 3V15M9 9L20 6M9 18A3 3 0 1 1 3 18A3 3 0 1 1 9 18M20 15A3 3 0 1 1 14 15A3 3 0 1 1 20 15",
    photo:"M3 5H21V19H3ZM3 16L9 10L14 15L17 12L21 16M17 8A1 1 0 1 1 15 8A1 1 0 1 1 17 8"
  });
  function place(node,b){
    Object.assign(node.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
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
        node.onclick=e=>paint(e.detail?2:8,t.id);
        node.onfocus=()=>{if(node.matches(":focus-visible")){keyed=t.id;if(hot!==t.id)paint(1,t.id)}};
        // A press blurs the last control; only a keyboard highlight leaves with it.
        node.onblur=()=>{if(keyed===t.id){keyed="";if(node.isConnected&&hot===t.id)paint(1,"")}};
        controls.append(node);buttons.set(t.id,node);
      }
      node.setAttribute("aria-label",t.label);node.disabled=t.disabled;
      place(node,t.box);
    }
    for(const [id,node] of buttons)if(!seen.has(id)){buttons.delete(id);node.remove()}
    if(previous&&!previous.isConnected)(buttons.get("key1")||buttons.get("unlock")||buttons.get("lock"))?.focus({preventScroll:true});
    if(live.textContent!==notice)live.textContent=notice;
  }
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
  root.onkeydown=e=>{
    if(e.key==="Escape")paint(8,"escape");
    if(!e.metaKey&&!e.ctrlKey&&buttons.has("key"+e.key)){paint(8,"key"+e.key);return}
    const arrow={ArrowUp:"up",ArrowDown:"down",ArrowLeft:"left",ArrowRight:"right"}[e.key];
    if(!arrow)return;
    e.preventDefault();paint(5,arrow);buttons.get(hot)?.focus({preventScroll:true});
  };
  const observer=new ResizeObserver(schedule);observer.observe(host);
  contrast.addEventListener("change",schedule);
  photo.onload=()=>{if(!closed)surface.image(photo,()=>{ready=true;paint()})};
  photo.src=images.Summit;
  const timer=setInterval(schedule,1000);
  return {get frame(){return frame},close(){
    closed=true;clearInterval(timer);observer.disconnect();contrast.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
