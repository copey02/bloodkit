function mountChord(host,{images,renderer,fold}={}){
  const core=createChord(),root=document.createElement("section"),photo=new Image(),preview=new Image();
  const canvas=document.createElement("canvas"),controls=document.createElement("div");
  const seam=document.createElement("div"),live=document.createElement("output");
  const field=document.createElement("input"),buttons=new Map();
  root.className="glint lumen";root.setAttribute("aria-label","Lumen");
  controls.className="glint-inputs";canvas.className="glint-ink";
  photo.className="glint-photo";photo.alt="";preview.className="preview";preview.hidden=true;
  field.placeholder="Search or Ask";field.setAttribute("aria-label",field.placeholder);
  field.autocomplete="off";field.spellcheck=false;seam.className="fold";
  controls.append(field);root.append(photo,canvas,preview,controls,seam,live);host.append(root);
  const ink=sidebarInk(canvas,{
    "magnifyingglass":"M17 10a7 7 0 1 1-14 0a7 7 0 0 1 14 0M15 15L21.4 21.4",
    "moon":"M21 15Q15 17 10 12Q6 8 8 3A9.5 9.5 0 1 0 21 15Z",
    "sun.max":"M17 12A5 5 0 1 1 7 12A5 5 0 1 1 17 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6.3 6.3M17.7 17.7L20 20M4 20L6.3 17.7M17.7 6.3L20 4",
    photo:"M3 5H21V19H3ZM3 16L9 10L14 15L17 12L21 16M17 8A1 1 0 1 1 15 8A1 1 0 1 1 17 8",
    "note.text":"M4 3H20V21H4ZM4 8H20M8 12H16M8 16H14",
    "doc.on.doc":"M8 7H20V21H8ZM5 17H3V3H15V4",
    folder:"M2 6H9L11 8H22V20H2ZM2 11H22"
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
    const {frame:f,finish,image,notice}=result;
    frame=f;
    const scale=Math.min(3,devicePixelRatio);
    root.dataset.light=finish.style.light;
    surface.draw({...f,grade:{saturation:1,gain:1,offset:0,warmth:0}},view,finish,scale);
    ink(f,view,scale);
    preview.hidden=!result.photo;
    if(result.photo){
      if(preview.src!==images[result.photo])preview.src=images[result.photo];
      preview.alt=result.photo;place(preview,image);
    }
    const seen=new Set();
    for(const t of f.targets){
      if(t.role==="textbox"){
        place(field,t.box);
        if(field.value!==t.value)field.value=t.value;
        continue;
      }
      seen.add(t.id);
      let button=buttons.get(t.id);
      if(!button){
        button=document.createElement("button");button.type="button";button.dataset.id=t.id;
        button.onclick=()=>{paint(2,t.id);if(matchMedia("(pointer:fine)").matches)field.focus({preventScroll:true})};
        controls.append(button);buttons.set(t.id,button);
      }
      button.setAttribute("aria-label",t.label);
      button.setAttribute("aria-pressed",t.selected);
      place(button,t.box);
    }
    for(const [id,button] of buttons)if(!seen.has(id)){button.remove();buttons.delete(id)}
    const status=notice||f.targets.find(t=>t.selected&&t.id.startsWith("row"))?.label||"";
    if(live.value!==status)live.value=status;
  }
  field.oninput=e=>{if(!e.isComposing)paint(1,field.value)};
  field.oncompositionend=()=>paint(1,field.value);
  root.onkeydown=e=>{
    if(e.isComposing||!frame)return;
    const key=(e.metaKey||e.ctrlKey)&&/^[1-4]$/.test(e.key)?"⌘"+e.key:
      ({ArrowUp:"up",ArrowDown:"down",Escape:"escape",Enter:"enter",Tab:e.shiftKey?"backtab":"tab"})[e.key];
    if(!key||key==="backtab"||((key==="tab"||key==="enter")&&e.target!==field))return;
    // Let Tab reach the controls after the last group or in an empty search.
    if(key==="tab"){
      const row=frame.targets.find(t=>t.selected&&t.id.startsWith("row"));
      if(!row||row.label.endsWith(", Clipboard"))return;
    }
    e.preventDefault();paint(2,key);
  };
  let last=-Infinity,start;
  root.onwheel=e=>{
    if(Math.abs(e.deltaY)<2)return;
    e.preventDefault();
    if(e.timeStamp-last>70){paint(2,e.deltaY>0?"down":"up");last=e.timeStamp}
  };
  root.onpointerdown=e=>{if(e.pointerType==="touch"&&e.target.dataset.id?.startsWith("row"))start=e.clientY};
  root.onpointermove=e=>{
    if(start===undefined||Math.abs(e.clientY-start)<36)return;
    paint(2,e.clientY<start?"down":"up");start=e.clientY;
    root.setPointerCapture(e.pointerId);
  };
  root.onpointerup=root.onpointercancel=()=>{start=undefined};
  const observer=new ResizeObserver(schedule);observer.observe(host);
  contrast.addEventListener("change",schedule);
  photo.onload=()=>{if(!closed)surface.image(photo,()=>{ready=true;paint();if(matchMedia("(pointer:fine)").matches)field.focus({preventScroll:true})})};
  photo.src=images.Lift;
  return {get frame(){return frame},close(){
    closed=true;observer.disconnect();contrast.removeEventListener("change",schedule);
    cancelAnimationFrame(raf);surface.close();core.close();root.remove();
  }};
}
