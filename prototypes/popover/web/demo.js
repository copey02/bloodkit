Object.assign(icons,{
  bookmark:'<path d="M5.5 5a2.5 2.5 0 0 1 2.5-2.5h8A2.5 2.5 0 0 1 18.5 5v16L12 16.4 5.5 21Z"/>',
  close:'<path d="m5.5 5.5 13 13m0-13-13 13" stroke-width="2.35"/>',
  list:'<path d="M8.5 5.5h12m-12 6.5h12m-12 6.5h12"/><path d="M3.5 5.5h.01M3.5 12h.01M3.5 18.5h.01" stroke-width="3"/>',
  arrow:'<path d="M3 12h17m-7-7 7 7-7 7" stroke-width="2.2"/>',
  replay:'<path d="M3.5 10a8.7 8.7 0 1 1 1.8 8M3.5 4v6h6" stroke-width="2.15"/>',
  tick:'<path d="m4 12 5 5L20 6" stroke-width="2.5"/>',
  hill:'<path d="m2 19 7-14 5 9 3-5 5 10Zm5-10 3 2 2-1"/>',
  light:'<path d="M6 21h12M8 21l1.2-10h5.6L16 21M7 11h10M9 11V6h6v5M7 6l5-4 5 4M5 8H2m20 0h-3M9 15h6"/>',
  sail:'<path d="M11 3 4 14h7V3Zm3 4 5 7h-5ZM2 17h20l-3 4H5Z"/>'
});
const $=id=>document.getElementById(id);
const demo=$("demo"), stage=$("stage"), card=$("card"), panel=$("panel"), art=$("art"), initialPhoto=art.src;
const safe=$("safe");
const picker=document.querySelector(".proto-picker"),highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
const model=panelEngine(bytes)();
const defaults={mode:0,side:0,...model.preset(0),liquid:.8,refraction:.92,width:300,drawerWidth:436,radius:29,arrow:12,inset:12,accent:0x286DBF};
const ranges=[
  ["tint","Tint",0,1,.01,"%"],["blur","Blur",0,28,.5," pt"],
  ["refraction","Refraction",0,1,.01,"%"],["liquid","Liquid",0,1,.01,"%"],
  ["width","Popover width",240,500,1," pt"],["drawerWidth","Drawer width",240,600,1," pt"],
  ["radius","Corners",0,48,1," pt"],
  ["arrow","Pointer",0,22,1," pt"],["inset","Inset",0,36,1," pt"]
];
let style={...defaults}, dark=matchMedia("(prefers-color-scheme: dark)").matches;
let renderer,ready=false,photoURL="",revision=0,noticeTimer,replay=0,focusAfter=false;
const grip=$("grip"),closeButton=$("close"),next=$("next"),details=$("details"),save=$("save");
const places=["hill","light","sail"].map((icon,i)=>{
  const data=model.stop(i),pin=document.createElement("button"),row=document.createElement("button");
  pin.className="pin";
  pin.type=row.type="button";
  pin.setAttribute("aria-label",data.title);
  pin.setAttribute("aria-haspopup","dialog");
  pin.setAttribute("aria-controls","card");
  pin.title=data.title;
  $("pins").append(pin);
  row.className="stop";
  row.setAttribute("aria-label",data.title+", "+data.distance);
  const name=document.createElement("span"),distance=document.createElement("span"),check=symbol("tick",16);
  name.textContent=data.title; distance.textContent=data.distance;
  distance.className="distance"; check.classList.add("check");
  row.append(symbol(icon,19),name,check,distance);
  $("stops").append(row);
  row.onclick=pin.onclick=e=>{
    const f=control.frame;
    if (e.currentTarget===pin && f?.detent && f.active===i) { dismiss(); return }
    replay=0;
    model.pick(i);
    focusAfter=e.detail===0 || e.currentTarget===row;
    control.update();
  };
  return {...data,pin,row};
});
function box(el,r,alpha=1,mirror=0) {
  el.hidden=!r.w||!r.h||alpha<=0;
  if (el.hidden) return;
  const x=mirror?mirror-r.x-r.w:r.x;
  Object.assign(el.style,{left:x+"px",top:r.y+"px",width:r.w+"px",height:r.h+"px",opacity:alpha});
}
function overlaps(a,b) {
  return a.x<b.x+b.w && b.x<a.x+a.w && a.y<b.y+b.h && b.y<a.y+a.h;
}
function content(f) {
  const active=places[f.active],saved=!!(f.saved&(1<<f.active)),open=!!f.detent;
  const rtl=getComputedStyle(stage).direction==="rtl",width=rtl?f.body.w:0;
  card.dir=rtl?"rtl":"ltr";
  card.inert=!open;
  card.style.setProperty("--type",f.scale);
  card.style.setProperty("--center",(rtl?f.handle.w-f.body.w/2:f.body.w/2)+"px");
  card.dataset.detent=["closed","peek","medium","full"][f.detent];
  card.dataset.side=["none","bottom","top","right","left"][f.side];
  card.toggleAttribute("data-drawer",f.drawer);
  card.toggleAttribute("data-narrow",f.body.w<265*f.scale);
  for (const [i,{pin,row}] of places.entries()) {
    const current=i===f.active;
    box(pin,f.pins[i]);
    pin.setAttribute("aria-expanded",String(open&&current));
    pin.hidden ||= (open && f.opacity>.5 && overlaps(f.pins[i],f.body));
    if (current) row.setAttribute("aria-current","location"); else row.removeAttribute("aria-current");
    row.style.height=f.rows.h+"px";
    row.hidden=f.rowAlpha[i]<=0;
    row.style.opacity=f.rowAlpha[i];
    row.inert=f.rowAlpha[i]<.95;
  }
  if (card.hidden) return;
  if ($("title").textContent!==active.title) {
    $("title").textContent=active.title;
    $("caption").textContent=active.caption;
    $("live").textContent=active.title+", "+active.caption;
  }
  box($("heading"),f.heading,1,width);
  box(grip,f.handle,f.progress,width);
  grip.setAttribute("aria-label",["Resize drawer","Expand drawer","Show all stops","Collapse drawer"][f.detent]);
  box(save,f.save,1,width);
  save.setAttribute("aria-pressed",String(saved));
  save.title=saved?"Remove bookmark":"Save stop";
  box(closeButton,f.close,1,width);
  box(details,f.details,f.buttons,width);
  box(next,f.next,f.buttons,width);
  details.setAttribute("aria-expanded",String(f.detent===3));
  const text=f.detent===3?"Less":"Stops";
  if (details.lastElementChild.textContent!==text) details.lastElementChild.textContent=text;
  const list=$("stops");
  list.toggleAttribute("data-horizontal",f.horizontal);
  const count=f.rowAlpha.filter(a=>a>0).length;
  const rows=f.horizontal?{...f.rows,w:f.rows.w*3}:{...f.rows,h:f.rows.h*count};
  box(list,rows,1,width);
  details.inert=next.inert=f.buttons<.95;
  if (focusAfter && open) { focusAfter=false; card.focus({preventScroll:true}) }
}
function backdrop() {
  const {left,top,width,height}=demo.getBoundingClientRect();
  return {left,top,width,height,image:art};
}
const control=mountPanel(stage,card,model,{
  handle:grip,renderer:()=>ready?renderer:null,dark:()=>dark,backdrop,fallback,content,
  speed:()=>Number($("speed").value),
  compact:()=>safe.clientWidth<600 || (!embedded && matchMedia("(pointer:coarse)").matches && safe.clientHeight<560),
  measure(v,view,dx,dy,ms) {
    const [u,top,du,dv]=photoCrop(view);
    v.scale=parseFloat(getComputedStyle(document.documentElement).fontSize)/16;
    return model.guide(v,{left:-u/du-dx,top:-top/dv-dy,width:1/du,height:1/dv},ms);
  },
  settled(f) {
    if (replay && !f.detent) {
      model.show(replay); replay=0; control.update();
    }
  }
});
function dismiss() {
  replay=0;
  const pin=places[control.frame?.active??1].pin;
  const restore=card.contains(document.activeElement);
  model.show(0); control.update();
  if (restore) { pin.hidden=false; pin.focus({preventScroll:true}) }
}
function present(mode) {
  replay=0; style.mode=mode;
  if (!control.frame?.detent || (mode===1 && control.frame.detent===1)) model.show(2);
  try {
    const url=new URL(location.href);
    url.searchParams.set("v",mode+1);
    history.replaceState(null,"",url);
  } catch { /* An embedded sandbox may lack a writable URL. */ }
  sync();
}
function replayOpening() {
  const f=control.frame;
  if (!f?.detent) { replay=0; model.show(2) }
  else { replay=f.detent; model.show(0) }
  control.update();
}
function resize() {
  if (!embedded) demo.style.height=innerHeight+"px";
  demo.toggleAttribute("data-short",safe.clientHeight<418);
  const beside=!panel.hidden && safe.clientWidth>=640;
  demo.toggleAttribute("data-side",beside);
  stage.style.bottom=(!panel.hidden&&!beside?panel.offsetHeight+18:0)+"px";
  const selected=tabs[style.mode];
  highlight.style.width=selected.offsetWidth+"px";
  highlight.style.transform="translateX("+selected.offsetLeft+"px)";
  control.update();
}
function setDark(value) {
  dark=value;demo.toggleAttribute("data-dark",dark);
  $("dark").setAttribute("aria-pressed",String(dark));
  $("dark").replaceChildren(symbol(dark?"sun":"moon"));
  control.update();
}
function togglePanel(visible) {
  panel.hidden=!visible;
  $("tune").setAttribute("aria-expanded",String(visible));
  if (!visible) $("code").hidden=true;
  if (visible && !control.frame?.detent) { replay=0; model.show(2) }
  resize();
}
function sync() {
  tabs.forEach((tab,i)=>{
    tab.toggleAttribute("data-active",i===style.mode);
    if (i===style.mode) tab.setAttribute("aria-current","true");
    else tab.removeAttribute("aria-current");
  });
  for (const [name,,,,,unit] of ranges) {
    const slider=$(name), n=style[name];
    slider.value=n;
    const value=unit==="%"?Math.round(n*100)+"%":n+unit;
    $(name+"Value").value=value;
    slider.setAttribute("aria-valuetext",value);
  }
  $("finish").querySelectorAll("input")[style.material].checked=true;
  $("side").selectedIndex=style.side;
  $("accent").value="#"+style.accent.toString(16).padStart(6,"0");
  model.configure(style);
  $("code").value=model.literal();
  resize();
}
function backend(){
  $("backend").textContent="Blood Wasm · "+(ready?"WebGPU":"Canvas");
  demo.toggleAttribute("data-gpu",ready);
}
function fallback(){
  ready=false; renderer?.close(); renderer=null; backend(); control.update();
}
async function upload(){
  const active=renderer;
  if (!active) return;
  try {
    if (await active.upload(art) && active===renderer) {
      ready=true; backend(); control.update();
    }
  } catch { if (active===renderer) fallback() }
}
function announce(text){
  clearTimeout(noticeTimer); $("message").textContent=text; $("message").hidden=false;
  noticeTimer=setTimeout(()=>$("message").hidden=true,1600);
}
async function showPhoto(file){
  if (file && !file.type.startsWith("image/")) { announce("Choose an image file"); return }
  const ticket=++revision, img=new Image(), url=file?URL.createObjectURL(file):"";
  try {
    img.src=url||initialPhoto;
    await img.decode();
    if (ticket!==revision) { if (url) URL.revokeObjectURL(url); return }
    if (photoURL) URL.revokeObjectURL(photoURL);
    photoURL=url; ready=false; backend();
    art.alt=file?file.name:"A sunset over a wooded headland and the sea";
    art.src=img.src; $("restore").hidden=!file;
    await art.decode();
    if (ticket!==revision) return;
    control.update(); upload();
  } catch {
    if (url) URL.revokeObjectURL(url);
    if (ticket===revision) announce("This image couldn’t be opened");
  }
}
function controls(){
  $("finish").onchange=e=>{ Object.assign(style,model.preset(Number(e.target.value))); sync() };
  $("side").onchange=e=>{ style.side=e.target.selectedIndex; sync() };
  for (const [name,text,min,max,step] of ranges) {
    const row=document.createElement("label"), caption=document.createElement("span");
    const input=document.createElement("input"), out=document.createElement("output");
    caption.textContent=text;
    Object.assign(input,{type:"range",id:name,min,max,step});
    input.setAttribute("aria-label",text);
    out.id=name+"Value"; out.htmlFor.add(name);
    input.oninput=()=>{ style[name]=input.valueAsNumber; sync() };
    row.append(caption,input,out); $("sliders").append(row);
  }
  $("speed").onchange=()=>{ sync(); replayOpening() };
  $("accent").oninput=e=>{ style.accent=parseInt(e.target.value.slice(1),16);
    if (style.material!==2) Object.assign(style,model.preset(2));
    sync() };
  sync();
}
$("tune").onclick=()=>togglePanel(panel.hidden);
$("dark").onclick=()=>setDark(!dark);
$("photos").onclick=()=>$("file").click();
$("file").onchange=e=>{ if (e.target.files.length) showPhoto(e.target.files[0]); e.target.value="" };
$("restore").onclick=()=>showPhoto(null);
$("reset").onclick=()=>{ style={...defaults}; $("speed").value="1"; present(0) };
$("copy").onclick=async()=>{
  try { await navigator.clipboard.writeText(model.literal()); announce("Blood style copied") }
  catch { const code=$("code"); code.hidden=false; code.focus(); code.select(); code.scrollIntoView({block:"nearest"}) }
};
for (const el of document.querySelectorAll("[data-icon]")) el.prepend(symbol(el.dataset.icon));
demo.ondragover=e=>{ if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); $("drop").hidden=false } };
demo.ondragleave=e=>{ if (!demo.contains(e.relatedTarget)) $("drop").hidden=true };
demo.ondrop=e=>{ e.preventDefault(); $("drop").hidden=true; if(e.dataTransfer.files.length) showPhoto(e.dataTransfer.files[0]) };
next.append(symbol("arrow",18));
next.onclick=()=>{ model.next(); control.update() };
closeButton.onclick=dismiss;
save.onclick=()=>{ model.save(); control.update() };
details.onclick=()=>{ model.details(); control.update() };
grip.onclick=e=>{
  if (e.detail===0) { model.show(control.frame.detent===2?3:2); control.update() }
};
tabs.forEach((tab,i)=>tab.onclick=()=>present(i));
picker.querySelector(".proto-picker-replay").onclick=replayOpening;
demo.addEventListener("click",e=>{
  if (e.target===demo || e.target===safe || e.target===stage || e.target===$("pins")) {
    if (!panel.hidden) togglePanel(false);
    else dismiss();
  }
});
document.addEventListener("keydown",e=>{
  if (!control.frame || e.defaultPrevented || e.isComposing || e.metaKey || e.altKey || e.ctrlKey || e.shiftKey) return;
  if (e.key==="Escape") {
    if (!panel.hidden) { togglePanel(false); $("tune").focus() }
    else if (control.frame?.held) { model.input("cancel",0,e.timeStamp); control.update() }
    else dismiss();
    return;
  }
  if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable) return;
  if (/^[123]$/.test(e.key)) present(Number(e.key)-1);
  else if (e.key.toLowerCase()==="r" && !e.repeat) replayOpening();
  else if (["ArrowDown","ArrowUp","Home","End"].includes(e.key)) {
    e.preventDefault();
    if (e.key==="Home" || e.key==="End") model.show(e.key==="Home"?1:3);
    else model.step(e.key==="ArrowUp");
    control.update();
  } else if (e.key==="ArrowRight" || e.key==="ArrowLeft") {
    e.preventDefault();
    const forward=(e.key==="ArrowRight")!==(card.dir==="rtl");
    model.pick((control.frame.active+(forward?1:2))%3);
    control.update();
  }
});
demo.toggleAttribute("data-full",!embedded);
art.decode().then(async()=>{
  const query=new URLSearchParams(location.search), initial=Number(query.get("v"));
  style.mode=[1,2,3].includes(initial)?initial-1:0;
  controls();setDark(dark);backend();
  requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
  addEventListener("resize",resize);
  document.fonts.ready.then(resize);
  if (!query.has("canvas")) {
    try { renderer=await webGPU(fallback); await upload() } catch { fallback() }
  }
});
addEventListener("pagehide",e=>{
  if (e.persisted) return;
  control.close();renderer?.close();
  if (photoURL) URL.revokeObjectURL(photoURL);
});
