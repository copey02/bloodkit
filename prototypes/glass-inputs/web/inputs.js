function mountQuill(host,options={}){
  const core=createQuill(options.model??null);
  try{if(options.style)core.configure(options.style)}catch(error){core.close();throw error}
  const root=document.createElement("div"),form=document.createElement("div");
  const canvas=document.createElement("canvas");
  root.className="quill";form.className="quill-inputs";canvas.className="quill-ink";
  canvas.setAttribute("aria-hidden","true");
  const live=document.createElement("span");
  live.className="quill-live";live.setAttribute("role","status");live.setAttribute("aria-atomic","true");
  if(!options.model){form.setAttribute("role","group");form.setAttribute("aria-label",options.label||"Field notes")}
  const events=new AbortController(),nodes=new Map();
  const listen=(node,event,fn,extra)=>node.addEventListener(event,fn,{...extra,signal:events.signal});
  const reduced=matchMedia("(prefers-reduced-motion:reduce)");
  const opaque=matchMedia("(prefers-reduced-transparency:reduce)");
  const contrast=matchMedia("(prefers-contrast:more)");
  const fine=matchMedia("(hover:hover) and (pointer:fine)");
  const blank={naturalWidth:1,naturalHeight:1};
  let settings={...options},image=blank,src,art=new Image(),view,current;
  let closed=false,settingFocus=false,raf=0,last=0;
  const neutral="data:image/svg+xml,"+encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"><rect width="2" height="2" fill="#101722"/></svg>');
  art.hidden=true;root.append(art,canvas,form,live);host.append(root);
  const ink=sidebarInk(canvas,{
    magnifyingglass:"M17.3 10A7.3 7.3 0 1 1 2.7 10A7.3 7.3 0 1 1 17.3 10M15.5 15.4L21.5 21.4",
    "text.alignleft":"M3 5H21M3 10H15M3 15H21M3 20H11",
    plus:"M4 12H20M12 4V20",
    ellipsis:"M4 12h.65M12 12h.65M20 12h.65",
    return:"M5 14H17Q21 14 21 10V4M10 8L4 14L10 20",
    "chevron.up":"M4 16L12 8L20 16",
    checkmark:"M3.8 12.1L9.7 18.2L20.7 5.3",
    ...options.symbols
  });
  const surface=quillSurface(root,schedule,(renderer,error)=>{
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
    photo.alt="";photo.draggable=false;photo.className="quill-photo";photo.crossOrigin="anonymous";
    photo.hidden=url===neutral;
    photo.onload=()=>{
      if(closed||src!==url)return;
      surface.image(photo,()=>{
        if(closed||src!==url)return;
        if(photo.naturalHeight>photo.naturalWidth)photo.style.objectPosition="center top";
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
    const width=root.clientWidth,viewport=window.visualViewport;
    const visible=viewport&&settings.fitKeyboard&&viewport.scale===1?
      viewport.offsetTop+viewport.height-root.getBoundingClientRect().top:root.clientHeight;
    const height=Math.min(root.clientHeight,Math.max(146,visible));
    if(!width||!height){
      view=null;last=0;return;
    }
    const rtl=settings.rtl??(getComputedStyle(host).direction==="rtl");
    const raw=settings.hinge??{};
    const hinge=rtl&&raw.w?sidebarBox(raw,{width,rtl}):raw;
    const scale=settings.scale??Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/16);
    const next={width,height,canvasHeight:root.clientHeight,rtl,hinge,scale,touch:settings.touch??!fine.matches};
    root.dir=rtl?"rtl":"ltr";
    view=next;schedule();
  }
  const uid="quill-"+Math.random().toString(36).slice(2);
  const list=document.createElement("div");
  list.id=uid+"-list";list.setAttribute("role","listbox");list.setAttribute("aria-label","Matching notes");
  const marked=new WeakSet();
  function position(el,b,origin){
    Object.assign(el.style,{left:b.x-(origin?.x||0)+"px",top:b.y-(origin?.y||0)+"px",width:b.w+"px",height:b.h+"px"});
  }
  function control(item){
    const {kind,id}=item;
    const result=id.startsWith("result:");
    const el=document.createElement(kind?(kind==="area"?"textarea":"input"):result?"div":"button");
    el.id=uid+"-"+id;el.dataset.id=id;el.dataset.kind=kind||"button";
    let wrap=el,description;
    if(kind){
      wrap=document.createElement("label");
      description=document.createElement("span");
      description.className="quill-live";description.id=el.id+"-help";
      if(kind!=="area")el.type=kind==="search"?"search":"text";
      el.enterKeyHint=kind==="search"?"search":kind==="field"?(id==="title"?"next":"done"):"enter";
      el.autocomplete="off";
      if(kind==="tokens")el.spellcheck=false;
      if(kind==="search"&&!options.model){
        el.setAttribute("role","combobox");el.setAttribute("aria-autocomplete","list");
        el.setAttribute("aria-controls",list.id);el.setAttribute("aria-expanded","true");
      }
      wrap.append(el,description);
    }else if(result)el.setAttribute("role","option");
    else el.type="button";
    return {el,wrap,description,kind};
  }
  function sync(f){
    // Updating a focused input in place preserves selection, scroll and IME state.
    const desired=new Map([...f.fields,...f.targets].map(x=>[x.id,x]));
    settingFocus=true;
    for(const [id,v] of nodes)if(!desired.has(id)||desired.get(id).kind!==v.kind){
      v.wrap.remove();nodes.delete(id);
    }
    const ordered=[],results=[];
    const titleButtons=["search:open","input:open","style"];
    for(const item of desired.values()){
      const {id,kind,label}=item;
      if(!nodes.has(id))nodes.set(id,control(item));
      const {el,wrap,description}=nodes.get(id);
      el.setAttribute("aria-label",label);
      const box=sidebarBox(item.box,view);
      if(kind){
        const hit=sidebarBox(item.hit,view);
        position(wrap,hit);position(el,box,hit);
        el.style.fontSize=item.size+"px";
        if(!marked.has(el)&&el.value!==item.text)el.value=item.text;
        if(el.placeholder!==item.hint)el.placeholder=item.hint;
        el.required=item.required&&kind!=="tokens";
        el.setAttribute("aria-required",String(item.required));
        el.setAttribute("aria-invalid",String(!!item.issue));
        const hint=kind==="tokens"?"Enter or comma adds a tag. Use arrows to select tags and Backspace to remove.":"";
        const help=item.issue||hint;
        if(description.textContent!==help)description.textContent=help;
        if(help)el.setAttribute("aria-describedby",description.id);else el.removeAttribute("aria-describedby");
        if(f.active&&kind==="search")el.setAttribute("aria-activedescendant",uid+"-"+f.active);
        else el.removeAttribute("aria-activedescendant");
      }else{
        position(el,box);
        if(id.startsWith("result:")){
          el.setAttribute("aria-selected",String(item.selected));results.push(el);continue;
        }
        el.title=label;
        if(id.includes(":remove:"))el.setAttribute("aria-pressed",String(item.selected));
      }
      ordered.push(wrap);
    }
    function place(parent,children){
      children.forEach((node,i)=>{
        if(parent.children[i]!==node)parent.insertBefore(node,parent.children[i]||null);
      });
    }
    // The search field and the header buttons come before the rest of the form.
    const rank=n=>n.firstElementChild?.dataset.kind==="search"?0:titleButtons.includes(n.dataset.id)?1:2;
    ordered.sort((a,b)=>rank(a)-rank(b));
    if(f.fields.some(t=>t.kind==="search")&&!options.model){
      ordered.push(list);place(list,results);
    }else list.remove();
    place(form,ordered);settingFocus=false;
    if(f.message)live.textContent=f.message;
  }
  function paint(now){
    raf=0;
    if(closed||!view||document.hidden){last=0;return}
    const ms=last?Math.max(0,now-last):16;
    core.view({...view,opaque:image===blank||!!settings.opaque||opaque.matches||contrast.matches});
    current=core.frame(ms,!!settings.reduced||reduced.matches);
    const {frame:f,finish,file}=current;
    backdrop(settings.image||settings.images?.[file]||neutral);
    const scale=Math.max(1,Math.min(3,window.devicePixelRatio||1));
    view.crop={x:0,y:0,width:root.clientWidth,height:root.clientHeight,image};
    surface.draw(f,view,finish,scale);
    canvas.style.height=view.height+"px";
    ink(f,view,scale);sync(f);
    last=f.moving?now:0;
    if(f.moving)schedule();
    settings.onFrame?.(current);
  }
  function flush(){
    cancelAnimationFrame(raf);paint(performance.now());
  }
  function focus(id){
    if(closed||settings.blocked?.())return;
    const el=nodes.get(id)?.el;
    if(el)el.focus({preventScroll:true});
    else if(id==="-"&&form.contains(document.activeElement))document.activeElement.blur();
  }
  function send(kind,id="input",text=""){
    const result=core.send(kind,id,text);
    if(result.focus){
      // Mobile browsers only present the keyboard within the opening gesture.
      flush();focus(result.action==="close"&&options.model?"input:open":result.focus);
    }else if(kind==="edit"||kind==="paste"||kind==="key")flush();
    else schedule();
    if(result.handled)settings.onChange?.(result);
    return result;
  }
  function edit(el){
    if(!closed&&!marked.has(el))send("edit",el.dataset.id,el.value);
  }
  listen(form,"compositionstart",e=>marked.add(e.target));
  listen(form,"compositionend",e=>{marked.delete(e.target);edit(e.target)});
  listen(form,"input",e=>{if(!e.isComposing)edit(e.target)});
  listen(form,"paste",e=>{
    const el=e.target;
    if(el.dataset.kind!=="tokens"||marked.has(el)||!e.clipboardData)return;
    const value=e.clipboardData.getData("text/plain");
    if(!/[,;\r\n\t，]/.test(value))return;
    e.preventDefault();
    // A single-line browser editor would discard line separators on paste.
    send("paste",el.dataset.id,el.value.slice(0,el.selectionStart)+value+el.value.slice(el.selectionEnd));
  });
  listen(form,"mousedown",e=>{
    if(e.target.dataset.kind==="button"&&e.button===0)e.preventDefault();
  });
  listen(form,"click",e=>{
    if(!settings.blocked?.()&&e.target.dataset.kind==="button")send("press",e.target.dataset.id);
  });
  listen(form,"focusin",e=>{
    if(!settingFocus&&!settings.blocked?.())send("focus",e.target.dataset.id);
  });
  listen(form,"focusout",e=>{
    if(!settingFocus&&!closed)send("blur",e.target.dataset.id);
  });
  const keys={ArrowLeft:"left",ArrowRight:"right",ArrowDown:"down",ArrowUp:"up",
    Home:"home",End:"end",Backspace:"backspace",Delete:"delete",Enter:"enter",Escape:"escape"};
  listen(form,"keydown",e=>{
    if(e.isComposing||marked.has(e.target)||e.keyCode===229||e.altKey||e.shiftKey||settings.blocked?.())return;
    let key=keys[e.key];
    if(e.ctrlKey||e.metaKey)key=key==="enter"&&!options.model?"save":null;
    if(!key||e.target.dataset.kind==="button"&&key!=="escape")return;
    if(e.repeat&&e.target.dataset.kind==="tokens"&&!e.target.value&&(key==="delete"||key==="backspace")){
      e.preventDefault();return;
    }
    if(view.rtl&&(key==="left"||key==="right"))key=key==="left"?"right":"left";
    if(send("key",e.target.dataset.id,key).handled)e.preventDefault();
  });
  listen(document,"visibilitychange",()=>{if(document.hidden)last=0;else resize()});
  for(const query of [reduced,opaque,contrast,fine])listen(query,"change",resize);
  listen(window,"resize",resize);
  if(window.visualViewport&&settings.fitKeyboard){
    listen(window.visualViewport,"resize",resize);listen(window.visualViewport,"scroll",resize);
  }
  const observer=new ResizeObserver(resize);observer.observe(root);resize();
  return {
    root,get state(){return current},send,
    focus(id="input"){
      flush();
      if(!nodes.has(id)&&nodes.has(id+":open"))send("press",id+":open");
      else focus(id);
    },
    update(model){core.update(model);schedule()},
    configure(style={}){core.configure(style);schedule()},
    viewport(next){settings={...settings,...next};resize()},
    close(){
      if(closed)return;
      closed=true;events.abort();observer.disconnect();cancelAnimationFrame(raf);
      surface.close();nodes.clear();root.remove();core.close();
    }
  };
}
