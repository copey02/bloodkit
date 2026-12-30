// DOM host for a Blood menu. Navigation, filtering, checked state, layout and grouping live in Wasm.
function commandPanel(api, host) {
  const get = name => document.getElementById("cmd-"+name);
  const panel=get("panel"), veil=get("veil"), top=get("top"), form=get("form"), input=get("input");
  const list=get("list"), empty=get("empty"), footer=get("bottom"), run=get("execute");
  const clear=get("clear"), back=get("back"), close=get("dismiss"), title=get("label"), details=get("source");
  const rows=node("div",undefined,"cm-rows"), style={...api.defaults};
  const instances=new Map();
  let v=null, root="", trigger, at, layout, sheet, motion, composition=false, until=0;
  let returnTo, dragged, dragStart, generation=0, isSearch, focusSource;
  const resting=()=>!v;
  const coarseInput=()=>coarse.matches || demo.clientWidth<=560;
  const position=(el,x,y,w,h)=>Object.assign(el.style,{left:x+"px",top:y+"px",width:w+"px",height:h+"px"});
  for(const e of panel.querySelectorAll("[data-cmd]"))e.replaceChildren(menuIcon(e.dataset.cmd,19));
  list.append(rows);
  details.querySelector("img").src=art.src;
  function keycap(key) {return node("kbd",key)}
  function drawSurface(rect) {
    const textured=!!gpu && chat.hidden && !sheet && !opaque.matches && !contrast.matches &&
      rect.top + rect.height <= formRect().top + 1;
    const clearFace={x:0,y:0,w:0,h:0};
    const drawn=textured && gpu.draw({face:clearFace,face_radius:0,radius:layout.radius,top:{h:0}},rect,art.getBoundingClientRect(),
        style,dark,[0,0,0,0],false,true,false,get("glass"));
    panel.toggleAttribute("data-texture",!!drawn);
  }
  function formRect(){return $("composer").getBoundingClientRect()}
  function positionPanel() {
    if (!v) return;
    const bounds=demo.getBoundingClientRect(), touch=coarseInput();
    sheet=touch && (demo.clientWidth<=560 || coarse.matches);
    const safe= Math.min(bounds.height*.25, sheet?114:70);
    const bottom=sheet?10:12, pad=sheet?10:14;
    const area={x:pad,y:safe,w:bounds.width-2*pad,h:bounds.height-safe-bottom};
    const owner=trigger.getBoundingClientRect();
    const anchor=root==="context" ? {x:at.x*bounds.width,y:at.y*bounds.height,w:0,h:0}
      : {x:owner.left-bounds.left,y:formRect().top-bounds.top,w:owner.width,h:owner.height};
    if(!sheet && !host.tuner.hidden && area.w>560)area.w-=host.tuner.offsetWidth+22;
    layout=api.layout({area,anchor,context:root==="context",palette:root==="palette",touch,sheet,line:touch?22:18,width:0},style);
    const f=layout, p=f.panel;
    panel.toggleAttribute("data-sheet",sheet);
    panel.dataset.kind=root;
    panel.style.setProperty("--gutter",f.inset+"px");
    panel.style.setProperty("--curve",f.radius+"px");
    panel.style.setProperty("--item-curve",Math.min(f.row/2,Math.max(5,f.radius-f.inset))+"px");
    panel.style.setProperty("--alpha",opaque.matches||contrast.matches?1:style.tint);
    panel.style.setProperty("--blur",style.blur+"px");
    panel.style.setProperty("--sat",style.saturation);
    panel.style.transformOrigin=f.origin_x+"px "+f.origin_y+"px";
    veil.hidden=!(sheet || root==="palette");
    position(panel,p.x,p.y,p.w,p.h);
    panel.setAttribute("aria-modal",String(!veil.hidden));
    top.style.height=f.header+"px";
    top.hidden=!f.header;
    footer.hidden=!f.footer;
    footer.style.height=f.footer+"px";
    close.hidden=!sheet && (!isSearch || input.value!=="");
    close.setAttribute("aria-label",!sheet && v.back?"Go back (Escape)":"Close menu");
    const hint=sheet?"touch":"esc";
    if(close.dataset.hint!==hint) {
      close.replaceChildren(sheet?menuIcon("close",18):keycap("esc"));
      close.dataset.hint=hint;
    }
    position(list,0,f.list.y,f.list.w,f.list.h);
    empty.style.top=f.list.y+"px";empty.style.height=f.list.h+"px";
    rows.style.height=f.content+"px";
    for(const {el,head,index} of instances.values()) {
      const y=f.positions[index];
      if(head) {
        head.style.top=(head.classList.contains("cm-divider")?y:y-f.heading)+"px";
        if(!head.classList.contains("cm-divider")) head.style.height=f.heading+"px";
      }
      position(el,f.inset,y,p.w-2*f.inset,f.row);
    }
    drawSurface({left:bounds.left+p.x,top:bounds.top+p.y,width:p.w,height:p.h});
  }
  function light(reveal) {
    let active=null;
    for(const [id,{el}] of instances){
      el.toggleAttribute("data-lit",id===v.active);
      if(id===v.active)active=el;
    }
    const target=isSearch?input:list;
    if(active) target.setAttribute("aria-activedescendant",active.id);
    else target.removeAttribute("aria-activedescendant");
    if(reveal && active) {
      const offset=active.offsetTop, bottom=offset+active.offsetHeight;
      if(offset<list.scrollTop)list.scrollTop=Math.max(0,offset-layout.inset);
      if(bottom>list.scrollTop+list.clientHeight)list.scrollTop=bottom-list.clientHeight+layout.inset;
    }
    const selected=v.rows.find(r=>r.id===v.active);
    run.disabled=!selected;
    run.firstElementChild.textContent=selected?.child?"Open":v.id==="models"||v.id==="effort"?"Select":"Run";
  }
  function paintRows(reset) {
    generation++;
    isSearch=!!v.placeholder;
    panel.setAttribute("aria-label",v.title);
    list.setAttribute("aria-label",v.title);
    list.setAttribute("role",isSearch?"listbox":"menu");
    list.removeAttribute("aria-activedescendant");
    input.removeAttribute("aria-activedescendant");
    input.placeholder=v.placeholder;
    input.setAttribute("aria-label",v.placeholder.replace("…","")||v.title);
    if(input.value!==v.query)input.value=v.query;
    form.hidden=!isSearch;
    clear.hidden=!v.query;
    back.hidden=!v.back;
    title.hidden=isSearch || (!v.back && root==="context");
    title.textContent=v.title;
    details.hidden=v.back || root!=="context";
    const nodes=document.createDocumentFragment();
    instances.clear();
    let group="";
    v.rows.forEach((r,index)=>{
      let head=null;
      if(r.group && group!==r.group){
        const divider=r.group==="-";
        head=node("div",divider?"":r.group,divider?"cm-divider":"cm-heading");
        head.setAttribute("aria-hidden","true");
        nodes.append(head);
      }
      group=r.group;
      const el=button(r.label,()=>send("pick",r.id,"press"),"cm-option");
      el.dataset.id=r.id; el.id="cmd-"+generation+"-row-"+index;
      el.tabIndex=-1; el.disabled=r.disabled;
      el.setAttribute("role",isSearch?"option":v.id==="effort"?"menuitemradio":"menuitem");
      if(isSearch)el.setAttribute("aria-selected",String(r.checked));
      if(v.id==="effort")el.setAttribute("aria-checked",String(r.checked));
      if(r.child)el.setAttribute("aria-label",r.label+" · "+(r.detail?r.detail+" · ":"")+"Submenu");
      if(r.symbol)el.append(menuIcon(r.symbol, v.id==="models"?19:17));
      el.append(node("span",r.label,"cm-text"));
      const hint=node("span",undefined,"cm-hint");
      if(r.detail) hint.textContent=r.detail;
      else if(r.keys && !coarseInput()) {
        if(r.keys==="Space")hint.append(keycap("Space"));
        else for(const key of r.keys)hint.append(keycap(key==="⌘"&&!host.apple?"Ctrl":key));
      }
      if(hint.childNodes.length)el.append(hint);
      if(r.checked)el.append(menuIcon("check",17));
      else if(r.child)el.append(menuIcon("right",14));
      instances.set(r.id,{el,head,index});
      nodes.append(el);
    });
    rows.replaceChildren(nodes);
    if(reset)list.scrollTop=0;
    empty.hidden=v.rows.length!==0;
    get("count").textContent=v.rows.length===1?"1 result":v.rows.length+" results";
    positionPanel();light(true);
  }
  function focus() {
    if(!v)return;
    const target=isSearch&&(!coarseInput()||focusSource==="keyboard")?input:list;
    target.focus({preventScroll:true});
    if(target===input)input.setSelectionRange(input.value.length,input.value.length);
  }
  function animate(enter,source) {
    motion?.cancel();motion=null;
    if (source==="keyboard"||source==="switch"||reduce.matches||!style.duration)return;
    const rest={transform:"none",opacity:1};
    const start={transform:sheet?"translateY(24px)":"scale(.964)",opacity:0};
    motion=panel.animate(enter?[start,rest]:[rest,start],{
      duration:style.duration*(enter?1:.7)/Number(get("speed").value),easing:"cubic-bezier(.23,1,.32,1)",fill:enter?"none":"forwards"
    });
  }
  function dismiss(source,restore=true) {
    if(!v) return;
    v=null;
    dragged=dragStart=null;
    trigger.setAttribute("aria-expanded","false");
    veil.hidden=true;
    panel.inert=true;
    animate(false,source);
    if(motion)motion.onfinish=()=>{if(!v)panel.hidden=true};
    else panel.hidden=true;
    if(restore && returnTo?.isConnected)returnTo.focus({preventScroll:true});
  }
  function send(kind,value="",source="keyboard") {
    if(!v)return;
    const prev=v;
    const result=api.event(kind,value);
    if(!result.view.id) {
      dismiss(source,source!=="outside" && source!=="switch");
      if(result.picked)host.invoke(result);
      return;
    }
    v=result.view;
    const changed=prev.id!==v.id;
    if(changed||prev.query!==v.query) {
      paintRows(true);
      if(changed)focus();
    } else light(source!=="hover");
  }
  function present(id,el,source,point) {
    if(v)dismiss("switch",false);
    root=id;trigger=el;focusSource=source;
    at=point||{x:.52,y:.4};
    returnTo=id==="palette"&&source==="keyboard"&&document.activeElement!==document.body
      ? document.activeElement:trigger;
    v=api.present(id,id==="palette"||source==="keyboard",host.options()).view;
    if (!v.id){v=null;return}
    trigger.setAttribute("aria-expanded","true");
    panel.hidden=false;panel.inert=false;panel.style.transform="";
    composition=false;until=0;
    paintRows(true); animate(true,source);
    if(source!=="switch" || document.activeElement!==document.body)focus();
  }
  return install();

  function install() {
    const target=e=>e.target.closest(".cm-option:not(:disabled)");
    list.addEventListener("pointermove",e=>{
      if (!v || e.pointerType!=="mouse" || !e.movementX&&!e.movementY) return;
      const id=target(e)?.dataset.id||"";
      if(id!==v.active)send("hover",id,"hover");
    });
    list.addEventListener("pointerdown",e=>{
      if(e.pointerType==="mouse")e.preventDefault();
    });
    list.addEventListener("pointerleave",e=>{
      if(v&&e.pointerType==="mouse"&&target(e)===null&&!isSearch)send("hover","","hover");
    });
    panel.addEventListener("keydown",e=>{
      if (!v||composition||e.isComposing||e.keyCode===229||performance.now()<until)return;
      if(e.metaKey || e.altKey || e.ctrlKey)return;
      const k=e.key;
      const editing=e.target===input;
      let command={ArrowUp:"up",ArrowDown:"down",Escape:"escape"}[k];
      if(!editing || input.value==="") {
        if(k==="ArrowRight")command="forward";
        if(k==="ArrowLeft"&&v.back)command="back";
        if(k==="Backspace"&&v.back)command="back";
      }
      if(!editing) {
        if(k==="Home")command="home";
        if(k==="End")command="end";
      }
      if((editing||e.target===list)&&k==="Enter")command="accept";
      if(!editing && e.target===list && k===" ")command=v.id==="context"?"preview":"accept";
      if(e.target===list && k.length===1 && !isSearch && !command){
        e.preventDefault();e.stopPropagation();send("type",k);return;
      }
      if(k==="Tab" && !veil.hidden) {
        const choices=[...panel.querySelectorAll("input,button:not(:disabled),#cmd-list")].filter(el=>
          el.getClientRects().length && !el.classList.contains("cm-option") && (el!==list||!isSearch));
        const count=choices.length;
        if(count)choices[(choices.indexOf(document.activeElement)+(e.shiftKey?-1:1)+count)%count].focus({preventScroll:true});
        e.stopPropagation();e.preventDefault();return;
      }
      if(!command)return;
      e.preventDefault();e.stopPropagation();
      if(command==="preview")send("pick","preview");
      else send(command);
    });
    form.addEventListener("submit",e=>{
      e.preventDefault();if (!composition&&performance.now()>=until)send("accept");
    });
    input.oncompositionstart=()=>{composition=true};
    input.oncompositionend=()=>{
      composition=false;until=performance.now()+5;
      send("query",input.value);
    };
    input.oninput=e=>{if(!e.isComposing&&!composition)send("query",input.value)};
    clear.onpointerdown=e=>e.preventDefault();
    clear.onclick=()=>{send("query","");input.focus({preventScroll:true})};
    close.onclick=e=>send(sheet?"dismiss":"escape","",e.detail?"press":"keyboard");
    back.onclick=()=>send("back","","press");
    run.onclick=()=>send("accept","","press");
    // Only the sheet header claims vertical drags. Native scrolling owns the results.
    top.addEventListener("pointerdown",e=>{
      if(!sheet||e.target.closest("button,input"))return;
      motion?.cancel();
      dragStart={y:e.clientY,at:performance.now()};
      top.setPointerCapture(e.pointerId);
    });
    top.addEventListener("pointermove",e=>{
      if(!dragStart)return;
      dragged=Math.max(0,e.clientY-dragStart.y);
      panel.style.transform="translateY("+dragged+"px)";
    });
    const finishDrag=e=>{
      if(!dragStart)return;
      const dy=dragged||0;
      const velocity=dy/Math.max(1,performance.now()-dragStart.at);
      dragStart=dragged=null;panel.style.transform="";
      if(e.type==="pointerup" && (dy>86 || dy>24&&velocity>.6))send("dismiss","","keyboard");
      else if(!reduce.matches)panel.animate([{transform:"translateY("+dy+"px)"},{transform:"none"}],{duration:180,easing:"cubic-bezier(.23,1,.32,1)"});
    };
    top.addEventListener("pointerup",finishDrag);
    top.addEventListener("pointercancel",finishDrag);
    return {present,send,layout:positionPanel,get view(){return v},get root(){return root},
      get trigger(){return trigger},style,get showing(){return !resting()}};
  }
}
