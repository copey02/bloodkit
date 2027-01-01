function mountSolstice(host,options={}){
  const core=createSolstice(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("form");
  const canvas=document.createElement("canvas");
  root.className="glint";form.className="glint-inputs";canvas.className="glint-ink";
  canvas.setAttribute("aria-hidden","true");
  form.setAttribute("aria-label",options.label||"Date and time");
  const events=new AbortController(),nodes=new Map();
  const listen=(node,event,fn,extra)=>node.addEventListener(event,fn,{...extra,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion:reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency:reduce)");
  const contrast=matchMedia("(prefers-contrast:more)");
  const fine=matchMedia("(hover:hover) and (pointer:fine)");
  const blank={naturalWidth:1,naturalHeight:1};
  let settings={...options},image=blank,src,art=new Image(),view,current,active=null;
  let closed=false,settingFocus=false,raf=0,last=0,previous="";
  const svgNS="http://www.w3.org/2000/svg";
  const svg=document.createElementNS(svgNS,"svg"),filter=document.createElementNS(svgNS,"filter");
  const matrix=document.createElementNS(svgNS,"feColorMatrix");
  filter.id="glint-"+Math.random().toString(36).slice(2);
  filter.setAttribute("color-interpolation-filters","sRGB");
  matrix.setAttribute("type","matrix");filter.append(matrix);svg.append(filter);
  svg.setAttribute("aria-hidden","true");svg.setAttribute("width","0");svg.setAttribute("height","0");
  const live=document.createElement("div");
  live.className="solstice-live";live.setAttribute("role","status");live.setAttribute("aria-atomic","true");
  art.hidden=true;root.classList.add("solstice");root.append(svg,art,canvas,form,live);host.append(root);
  const ink=sidebarInk(canvas,{
    "chevron.up":"M4 16L12 8L20 16",
    "arrow.right":"M4 12H20M13 5L20 12L13 19",
    bolt:"M14.6 1L3.5 14H11L9 23L20.5 9.5H13Z",
    ...options.symbols
  });
  const surface=controlSurface(root,schedule,(renderer,error)=>{
    root.dataset.renderer=renderer;settings.onRenderer?.(renderer,error);
  },settings.renderer!=="canvas");
  function schedule(){
    if(!closed&&!raf)raf=requestAnimationFrame(paint);
  }
  function backdrop(url){
    if(src===url)return;
    src=url;
    function clear(){surface.image(null,()=>{image=blank;art.hidden=true})}
    if(!url){clear();return}
    const photo=new Image();
    photo.alt="";photo.draggable=false;photo.className="glint-photo";photo.crossOrigin="anonymous";
    photo.style.filter="url(#"+filter.id+")";
    photo.onload=()=>{
      if(closed||src!==url)return;
      surface.image(photo,()=>{
        if(closed||src!==url)return;
        art.replaceWith(photo);image=art=photo;
      });
    };
    photo.onerror=()=>{
      if(closed||src!==url)return;
      clear();settings.onImageError?.(url);
    };
    photo.src=url;
  }
  function resize(){
    if(closed)return;
    const width=root.clientWidth,height=root.clientHeight;
    if(!width||!height)return;
    const rtl=settings.rtl??(getComputedStyle(host).direction==="rtl");
    const raw=settings.hinge??{};
    const hinge=rtl&&raw.w?sidebarBox(raw,{width,rtl}):raw;
    const scale=settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16);
    const next={width,height,rtl,hinge,scale,touch:settings.touch??!fine.matches};
    if(active!==null)cancel();
    root.dir=rtl?"rtl":"ltr";
    view=next;schedule();
  }
  function focus(id){
    const el=nodes.get(id);
    if(!el||el.disabled||closed)return;
    settingFocus=true;el.focus({preventScroll:true});settingFocus=false;
  }
  function input(t){
    const el=document.createElement(t.role==="slider"?"input":"button");
    el.type=t.role==="slider"?"range":"button";
    el.dataset.id=t.id;el.dataset.kind=t.role;el.dataset.field=t.field;
    return el;
  }
  const grid=document.createElement("div");
  grid.setAttribute("role","grid");
  const rows=Array.from({length:7},()=>{
    const row=document.createElement("div");row.setAttribute("role","row");grid.append(row);return row;
  });
  function sync(f){
    const seen=new Set(),inside=root.contains(document.activeElement);
    const state=current.snapshot;
    let index=0,cols=0,used=0;
    settingFocus=true;
    const add=el=>{
      if(form.children[index]!==el)form.insertBefore(el,form.children[index]??null);
      index++;
    };
    for(const t of f.targets){
      let el=nodes.get(t.id);
      const cell=["day","month","hours","minutes"].includes(t.field);
      if(!el){
        el=input(t);nodes.set(t.id,el);
        if(cell){
          const wrap=document.createElement("div");wrap.setAttribute("role","gridcell");wrap.append(el);
        }
      }
      if(cell){
        if(!cols){
          add(grid);
          cols=t.field==="day"?t.option||7:3;
          const title=t.field==="hours"?"Hours":t.field==="minutes"?"Minutes":state.title;
          grid.setAttribute("aria-label",title);
          grid.setAttribute("aria-multiselectable",String(t.field==="day"&&state.draft.range));
        }
        const position=t.option?t.index%7:t.index;
        const r=Math.floor(position/cols),row=rows[r],wrap=el.parentElement;
        const i=position%cols;
        if(wrap.parentElement!==row||row.children[i]!==wrap)row.insertBefore(wrap,row.children[i]??null);
        wrap.setAttribute("aria-selected",String(t.selected));
        el.tabIndex=t.id===state.roving?0:-1;
        if(t.label.startsWith("Today."))el.setAttribute("aria-current","date");else el.removeAttribute("aria-current");
        used=Math.max(used,r+1);
      }else add(el);
      const b=sidebarBox(t.box,view);
      Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
      el.disabled=t.disabled;
      el.setAttribute("aria-label",t.label);
      if(t.role==="slider"){
        el.min=t.min;el.max=t.max;el.step=1;el.value=t.number;
        el.setAttribute("aria-valuetext",t.value);
        el.setAttribute("aria-orientation","vertical");
      }else if(t.role==="toggle"&&!cell)el.setAttribute("aria-pressed",String(t.selected));
      seen.add(t.id);
    }
    for(const [id,el] of nodes)if(!seen.has(id)){
      const wrap=el.parentElement;
      if(wrap?.getAttribute("role")==="gridcell")wrap.remove();else el.remove();
      nodes.delete(id);
    }
    if(!cols)grid.remove();
    rows.forEach((row,i)=>row.hidden=i>=used);
    settingFocus=false;
    if(inside&&!settings.blocked?.()&&active===null&&f.focus&&document.activeElement!==nodes.get(f.focus))focus(f.focus);
  }
  function paint(now){
    raf=0;
    if(closed||!view)return;
    const ms=last?Math.min(100,Math.max(0,now-last)):16;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame:f,finish,grade}=current;
    backdrop(settings.image);
    const values=glintMatrix(grade).join(" ");
    if(previous!==values){matrix.setAttribute("values",values);previous=values}
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    view.crop={x:0,y:0,width:view.width,height:view.height,image};
    surface.draw({...f,grade},view,finish,scale);
    ink(f,view,scale);sync(f);
    last=f.moving||active!==null?now:0;
    if(f.moving)schedule();
    settings.onFrame?.(current);
  }
  function send(kind,id="",x=0,y=0,now){
    const result=core.send(kind,id,x,y,now);
    schedule();
    if(result.message)live.textContent=result.message;
    if(result.action){
      const state=core.snapshot();
      if(result.action==="apply"){
        root.dispatchEvent(new CustomEvent("datechange",{detail:state.value,bubbles:true}));
        settings.onApply?.(state.value);
      }
      settings.onChange?.({...result,...state});
    }
    return result;
  }
  function point(e){
    const b=root.getBoundingClientRect();
    const x=(e.clientX-b.left)*view.width/b.width,y=(e.clientY-b.top)*view.height/b.height;
    return [view.rtl?view.width-x:x,y,e.timeStamp/1000];
  }
  function release(){
    const id=active;
    active=null;delete root.dataset.drag;
    if(id!==null&&root.hasPointerCapture(id))root.releasePointerCapture(id);
  }
  function cancel(){
    release();send("cancel");
  }
  function blocked(){return closed||!current||!!settings.blocked?.()}
  listen(form,"submit",e=>e.preventDefault());
  listen(root,"pointerdown",e=>{
    if(blocked()||e.button!==0||!e.isPrimary)return;
    if(active!==null){cancel();return}
    const el=e.target.closest("[data-id]");
    if(!el||el.disabled)return;
    e.preventDefault();focus(el.dataset.id);
    active=e.pointerId;root.setPointerCapture(active);root.dataset.drag=el.dataset.kind;
    send("down","",...point(e));
  });
  listen(root,"pointermove",e=>{
    if(blocked())return;
    if(active===e.pointerId)send("move","",...point(e));
    else if(active===null&&fine.matches&&e.pointerType==="mouse")send("hover","",...point(e));
  });
  listen(root,"pointerleave",()=>{if(active===null&&!closed)send("hover","",-1,-1)});
  listen(root,"pointerup",e=>{
    if(e.pointerId!==active)return;
    release();if(blocked())send("cancel");else send("up","",...point(e));
  });
  for(const name of ["pointercancel","lostpointercapture"])
    listen(root,name,e=>{if(active===e.pointerId)cancel()});
  // Pointer capture owns pointer commits. Native click/change handles
  // assistive technology and the browser's independent activation path.
  listen(form,"click",e=>{
    if(blocked()||e.detail){e.preventDefault();return}
    if(e.target.tagName==="BUTTON")send("press",e.target.dataset.id);
  });
  listen(form,"change",e=>{
    const el=e.target;
    if(blocked()||el.disabled||active!==null)return;
    if(el.type==="range")send("set",el.dataset.id,el.valueAsNumber);
  });
  listen(form,"focusin",e=>{if(!settingFocus&&!blocked())send("focus",e.target.dataset.id)});
  listen(form,"focusout",e=>{
    if(!settingFocus&&!closed&&!form.contains(e.relatedTarget))send("focus","");
  });
  const keys={ArrowLeft:"left",ArrowRight:"right",ArrowDown:"down",ArrowUp:"up",Home:"home",End:"end",
    PageUp:"pageup",PageDown:"pagedown",Enter:"enter"," ":"space",Escape:"escape"};
  listen(form,"keydown",e=>{
    if(blocked()||e.altKey)return;
    if(e.metaKey||e.ctrlKey){
      if(e.key==="Enter"){e.preventDefault();if(!e.repeat)send("key","apply")}
      return;
    }
    let key=keys[e.key];
    if(e.target.type==="range"&&/^[0-9]$/.test(e.key))key=e.key;
    if(e.key==="Tab"&&active!==null)cancel();
    if(!key)return;
    e.preventDefault();
    if(e.repeat&&(key==="space"||key==="enter"))return;
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(active!==null)cancel();
    // A burst of keys can move the Blood cursor several times before
    // the next paint transfers DOM focus. Only seed it after pointer use.
    if(!core.snapshot().focus)core.send("focus",e.target.dataset.id);
    send("key",key);
  });
  let previousWheel=0;
  listen(form,"wheel",e=>{
    if(blocked()||e.ctrlKey||e.target.type!=="range"||!e.deltaY||active!==null)return;
    e.preventDefault();
    if(previousWheel&&e.timeStamp-previousWheel<48)return;
    previousWheel=e.timeStamp;
    send("adjust",e.target.dataset.id,e.deltaY<0?1:-1);
  },{passive:false});
  listen(window,"blur",()=>{release();send("suspend")});
  listen(document,"visibilitychange",()=>{if(document.hidden){release();send("suspend")}else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,focus(id){send("focus",id);focus(id)},
    snapshot(){return core.snapshot()},
    configure(style={}){core.configure(style);schedule()},
    replace(model){core.replace(model);release();schedule()},
    update(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      release();surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
