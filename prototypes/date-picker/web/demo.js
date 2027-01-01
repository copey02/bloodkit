Object.assign(icons,{
  next:'<path d="m9 5 7 7-7 7" stroke-width="2.5"/>',
  prev:'<path d="m15 5-7 7 7 7" stroke-width="2.5"/>',
  down:'<path d="m5 9 7 7 7-7" stroke-width="2.7"/>',
  calendar:'<rect x="3" y="5" width="18" height="16" rx="4"/><path d="M7.5 3v4m9-4v4M3 10h18m-13 5h2m4 0h2"/>',
  replay:'<path d="M3.5 10a8.7 8.7 0 1 1 1.8 8M3.5 4v6h6" stroke-width="2.15"/>'
});
const $=id=>document.getElementById(id);
const demo=$("demo"), stage=$("stage"), card=$("card"), panel=$("panel"), art=$("art"), initialPhoto=art.src;
const safe=$("safe");
const picker=document.querySelector(".proto-picker"),highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];

// Convert the device's local calendar date once. From here on the numbers
// model days, so a time-zone offset or a DST transition cannot move the selection.
const now=new Date(),day=Date.UTC(now.getFullYear(),now.getMonth(),now.getDate())/86400000;
const make=pickerEngine(bytes),pickers=[make(day),make(day,true)];
pickers[0].value(day);
pickers[1].value(day-3,day+2);
for(const p of pickers) p.act("open",0,true);
const defaults={material:0,tint:.05,blur:1.5,liquid:.8,refraction:.92,width:354,radius:32,roundness:1,
                accent:0x006AE3,monday:false};
const ranges=[
  ["tint","Tint",0,1,.01,"%"],["blur","Blur",0,28,.5," pt"],
  ["refraction","Refraction",0,1,.01,"%"],["liquid","Liquid",0,1,.01,"%"],
  ["width","Width",320,460,1," pt"],["radius","Corners",0,48,1," pt"],["roundness","Day shape",0,1,.01,"%"]
];
let mode=0,style={...defaults},dark=matchMedia("(prefers-color-scheme: dark)").matches;
let renderer,ready=false,photoURL="",revision=0,noticeTimer,replay=false;
const model={
  act:(...args)=>pickers[mode].act(...args),
  input:(...args)=>pickers[mode].input(...args),
  frame:(...args)=>pickers[mode].frame(...args),
  glass:(...args)=>pickers[mode].glass(...args),
  literal:()=>pickers[mode].literal(),
  close:()=>pickers.forEach(p=>p.close())
};
function backdrop() {
  const {left,top,width,height}=demo.getBoundingClientRect();
  return {left,top,width,height,image:art};
}
const control=mountCalendar(stage,card,model,{
  renderer:()=>ready?renderer:null,dark:()=>dark,backdrop,fallback,style:()=>style,
  speed:()=>Number($("speed").value),announce:text=>$("live").textContent=text,
  change:(value,range)=>demo.dispatchEvent(new CustomEvent("datechange",{detail:{...value,range}})),
  settled(f) {
    if (replay && !f.opened) { replay=false; model.act("open"); control.update() }
  }
});
function present(index) {
  replay=false;
  control.release();
  mode=index;
  model.act("open");
  try {
    const url=new URL(location.href);
    url.searchParams.set("v",index+1);
    history.replaceState(null,"",url);
  } catch { /* An embedded viewer may lack a writable URL. */ }
  sync();
}
function replayOpening() {
  control.release();
  if (!control.frame?.opened) { replay=false; model.act("open") }
  else {
    replay=true;
    if (control.frame.page.months) model.act("cancel",0,true);
    model.act("cancel");
  }
  control.update();
}
function resize() {
  if (!embedded) demo.style.height=innerHeight+"px";
  demo.toggleAttribute("data-short",safe.clientHeight<418);
  const beside=!panel.hidden && safe.clientWidth>=640;
  demo.toggleAttribute("data-side",beside);
  stage.style.bottom=(!panel.hidden&&!beside?Math.max(0,Math.min(panel.offsetHeight+18, safe.clientHeight-320)):0)+"px";
  const selected=tabs[mode];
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
  if (visible && !control.frame?.opened) { replay=false; model.act("open") }
  resize();
}
function sync() {
  tabs.forEach((tab,i)=>{
    tab.toggleAttribute("data-active",i===mode);
    if (i===mode) tab.setAttribute("aria-current","true");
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
  $("monday").selectedIndex=Number(style.monday);
  $("accent").value="#"+style.accent.toString(16).padStart(6,"0");
  pickers.forEach(p=>p.configure(style));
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
  $("finish").onchange=e=>{
    style.material=Number(e.target.value);
    pickers[mode].configure({...style,tint:-1,blur:-1});
    const g=model.glass(.5,false,false);
    style.tint=g.tint; style.blur=g.blur;
    sync();
  };
  $("monday").onchange=e=>{ style.monday=!!e.target.selectedIndex; sync() };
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
$("heading").append(symbol("down",15));
$("trigger").append(symbol("down",15));
tabs.forEach((tab,i)=>tab.onclick=()=>present(i));
picker.querySelector(".proto-picker-replay").onclick=replayOpening;
demo.addEventListener("click",e=>{
  if (e.target===demo || e.target===safe || e.target===stage) {
    if (!panel.hidden) togglePanel(false);
    else if (control.frame?.opened) {
      // Dismissing the whole dialog also leaves its month chooser.
      if (control.frame.page.months) model.act("cancel",0,true);
      control.act("cancel");
    }
  }
});
document.addEventListener("keydown",e=>{
  if (!control.frame || e.defaultPrevented || e.isComposing || e.metaKey || e.altKey || e.ctrlKey || e.shiftKey) return;
  if (e.key==="Escape") {
    e.preventDefault();
    if (!panel.hidden) { togglePanel(false); $("tune").focus() }
    else control.cancel();
    return;
  }
  if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable) return;
  if (/^[12]$/.test(e.key)) present(Number(e.key)-1);
  else if (e.key.toLowerCase()==="r" && !e.repeat) replayOpening();
});
demo.toggleAttribute("data-full",!embedded);
art.decode().then(async()=>{
  const query=new URLSearchParams(location.search), initial=Number(query.get("v"));
  mode=initial===2?1:0;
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
