function mountChord(host,{images,renderer,fold}={}){
  const core=createChord(),root=document.createElement("section"),buttons=new Map();
  const stage=document.createElement("canvas"),canvas=document.createElement("canvas");
  const controls=document.createElement("div"),seam=document.createElement("div"),live=document.createElement("output");
  root.className="glint aperture";stage.className="glint-photo";canvas.className="glint-ink";
  controls.className="glint-inputs";seam.className="fold";seam.hidden=true;
  root.append(stage,canvas,controls,seam,live);host.append(root);
  const ink=sidebarInk(canvas,{
    minus:"M4 12H20",plus:"M4 12H20M12 4V20",
    "arrow.clockwise":"M20 12A8 8 0 1 1 16.5 5.4M17.5 1.5V6.3H12.7",
    "rectangle.lefthalf.inset.filled":"M2 5H22V19H2ZM12 5V19M4 8H10M4 10H10M4 12H10M4 14H10M4 16H10",
    pencil:"M3 16L17 2L22 7L8 21L2 22ZM14 5L19 10M3 16L8 21"
  });
  const contrast=matchMedia("(prefers-contrast:more), (prefers-reduced-transparency:reduce)");
  const source=["BlueHour","Pond","Trails","Tide"].map(key=>{
    const photo=new Image();photo.src=images[key];return photo;
  });
  let ready=false,closed=false,raf=0,frame,result,cache="",pointer,keyed="";
  function schedule(){if(!closed&&!raf)raf=requestAnimationFrame(()=>{raf=0;paint()})}
  const surface=controlSurface(root,schedule,name=>root.dataset.renderer=name,renderer!=="canvas");
  function place(node,b){
    Object.assign(node.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
  // Give both glass paths the same composited, rotated and clipped photograph.
  function renderStage(width,height,scale){
    const {index,turn,image:b,crop,divider}=result;
    const key=JSON.stringify([width,height,scale,index,turn,b,crop,divider]);
    if(key===cache)return;
    cache=key;
    stage.width=Math.round(width*scale);stage.height=Math.round(height*scale);
    stage.naturalWidth=stage.width;stage.naturalHeight=stage.height;
    // The glass texture cache uses the source identity to invalidate mipmaps.
    stage.src=key;stage.complete=true;
    const ctx=stage.getContext("2d",{alpha:false});
    ctx.setTransform(scale,0,0,scale,0,0);
    ctx.fillStyle="#0a0e16";ctx.fillRect(0,0,width,height);
    ctx.beginPath();ctx.rect(crop.x,crop.y,crop.w,crop.h);ctx.clip();
    const w=turn%2?b.h:b.w,h=turn%2?b.w:b.h;
    function draw(){
      ctx.save();ctx.translate(b.x+b.w/2,b.y+b.h/2);ctx.rotate(turn*Math.PI/2);
      ctx.drawImage(source[index],-w/2,-h/2,w,h);ctx.restore();
    }
    draw();
    if(divider>0){
      ctx.beginPath();ctx.rect(0,0,divider,height);ctx.clip();ctx.filter="grayscale(1)";draw();
    }
    surface.image(stage);
  }
  function paint(kind=0,text="",px=0,py=0){
    if(!ready||closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    if(!width||!height)return;
    const hinge=fold==="book"?{x:width/2-12,y:0,w:24,h:height}:
      fold==="tabletop"?{x:0,y:height/2-12,w:width,h:24}:null;
    seam.hidden=!hinge;if(hinge)place(seam,hinge);
    const view={width,height,hinge:hinge||{},touch:matchMedia("(pointer: coarse)").matches,opaque:contrast.matches,crop:{x:0,y:0,width,height,image:stage}};
    result=core.step(view,kind,text,px,py,performance.now()/1000,matchMedia("(prefers-reduced-motion:reduce)").matches);
    frame=result.frame;if(frame.moving)schedule();
    root.setAttribute("aria-label",result.description);
    const scale=Math.min(3,devicePixelRatio);
    renderStage(width,height,scale);
    surface.draw({...frame,grade:{saturation:1,gain:1,offset:0,warmth:0}},view,result.finish,scale);
    ink(frame,view,scale);
    const seen=new Set();
    for(const t of frame.targets){
      seen.add(t.id);
      let node=buttons.get(t.id);
      if(!node){
        node=document.createElement("button");node.type="button";node.dataset.id=t.id;
        if(t.id!=="split"){
          // Keyboard clicks carry no detail, and their changes land at once.
          node.onclick=e=>paint(e.detail?2:8,t.id);
          node.onpointerdown=e=>{if(!e.button)paint(7,t.id)};
          node.onpointerup=node.onpointercancel=e=>{paint(7,"");if(e.pointerType==="touch")paint(1,"")};
        }
        node.onfocus=()=>{if(node.matches(":focus-visible")){keyed=t.id;paint(1,t.id)}};
        // A press blurs the last control; only a keyboard highlight leaves with it.
        node.onblur=()=>{if(keyed===t.id){keyed="";if(node.isConnected)paint(1,"")}};
        node.onpointerenter=e=>{if(e.pointerType!=="touch"&&!pointer)paint(1,t.id)};
        node.onpointerleave=()=>{if(node.isConnected&&!pointer)paint(1,"")};
        controls.append(node);buttons.set(t.id,node);
      }
      node.setAttribute("aria-label",t.label);
      if(["markup","highlight","pen","inspector","compare","fit"].includes(t.id))node.setAttribute("aria-pressed",String(t.selected));
      if(t.id==="split"){
        node.setAttribute("role","slider");node.setAttribute("aria-valuemin","10");node.setAttribute("aria-valuemax","90");
        node.setAttribute("aria-valuenow",String(Math.round(100*(result.divider-frame.layout.body.x)/frame.layout.body.w)));
      }
      place(node,t.box);
    }
    for(const [id,node] of buttons)if(!seen.has(id)){buttons.delete(id);node.remove()}
    const info=frame.lenses.some(l=>l.id==="inspector")?frame.ink.filter(i=>i.kind==="text").slice(-12).map(i=>i.text).join(", "):"";
    const message=info||result.notice;
    if(live.textContent!==message)live.textContent=message;
  }
  function event(kind,e){
    const b=root.getBoundingClientRect();paint(kind,"",e.clientX-b.left,e.clientY-b.top);
  }
  root.onpointerdown=e=>{
    if(!e.isPrimary||e.button!==0||(e.target!==root&&e.target.dataset.id!=="split"))return;
    pointer=e.pointerId;root.setPointerCapture(pointer);event(3,e);
  };
  root.onpointermove=e=>{if(pointer===e.pointerId)event(4,e)};
  root.onpointerup=root.onpointercancel=e=>{
    if(pointer===undefined&&!e.target.dataset.id)paint(7,"");
    if(pointer===e.pointerId){pointer=undefined;event(e.type==="pointerup"?5:6,e)}
  };
  root.onkeydown=e=>{
    if(e.key==="Escape")paint(8,"escape");
    if(e.target.dataset.id==="split"&&["ArrowLeft","ArrowRight"].includes(e.key)){
      e.preventDefault();paint(8,e.key==="ArrowLeft"?"left":"right");
    }
  };
  const observer=new ResizeObserver(schedule);observer.observe(host);
  contrast.addEventListener("change",schedule);
  Promise.all(source.map(img=>img.decode())).then(()=>{ready=true;paint()});
  return {get frame(){return frame},get result(){return result},close(){
    closed=true;observer.disconnect();contrast.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
