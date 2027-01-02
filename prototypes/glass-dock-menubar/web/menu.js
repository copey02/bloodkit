function mountChord(host,{images,renderer,fold}={}){
  const core=createChord(),root=document.createElement("section"),photo=new Image();
  const canvas=document.createElement("canvas"),controls=document.createElement("div");
  const seam=document.createElement("div"),live=document.createElement("output"),buttons=new Map();
  root.className="glint harbor";root.setAttribute("aria-label","Harbor Desktop");
  controls.className="glint-inputs";canvas.className="glint-ink";
  photo.className="glint-photo";photo.alt="";seam.className="fold";
  root.append(photo,canvas,controls,seam,live);host.append(root);
  const ink=sidebarInk(canvas,{
    "message.fill":"M5 17C-1 12 3 3 12 3S25 15 17 18Q13 20 9 19L4 22Z",
    envelope:"M2 5H22V19H2ZM2 6L12 14L22 6",
    sailboat:"M11 2V15H3ZM14 5L21 15H14ZM2 18H22L18 22H6Z",
    "music.note":"M9 18V6L20 3V15M9 9L20 6M9 18A3 3 0 1 1 3 18A3 3 0 1 1 9 18M20 15A3 3 0 1 1 14 15A3 3 0 1 1 20 15",
    "note.text":"M4 3H20V21H4ZM4 8H20M8 12H16M8 16H14",
    folder:"M2 6H9L11 8H22V20H2ZM2 11H22",
    trash:"M3 6H21M9 5V3H15V5M5 6L7 21H17L19 6M10 10V17M14 10V17",
    wifi:"M2 8Q12 0 22 8M5 12Q12 6 19 12M8 16Q12 12 16 16M11 19H13",
    "battery.100":"M2 7H20V17H2ZM23 10V14M5 10H17V14H5Z",
    clock:"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 6V12L16 14",
    "arrow.left":"M21 12H3L11 4M3 12L11 20",
    magnifyingglass:"M17 10a7 7 0 1 1-14 0a7 7 0 1 1 14 0M15 15L21 21",
    moon:"M21 15Q15 17 10 12Q6 8 8 3A9.5 9.5 0 1 0 21 15Z",
    circle:"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12",
    calendar:"M3 5H21V21H3ZM3 10H21M8 3V7M16 3V7M8 14H10M14 14H16",
    xmark:"M5 5L19 19M5 19L19 5",checkmark:"M3 12L10 19L21 5",
    "chevron.up":"M4 16L12 8L20 16","chevron.down":"M4 8L12 16L20 8",
    photo:"M3 5H21V19H3ZM3 16L9 10L14 15L17 12L21 16M17 8A1 1 0 1 1 15 8A1 1 0 1 1 17 8"
  });
  function place(node,b){
    Object.assign(node.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
  let ready=false,closed=false,raf=0,frame;
  const surface=controlSurface(root,schedule,name=>root.dataset.renderer=name,renderer!=="canvas");
  const contrast=matchMedia("(prefers-contrast:more), (prefers-reduced-transparency:reduce)");
  function schedule(){if(!closed&&!raf)raf=requestAnimationFrame(()=>{raf=0;paint()})}
  function paint(kind=0,text=""){
    if(!ready||closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    const hinge=fold==="book"?{x:width/2-12,y:0,w:24,h:height}:
      fold==="tabletop"?{x:0,y:height/2-12,w:width,h:24}:null;
    seam.hidden=!hinge;if(hinge)place(seam,hinge);
    const view={width,height,hinge:hinge||{},opaque:contrast.matches,crop:{x:0,y:0,width,height,image:photo}};
    const result=core.step(view,kind,text);
    const {frame:f,finish,notice}=result;
    frame=f;if(f.moving)schedule();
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
        node.onclick=()=>paint(2,t.id);
        node.onpointerenter=node.onfocus=()=>paint(1,t.id);
        node.onpointerleave=node.onblur=()=>{if(node.isConnected)paint(1,"")};
        controls.append(node);buttons.set(t.id,node);
      }
      node.setAttribute("aria-label",t.label);node.disabled=t.disabled;
      if(t.id.startsWith("dock"))node.setAttribute("aria-pressed",t.selected);
      if(["App","File","View","Window"].includes(t.id))node.setAttribute("aria-expanded",t.selected);
      place(node,t.box);
    }
    for(const [id,node] of buttons)if(!seen.has(id)){buttons.delete(id);node.remove()}
    if(previous&&!previous.isConnected)buttons.get("App")?.focus({preventScroll:true});
    if(live.textContent!==notice)live.textContent=notice;
  }
  root.onclick=e=>{if(e.target===root)paint(2,"")};
  root.onkeydown=e=>{
    const key=e.metaKey&&e.key==="n"?"New Note":e.metaKey&&e.shiftKey&&e.key==="L"?"Downloads":
      ({ArrowLeft:"left",ArrowRight:"right",Escape:"escape"})[e.key];
    if(key){e.preventDefault();paint(2,key)}
  };
  const observer=new ResizeObserver(schedule);observer.observe(host);
  contrast.addEventListener("change",schedule);
  photo.onload=()=>{if(!closed)surface.image(photo,()=>{ready=true;paint()})};
  photo.src=images.BlueHour;
  const timer=setInterval(schedule,1000);
  return {get frame(){return frame},close(){
    closed=true;clearInterval(timer);observer.disconnect();contrast.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
