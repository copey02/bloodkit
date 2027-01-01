const $=id=>document.getElementById(id);
const demo=$("demo"),stage=$("stage"),panel=$("panel"),art=$("art"),initialPhoto=art.src;
const safe=$("safe");
const picker=document.querySelector(".proto-picker"),highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
const model=irisEngine(bytes)();
const defaults={material:0,tint:.05,blur:1.5,refraction:.94,radius:32,width:384,track:16,loupe:56,magnification:2.25};
const ranges=[
  ["tint","Tint",0,1,.01,"%"],["blur","Blur",0,28,.5," pt"],["refraction","Refraction",0,1,.01,"%"],
  ["width","Width",300,500,1," pt"],["radius","Corners",12,44,1," pt"],
  ["track","Rail",8,24,1," pt"],["loupe","Loupe",36,68,1," pt"],["magnification","Zoom",1,4,.05,"×"]
];
let mode=0,style={...defaults},dark=matchMedia("(prefers-color-scheme: dark)").matches;
let renderer,ready=false,photoURL="",revision=0,noticeTimer;
const touch=()=>matchMedia("(pointer:coarse)").matches;
function backdrop() {
  const {left,top,width,height}=demo.getBoundingClientRect();
  return {left,top,width,height,image:art};
}
// Spanning web views expose separate viewport segments in CSS pixels.
function hinge(r) {
  const segments=window.viewport?.segments || window.visualViewport?.segments;
  if (!segments || segments.length!==2) return;
  const [a,b]=Array.from(segments).sort((a,b)=>a.x-b.x||a.y-b.y);
  if (a.right<=b.left) {
    const x=a.right-r.left-4,w=b.left-a.right+8;
    return {x:getComputedStyle(stage).direction==="rtl"?r.width-x-w:x,y:0,w,h:r.height};
  }
  if (a.bottom<=b.top) return {x:0,y:a.bottom-r.top-4,w:r.width,h:b.top-a.bottom+8};
}
function selectTab(index) {
  mode=index;
  tabs.forEach((tab,i)=>{
    tab.toggleAttribute("data-active",i===index);
    if (i===index) tab.setAttribute("aria-current","true");else tab.removeAttribute("aria-current");
  });
  const selected=tabs[index];
  highlight.style.width=selected.offsetWidth+"px";
  highlight.style.transform="translateX("+selected.offsetLeft+"px)";
}
const control=mountIris(stage,model,{
  renderer:()=>ready?renderer:null,backdrop,dark:()=>dark,
  touch,hinge,shortcuts:true,fallback,
  editing:el=>panel.contains(el),
  present(f) {
    const index=Number(!!f.mode);
    if (index!==mode) selectTab(index);
  },
  copy:css=>copyText(css,"Color"),
  input:rgba=>stage.dispatchEvent(new CustomEvent("colorinput",{detail:rgba})),
  change:rgba=>{
    stage.dispatchEvent(new CustomEvent("colorchange",{detail:rgba}));
    $("live").textContent=model.send("activate",{value:"copy"});
  }
});
function present(index) {
  control.cancel();
  control.dispatch("activate",{value:index?"contrast":"spectrum"});
  selectTab(index);
  try {
    const url=new URL(location.href);url.searchParams.set("v",index+1);
    history.replaceState(null,"",url);
  } catch { /* Read-only inline host. */ }
}
function resetColor() {
  control.dispatch("activate",{value:"reset"});
  control.dispatch("activate",{value:"hex"});
  present(0);
}
async function copyText(text,label) {
  try { await navigator.clipboard.writeText(text); announce(label+" copied") }
  catch { showCode(text,label) }
}
function resize() {
  if (!embedded) demo.style.height=(window.visualViewport?.height||innerHeight)+"px";
  demo.toggleAttribute("data-short",safe.clientHeight<407);
  const beside=!panel.hidden && safe.clientWidth>=650;
  demo.toggleAttribute("data-side",beside);demo.toggleAttribute("data-editor",!panel.hidden);
  stage.style.bottom=(!panel.hidden&&!beside?Math.min(panel.offsetHeight+16,Math.max(0,safe.clientHeight-236))+"px":"");
  selectTab(mode);control.update();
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
  resize();
}
function showCode(text,label) {
  togglePanel(true);
  const code=$("code");
  code.value=text;code.setAttribute("aria-label",label);code.hidden=false;
  code.focus(); code.select(); code.scrollIntoView({block:"nearest"});
}
function sync() {
  for (const [name,,,,,unit] of ranges) {
    const slider=$(name), n=style[name];
    slider.value=n;
    const value=unit==="%"?Math.round(n*100)+"%":n+unit;
    $(name+"Value").value=value;
    slider.setAttribute("aria-valuetext",value);
  }
  $("finish").querySelectorAll("input")[style.material].checked=true;
  model.configure(style);$("code").value=model.literal();
  $("code").setAttribute("aria-label","Blood style");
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
  const active=renderer,ticket=revision;
  if (!active) return;
  try {
    if (await active.upload(art) && active===renderer && ticket===revision) {
      ready=true; backend(); control.update();
    }
  } catch { if (active===renderer && ticket===revision) fallback() }
}
function announce(text){
  clearTimeout(noticeTimer); $("message").textContent=text; $("message").hidden=false;
  noticeTimer=setTimeout(()=>$("message").hidden=true,1600);
}
async function showPhoto(file) {
  if (file && !file.type.startsWith("image/")) { announce("Choose an image file");return }
  const ticket=++revision,img=new Image(),url=file?URL.createObjectURL(file):initialPhoto;
  try {
    img.src=url;await img.decode();
    if (ticket!==revision) { if (file) URL.revokeObjectURL(url);return }
    ready=false;backend();
    if (photoURL) URL.revokeObjectURL(photoURL);
    photoURL=file?url:"";
    art.src=url;art.alt=file?file.name:"The lighthouse above a wooded headland at sunset";
    $("restore").hidden=!file;
    await art.decode();
    if (ticket===revision) { control.update();upload() }
  } catch {
    if (file && url!==photoURL) URL.revokeObjectURL(url);
    if (ticket===revision) announce("This image couldn’t be opened");
  }
}
function controls(){
  $("finish").onchange=e=>{
    style.material=Number(e.target.value);
    model.configure({...style,tint:-1,blur:-1});
    const g=model.glass(.5,false,false);
    style.tint=g.tint; style.blur=g.blur;
    sync();
  };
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
  sync();
}
$("tune").onclick=()=>togglePanel(panel.hidden);
$("dark").onclick=()=>setDark(!dark);
$("photos").onclick=()=>$("file").click();
$("file").onchange=e=>{ if (e.target.files.length) showPhoto(e.target.files[0]); e.target.value="" };
$("restore").onclick=()=>showPhoto(null);
$("reset").onclick=()=>{ style={...defaults};sync() };
$("copy").onclick=()=>copyText(model.literal(),"Blood style");
for (const el of document.querySelectorAll("[data-icon]")) el.prepend(symbol(el.dataset.icon));
demo.ondragover=e=>{ if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); $("drop").hidden=false } };
demo.ondragleave=e=>{ if (!demo.contains(e.relatedTarget)) $("drop").hidden=true };
demo.ondrop=e=>{ e.preventDefault(); $("drop").hidden=true; if(e.dataTransfer.files.length) showPhoto(e.dataTransfer.files[0]) };
tabs.forEach((tab,i)=>tab.onclick=()=>present(i));
picker.querySelector(".proto-picker-replay").onclick=resetColor;
document.addEventListener("keydown",e=>{
  if (e.key==="Escape" && !panel.hidden && !e.isComposing) {
    e.preventDefault(); e.stopPropagation(); togglePanel(false); $("tune").focus();return;
  }
},true);
document.addEventListener("keydown",e=>{
  if (e.defaultPrevented||e.isComposing||e.ctrlKey||e.metaKey||e.altKey||e.shiftKey||e.repeat||
      /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.tagName)) return;
  if (/^[12]$/.test(e.key)) present(Number(e.key)-1);
  if (e.key.toLowerCase()==="r") resetColor();
});
demo.addEventListener("click",e=>{
  if ((e.target===safe||e.target===demo||e.target===stage) && !panel.hidden) togglePanel(false);
});
demo.toggleAttribute("data-full",!embedded);
art.decode().then(async()=>{
  const query=new URLSearchParams(location.search), initial=Number(query.get("v"));
  mode=initial===2?1:0;
  controls();setDark(dark);backend();present(mode);
  requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
  addEventListener("resize",resize);
  window.visualViewport?.addEventListener("resize",resize);
  document.fonts.ready.then(resize);
  if (!query.has("canvas")) {
    try { renderer=await webGPU(fallback); await upload() } catch { fallback() }
  }
});
addEventListener("pagehide",e=>{
  if (e.persisted) return;
  clearTimeout(noticeTimer);control.close();renderer?.close();
  if (photoURL) URL.revokeObjectURL(photoURL);
});
