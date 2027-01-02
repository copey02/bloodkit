function mountChord(host,{images,renderer,fold,scene,touch}={}){
  const core=createChord(),root=document.createElement("section"),photo=new Image();
  const canvas=document.createElement("canvas"),controls=document.createElement("div");
  const seam=document.createElement("div"),live=document.createElement("output"),buttons=new Map();
  root.className="glint spaces";root.setAttribute("role","group");root.tabIndex=-1;
  controls.className="glint-inputs";canvas.className="glint-ink";
  photo.className="glint-photo";photo.alt="";seam.className="fold";
  root.append(photo,canvas,controls,seam,live);host.append(root);
  const prints=new Map();
  function picture(g,item,{x,y,w,h}){
    const img=prints.get(item.text);
    if(!img?.naturalWidth)return;
    const ratio=Math.max(w/img.naturalWidth,h/img.naturalHeight);
    const sw=w/ratio,sh=h/ratio;
    g.save();g.beginPath();g.roundRect(x,y,w,h,item.size);g.clip();
    g.drawImage(img,(img.naturalWidth-sw)/2,(img.naturalHeight-sh)/2,sw,sh,x,y,w,h);g.restore();
  }
  const ink=sidebarInk(canvas,{
    safari:"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M17 7L13.6 13.6L7 17L10.4 10.4Z",
    "camera.aperture":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M9 2.5L15.5 13.5M19.5 5.5L9 9.5M21.5 15L12.5 8M15 21.5L8.5 10.5M4.5 18.5L15 14.5M2.5 9L11.5 16",
    terminal:"M4 4H20Q22 4 22 6V18Q22 20 20 20H4Q2 20 2 18V6Q2 4 4 4ZM6 8.5L9.5 12L6 15.5M12 15.5H17",
    message:"M12 3.5C18 3.5 22 7 22 11.5S18 19.5 12 19.5Q10.500 19.5 9 19.200L4.500 21.500L5.300 17.400Q2 15 2 11.5C2 7 6 3.5 12 3.5Z",
    plus:"M12 4V20M4 12H20",
    command:"M9 9H15V15H9ZM9 9V6A3 3 0 1 0 6 9ZM15 9H18A3 3 0 1 0 15 6ZM15 15V18A3 3 0 1 0 18 15ZM9 15H6A3 3 0 1 0 9 18Z",
    "rectangle.3.group":"M2.500 4H12V11H2.500ZM15 4H21.500V11H15ZM5 14H19V20.500H5Z",
    "macwindow.on.rectangle":"M6 7H22V20H6ZM6 10.500H22M3 16H2V3H18V4.500"
  },picture);
  function place(node,b){
    Object.assign(node.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
  let ready=false,closed=false,raf=0,frame,mode=0;
  const surface=controlSurface(root,schedule,name=>root.dataset.renderer=name,renderer!=="canvas");
  const contrast=matchMedia("(prefers-contrast:more), (prefers-reduced-transparency:reduce)");
  const coarse=matchMedia("(pointer: coarse)");
  function schedule(){if(!closed&&!raf)raf=requestAnimationFrame(()=>{raf=0;paint()})}
  function paint(kind=0,text=""){
    if(!ready||closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    const hinge=fold==="book"?{x:width/2-12,y:0,w:24,h:height}:
      fold==="tabletop"?{x:0,y:height/2-12,w:width,h:24}:null;
    seam.hidden=!hinge;if(hinge)place(seam,hinge);
    const view={width,height,touch:!!touch||!!hinge||coarse.matches,hinge:hinge||{},opaque:contrast.matches,crop:{x:0,y:0,width,height,image:photo}};
    const result=core.step(view,kind,text,performance.now()/1000,matchMedia("(prefers-reduced-motion:reduce)").matches);
    const {frame:f,finish,status}=result;
    frame=f;if(f.moving)schedule();
    mode=f.targets.findIndex(t=>t.id.startsWith("mode")&&t.selected);
    root.setAttribute("aria-label",result.description);
    const scale=Math.min(3,devicePixelRatio);
    root.dataset.light=finish.style.light;
    root.dataset.drag=f.dragging?"window":"";
    surface.draw({...f,grade:{saturation:1,gain:1,offset:0,warmth:0}},view,finish,scale);
    ink(f,view,scale);
    const seen=new Set();
    for(const t of f.targets){
      seen.add(t.id);
      let node=buttons.get(t.id);
      if(!node){
        node=document.createElement("button");node.type="button";node.dataset.id=t.id;
        // Pointers go through the root. A click without one is a key or a screen reader.
        node.onclick=e=>{if(!e.detail)paint(2,t.id)};
        node.onfocus=()=>{if(node.matches(":focus-visible"))paint(1,t.id)};
        node.onblur=()=>{if(node.isConnected&&!held)paint(1,"")};
        controls.append(node);buttons.set(t.id,node);
      }
      if(node.getAttribute("aria-label")!==t.label)node.setAttribute("aria-label",t.label);
      if(/^(win|space|mode|app)\d/.test(t.id))node.setAttribute("aria-pressed",String(t.selected));
      place(node,t.box);
    }
    for(const [id,node] of buttons)if(!seen.has(id)){
      const had=document.activeElement===node;
      buttons.delete(id);node.remove();
      // Keep the keyboard inside when the focused control goes away.
      if(had)root.focus({preventScroll:true});
    }
    if(live.textContent!==status)live.textContent=status;
  }
  let held=false,over="",last=-Infinity;
  function at(e){const b=root.getBoundingClientRect();return (e.clientX-b.left)+" "+(e.clientY-b.top)}
  root.onpointerdown=e=>{
    if(e.button)return;
    held=true;root.setPointerCapture(e.pointerId);paint(5,at(e));
  };
  root.onpointermove=e=>{
    if(held){paint(6,at(e));return}
    const id=e.target.dataset?.id||"";
    if(e.pointerType!=="touch"&&id!==over){over=id;paint(8,at(e))}
  };
  root.onpointerup=e=>{if(held){held=false;over="";paint(7,at(e))}};
  root.onpointercancel=()=>{held=false;over="";paint(10)};
  root.onpointerleave=()=>{if(!held&&over){over="";paint(8,"-1 -1")}};
  root.onwheel=e=>{
    e.preventDefault();
    const delta=Math.abs(e.deltaX)>Math.abs(e.deltaY)?e.deltaX:e.deltaY;
    if(Math.abs(delta)>2&&e.timeStamp-last>110){paint(9,delta>0?"next":"prev");last=e.timeStamp}
  };
  const keys={ArrowLeft:"left",ArrowRight:"right",ArrowUp:"up",ArrowDown:"down",Escape:"escape"};
  root.onkeydown=e=>{
    if(e.metaKey||e.ctrlKey||e.altKey)return;
    let key=keys[e.key];
    // The switcher takes Tab, Return, Q and H, as it does while Command is held.
    if(mode===1)key||={Tab:e.shiftKey?"backtab":"tab",Enter:"enter",q:"q",h:"h"}[e.key];
    if(!key)return;
    e.preventDefault();paint(3,key);
    if(frame.focus)buttons.get(frame.focus)?.focus({preventScroll:true});
  };
  const observer=new ResizeObserver(schedule);observer.observe(host);
  for(const m of [contrast,coarse])m.addEventListener("change",schedule);
  photo.onload=()=>{if(!closed)surface.image(photo,()=>{ready=true;paint(4,scene||"")})};
  for(const [key,url] of Object.entries(images)){
    const img=new Image();img.onload=schedule;prints.set(key,img);img.src=url;
  }
  photo.src=images.Stillwater;

  return {get frame(){return frame},close(){
    closed=true;observer.disconnect();
    for(const m of [contrast,coarse])m.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
