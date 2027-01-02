function mountChord(host,{images,renderer,fold,scene}={}){
  const core=createChord(),root=document.createElement("section"),photo=new Image();
  const canvas=document.createElement("canvas"),controls=document.createElement("div");
  const seam=document.createElement("div"),live=document.createElement("output"),buttons=new Map();
  root.className="glint relay";root.setAttribute("aria-label","Relay Studio");
  controls.className="glint-inputs";canvas.className="glint-ink";
  photo.className="glint-photo";photo.alt="";seam.className="fold";
  root.append(photo,canvas,controls,seam,live);host.append(root);
  const thumbnails=new Map();
  const ink=sidebarInk(canvas,{
    "airplayaudio":"M4 17A10 10 0 1 1 20 17M7 15A6.5 6.5 0 1 1 17 15M10 13A3.2 3.2 0 1 1 14 13M12 14L7 22H17Z",
    "message.fill":"M3 19L5 16C-6 0 29 -3 22 14Q19 20 9 19L4 21Z",
    envelope:"M2 5H22V19H2ZM2 6L12 14L22 6M2 19L9 12M22 19L15 12",
    checkmark:"M3 12L9 18L21 5",
    scribble:"M2 17Q17 -9 13 9L7 17Q4 23 12 16Q19 6 18 14Q14 22 22 15",
    ellipsis:"M4 12H5M12 12H13M20 12H21",
    "doc.on.doc":"M9 8H21V22H9ZM6 16H3V2H15V5",
    link:"M10 8L13 5Q21 -2 22 7Q22 10 16 14M14 16L11 19Q3 26 2 17Q2 14 8 10M8 16L16 8",
    pencil:"M3 16L17 2L22 7L8 21L2 22ZM14 5L19 10M3 16L8 21",
    printer:"M6 8V2H18V8M6 17H2V8H22V17H18M6 14H18V22H6ZM17 11H19",
    folder:"M2 6H9L11 8H22V20H2ZM2 11H22",
    "chevron.forward":"M9 4L17 12L9 20",
    "chevron.up.chevron.down":"M6 9L12 3L18 9M6 15L12 21L18 15",
    photo:"M3 5H21V19H3ZM3 16L9 10L14 15L17 12L21 16M17 8A1 1 0 1 1 15 8A1 1 0 1 1 17 8"
  });
  function place(node,b){
    Object.assign(node.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
  let ready=false,closed=false,raf=0,frame,keyed="";
  const surface=controlSurface(root,schedule,name=>root.dataset.renderer=name,renderer!=="canvas");
  const contrast=matchMedia("(prefers-contrast:more), (prefers-reduced-transparency:reduce)");
  function schedule(){if(!closed&&!raf)raf=requestAnimationFrame(()=>{raf=0;paint()})}
  function paint(kind=0,text=""){
    if(!ready||closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    const hinge=fold==="book"?{x:width/2-12,y:0,w:24,h:height}:
      fold==="tabletop"?{x:0,y:height/2-12,w:width,h:24}:null;
    seam.hidden=!hinge;if(hinge)place(seam,hinge);
    const view={width,height,touch:!!hinge||matchMedia("(pointer: coarse)").matches,hinge:hinge||{},opaque:contrast.matches,crop:{x:0,y:0,width,height,image:photo}};
    const result=core.step(view,kind,text,performance.now()/1000,matchMedia("(prefers-reduced-motion:reduce)").matches);
    const {frame:f,finish,notice,status}=result;
    frame=f;if(f.moving)schedule();
    root.setAttribute("aria-label",result.description);
    const scale=Math.min(3,devicePixelRatio);
    root.dataset.light=finish.style.light;
    surface.draw({...f,grade:{saturation:1,gain:1,offset:0,warmth:0}},view,finish,scale);
    ink({...f,ink:f.ink.filter(i=>i.kind!=="picture")},view,scale);
    const ctx=canvas.getContext("2d");
    for(const i of f.ink.filter(i=>i.kind==="picture")){
      const img=thumbnails.get(i.text);
      if(!img?.naturalWidth)continue;
      const {x,y,w,h}=i.box,ratio=Math.max(w/img.naturalWidth,h/img.naturalHeight);
      const dw=img.naturalWidth*ratio,dh=img.naturalHeight*ratio;
      ctx.save();ctx.setTransform(scale,0,0,scale,0,0);
      ctx.beginPath();ctx.roundRect(x,y,w,h,i.size);ctx.clip();
      ctx.drawImage(img,x+(w-dw)/2,y+(h-dh)/2,dw,dh);ctx.restore();
    }
    const targets=f.targets;
    const seen=new Set();
    for(const t of targets){

      seen.add(t.id);
      let node=buttons.get(t.id);
      if(!node){
        node=document.createElement("button");node.type="button";node.dataset.id=t.id;
        node.onclick=()=>{if(!swiped)paint(2,t.id)};
        node.onpointerenter=e=>{if(e.pointerType!=="touch")paint(1,t.id)};
        node.onfocus=()=>{if(node.matches(":focus-visible")){keyed=t.id;paint(6,t.id)}};
        node.onpointerleave=()=>{if(node.isConnected)paint(1,"")};
        // A press blurs the last control; only a keyboard highlight leaves with it.
        node.onblur=()=>{if(keyed===t.id){keyed="";if(node.isConnected)paint(1,"")}};
        controls.append(node);buttons.set(t.id,node);
      }
      node.setAttribute("aria-label",t.label);node.disabled=t.disabled;
      node.setAttribute("aria-pressed",String(t.selected));
      place(node,t.box);
    }
    for(const [id,node] of buttons)if(!seen.has(id)){buttons.delete(id);node.remove()}
    const message=notice||status;
    if(live.textContent!==message)live.textContent=message;
  }
  let last=-Infinity,start,swiped=false;
  root.onwheel=e=>{
    e.preventDefault();
    const delta=Math.abs(e.deltaX)>Math.abs(e.deltaY)?e.deltaX:e.deltaY;
    if(Math.abs(delta)>2&&e.timeStamp-last>85){paint(2,delta>0?"next":"prev");last=e.timeStamp}
  };
  root.onpointerdown=e=>{
    swiped=false;
    const id=e.target.dataset.id||"";
    if(id&&!e.button)paint(5,id);
    if(id.startsWith("person")||id==="airdrop")start=e.clientX;
  };
  root.onpointermove=e=>{
    if(start!==undefined&&Math.abs(e.clientX-start)>32){
      swiped=true;paint(5,"");root.setPointerCapture(e.pointerId);paint(2,e.clientX<start?"next":"prev");start=e.clientX;
    }
  };
  root.onpointerup=root.onpointercancel=e=>{
    start=undefined;paint(5,"");
    if(e.pointerType==="touch")paint(1,"");
  };
  root.onkeydown=e=>{
    swiped=false;
    if(e.key==="Escape")paint(3,"escape");
    if(e.key.startsWith("Arrow")){
      e.preventDefault();
      const list=frame.targets,at=list.findIndex(t=>t.id===e.target.dataset.id);
      const delta=["ArrowLeft","ArrowUp"].includes(e.key)?-1:1;
      buttons.get(list[(at+delta+list.length)%list.length].id).focus({preventScroll:true});
    }
  };
  const observer=new ResizeObserver(schedule);observer.observe(host);
  contrast.addEventListener("change",schedule);
  photo.onload=()=>{if(!closed)surface.image(photo,()=>{ready=true;paint(4,scene||"")})};
  for(const [key,url] of Object.entries(images)){
    const img=new Image();img.onload=schedule;thumbnails.set(key,img);img.src=url;
  }
  photo.src=images.Tide;

  return {get frame(){return frame},close(){
    closed=true;observer.disconnect();contrast.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
