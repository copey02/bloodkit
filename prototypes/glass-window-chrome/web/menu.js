function mountChord(host,{images,renderer,fold}={}){
  const core=createChord(),root=document.createElement("section"),photo=new Image();
  const canvas=document.createElement("canvas"),controls=document.createElement("div");
  const seam=document.createElement("div"),live=document.createElement("output"),buttons=new Map();
  root.className="glint cascade";root.setAttribute("aria-label","Cascade Studio");
  controls.className="glint-inputs";canvas.className="glint-ink";
  photo.className="glint-photo";photo.alt="";seam.className="fold";
  root.append(photo,canvas,controls,seam,live);host.append(root);
  const query=document.createElement("input");
  query.hidden=true;query.placeholder="Search photos";query.setAttribute("aria-label",query.placeholder);
  query.oninput=e=>{if(!e.isComposing)paint(3,query.value)};
  query.oncompositionend=()=>paint(3,query.value);
  controls.append(query);
  const floating=document.createElement("canvas");
  floating.className="glint-ink floating";root.append(floating);
  const thumbnails=new Map();
  const symbols={
    clock:"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 6V12L16 14",
    folder:"M2 6H9L11 8H22V20H2ZM2 11H22",
    desktopcomputer:"M2 4H22V17H2ZM12 17V21M7 21H17",
    cloud:"M7 19C0 19 0 10 6 10C7 2 18 2 19 10C25 11 23 19 18 19Z",
    "arrow.down.circle":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 6V17M7 12L12 17L17 12",
    "chevron.backward":"M15 4L7 12L15 20","chevron.forward":"M9 4L17 12L9 20",
    "square.and.arrow.up":"M7 9H4V22H20V9H17M12 15V2M7 7L12 2L17 7",
    "square.grid.2x2":"M3 3H10V10H3ZM14 3H21V10H14ZM3 14H10V21H3ZM14 14H21V21H14Z",
    "sidebar.left":"M2 4H22V20H2ZM9 4V20",
    "list.bullet":"M3 6H4M3 12H4M3 18H4M8 6H21M8 12H21M8 18H21",
    magnifyingglass:"M17 10a7 7 0 1 1-14 0a7 7 0 1 1 14 0M15 15L21 21",
    photo:"M3 5H21V19H3ZM3 16L9 10L14 15L17 12L21 16M17 8A1 1 0 1 1 15 8A1 1 0 1 1 17 8",
    // Doubled strokes, so the glyphs stay solid at eight points.
    minus:"M3 11H21M3 13H21",xmark:"M4 5L19 20M5 4L20 19M19 4L4 19M20 5L5 20",
    "arrow.up.left.and.arrow.down.right":"M4 14V4H14M5.6 13V5.6H13M4 5L19 20M5 4L20 19M20 10V20H10M18.4 11V18.4H11"
  };
  const ink=sidebarInk(canvas,symbols),menuInk=sidebarInk(floating,symbols);
  function place(node,b){
    Object.assign(node.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
  }
  let ready=false,closed=false,raf=0,frame,pitch=58,keyed="",hot="",over="",held="",popup=null;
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
    const {frame:f,finish,notice,overlay}=result;
    frame=f;pitch=result.pitch;hot=result.hot;popup=overlay.targets.length?overlay.lenses[0].box:null;if(f.moving)schedule();
    root.setAttribute("aria-label",result.description);
    const scale=Math.min(3,devicePixelRatio);
    root.dataset.light=finish.style.light;
    surface.draw({...f,lenses:f.lenses.concat(overlay.lenses),grade:{saturation:1,gain:1,offset:0,warmth:0}},view,finish,scale);
    ink({...f,ink:f.ink.filter(i=>i.kind!=="picture")},view,scale);
    const ctx=canvas.getContext("2d");
    for(const i of f.ink.filter(i=>i.kind==="picture")){
      const img=thumbnails.get(i.text);
      if(!img?.naturalWidth)continue;
      const {x,y,w,h}=i.box,ratio=Math.max(w/img.naturalWidth,h/img.naturalHeight);
      const dw=img.naturalWidth*ratio,dh=img.naturalHeight*ratio;
      ctx.save();ctx.globalAlpha=i.alpha;ctx.setTransform(scale,0,0,scale,0,0);
      ctx.beginPath();ctx.roundRect(x,y,w,h,i.size);ctx.clip();
      ctx.drawImage(img,x+(w-dw)/2,y+(h-dh)/2,dw,dh);ctx.restore();
    }
    menuInk(overlay,view,scale);
    const targets=f.targets.concat(overlay.targets).flatMap(t=>t.id!=="zoom"?[t]:
      ["close","mini","zoom"].map((id,i)=>({...t,id,label:["Close","Minimize","Move and Resize"][i],
        box:{...t.box,x:t.box.x+23*i,w:23}})));
    const seen=new Set();

    const field=targets.find(t=>t.role==="textbox");
    const starting=field&&query.hidden;
    query.hidden=!field;
    if(field){
      place(query,field.box);
      if(query.value!==field.value)query.value=field.value;
      if(starting&&text==="search")query.focus({preventScroll:true});
    }
    for(const t of targets){
      if(t.role==="textbox")continue;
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
      node.setAttribute("aria-pressed",String(t.selected));
      place(node,t.box);
    }
    let lost=false;
    for(const [id,node] of buttons)if(!seen.has(id)){lost||=node===document.activeElement;buttons.delete(id);node.remove()}
    // Keep the keyboard where it was when the focused control goes away.
    if(lost)(buttons.get("zoom")||buttons.get("restore"))?.focus({preventScroll:true});
    if(live.textContent!==notice)live.textContent=notice;
  }
  // Only a press that began outside puts the menu away.
  root.onclick=e=>{if(e.target===root&&!held)paint(2,"")};
  let last=-Infinity,start;
  root.onwheel=e=>{
    e.preventDefault();
    if(Math.abs(e.deltaY)>2&&e.timeStamp-last>85){paint(2,e.deltaY>0?"next":"prev");last=e.timeStamp}
  };
  const local=e=>{const r=root.getBoundingClientRect();return {x:e.clientX-r.x,y:e.clientY-r.y}};
  function within(e){
    const p=local(e),b=popup;
    return !!b&&p.x>=b.x&&p.x<b.x+b.w&&p.y>=b.y&&p.y<b.y+b.h;
  }
  root.onpointerdown=e=>{
    if(e.pointerType==="touch"&&!popup)start=e.clientY;
    held=e.target.dataset.id||(within(e)?"popover":"");
    if(e.target.dataset.id&&!e.button)paint(7,held);
  };
  // Hover follows a mouse that moved, so a window gliding under a still pointer lights nothing.
  root.onpointermove=e=>{
    // Each row of travel scrolls one row, so the list keeps up with the finger.
    while(start!==undefined&&Math.abs(e.clientY-start)>=pitch){
      const up=e.clientY<start;
      root.setPointerCapture(e.pointerId);paint(7,"");paint(1,"");paint(2,up?"next":"prev");start+=up?-pitch:pitch;
    }
    if(e.pointerType==="touch")return;
    const next=e.target.dataset.id||(within(e)?"popover":"");
    if(next!==over||(next&&next!==hot&&!e.buttons)){over=next;paint(6,next)}
  };
  root.onpointerleave=e=>{if(e.pointerType!=="touch"){over="";paint(6,"")}};
  root.onpointerup=root.onpointercancel=e=>{start=undefined;paint(7,"");if(e.pointerType==="touch")paint(1,"")};
  root.onkeydown=e=>{
    if(e.isComposing)return;
    const typing=e.target===query;
    if(e.key==="Escape")paint(8,"escape");
    const arrow={ArrowUp:"up",ArrowDown:"down",ArrowLeft:"left",ArrowRight:"right"}[e.key];
    if(!arrow||(typing&&(arrow==="left"||arrow==="right")))return;
    e.preventDefault();paint(5,arrow);
    if(popup)buttons.get(hot)?.focus({preventScroll:true});
  };
  const observer=new ResizeObserver(schedule);observer.observe(host);
  contrast.addEventListener("change",schedule);
  photo.onload=()=>{if(!closed)surface.image(photo,()=>{ready=true;paint()})};
  for(const [key,url] of Object.entries(images)){
    const img=new Image();img.onload=schedule;thumbnails.set(key,img);img.src=url;
  }
  photo.src=images.Drift;

  return {get frame(){return frame},close(){
    closed=true;observer.disconnect();contrast.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
