const $=id=>document.getElementById(id);
const demo=$("demo"), panel=$("panel"), art=$("art"), root=$("notices"), initialPhoto=art.src;
const picker=document.querySelector(".proto-picker"), highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
const origins=["Top leading","Top center","Top trailing","Bottom leading","Bottom center","Bottom trailing"];
const center=toastEngine(bytes)();
const defaults={origin:innerWidth<600?1:2,shape:0,stack:0,liquid:.86,refraction:.9,...center.preset(1),inset:24,gap:9,duration_ms:4800,accent:0x138755};
const ranges=[
  ["liquid","Spring",0,1,.01,"%"],["refraction","Refraction",0,1,.01,"%"],
  ["tint","Tint",0,1,.01,"%"],["blur","Blur",0,28,.5," pt"],
  ["inset","Inset",8,80,1," pt"],["gap","Gap",4,24,1," pt"],["duration_ms","Lifetime",0,10000,100," s"]
];
let customOrigin=false;
// What the last input was. A change made with a key lands at once.
let keys=false;
const input=byKey=>{keys=byKey;demo.toggleAttribute("data-keys",byKey)};
addEventListener("keydown",e=>{if(!/^(Shift|Alt|Meta|Control)$/.test(e.key))input(true)},true);
addEventListener("pointerdown",()=>input(false),true);
let style={...defaults}, mode=0, dark=matchMedia("(prefers-color-scheme: dark)").matches;
let renderer, ready=false, photoURL="", revision=0, noticeTimer;
const control=mountCenter(root,center,{
  renderer:()=>ready?renderer:null, dark:()=>dark, image:art, fallback,
  scale:()=>Math.min(1.65,Math.max(.85,parseFloat(getComputedStyle(document.documentElement).fontSize)/16))
});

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
  clearTimeout(noticeTimer); $("message").textContent=text;
  $("message").toggleAttribute("data-still",keys); $("message").hidden=false;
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
function resize(still=true){
  if (!embedded) demo.style.height=innerHeight+"px";
  demo.toggleAttribute("data-short",demo.clientHeight<418);
  demo.toggleAttribute("data-side",!panel.hidden && demo.clientWidth>=630);
  const reserve=style.inset+(mode===3 && style.stack!==2 ? (style.stack===1?176:94):68);
  demo.style.setProperty("--panel-bottom",Math.min(reserve,demo.clientHeight-202)+"px");
  highlight.toggleAttribute("data-still",still);
  highlight.style.width=tabs[mode].offsetWidth+"px";
  highlight.style.transform="translateX("+tabs[mode].offsetLeft+"px)";
  control.update();
}
function play(next,pin=false){
  mode=next;
  tabs.forEach((tab,i)=>{
    tab.toggleAttribute("data-active",mode===i);
    if (mode===i) tab.setAttribute("aria-current","true"); else tab.removeAttribute("aria-current");
  });
  try {
    const url=new URL(location.href);
    url.searchParams.set("v",mode+1);
    history.replaceState(null,"",url);
  } catch { /* Embedded viewers may have opaque origins. */ }
  resize(keys); control.play(mode,pin,tabs[mode]);
}
function setDark(value){
  dark=value; demo.toggleAttribute("data-dark",dark);
  $("dark").setAttribute("aria-pressed",String(dark));
  $("dark").replaceChildren(symbol(dark?"sun":"moon"));
  control.update();
}
function togglePanel(visible){
  panel.toggleAttribute("data-still",keys); panel.hidden=!visible;
  $("tune").setAttribute("aria-expanded",String(visible));
  if (!visible) $("code").hidden=true;
  control.edit(visible); resize();
  if (visible && !control.frame?.count) play(mode);
}
function sync(key){
  for (const [name,,,,,unit] of ranges) {
    const slider=$(name), n=style[name];
    slider.value=n;
    const value=unit==="%"?Math.round(n*100)+"%":unit===" s"?(n?n/1000+unit:"Stay"):n+unit;
    $(name+"Value").value=value; slider.setAttribute("aria-valuetext",value);
  }
  $("location").textContent=origins[style.origin];
  $("finish").querySelectorAll("input")[style.material].checked=true;
  $("origin"+style.origin).checked=true;
  $("shape").selectedIndex=style.shape; $("stack").selectedIndex=style.stack;
  $("accent").value="#"+style.accent.toString(16).padStart(6,"0");
  const top=style.origin<3;
  demo.toggleAttribute("data-top",top);
  picker.dataset.position=top?"bottom":"top";
  control.configure(style,Number($("speed").value));
  $("code").value=center.literal();
  resize();
  if (key && (!control.frame?.count || (mode===3 && ["reset","stack"].includes(key)))) play(mode);
}
function controls(){
  $("finish").onchange=e=>{
    Object.assign(style,center.preset(Number(e.target.value)));
    sync("material");
  };
  origins.forEach((name,i)=>{
    const label=document.createElement("label"), radio=document.createElement("input");
    Object.assign(radio,{type:"radio",name:"origin",id:"origin"+i,value:i});
    radio.setAttribute("aria-label",name);
    radio.onchange=()=>{ customOrigin=true; style.origin=i; sync("origin") };
    label.append(radio); $("anchors").querySelector("div").append(label);
  });
  for (const key of ["shape","stack"]) $(key).onchange=e=>{
    style[key]=e.target.selectedIndex; sync(key);
  };
  for (const [name,text,min,max,step] of ranges) {
    const row=document.createElement("label"), caption=document.createElement("span");
    const input=document.createElement("input"), out=document.createElement("output");
    caption.textContent=text;
    Object.assign(input,{type:"range",id:name,min,max,step});
    input.setAttribute("aria-label",text);
    out.id=name+"Value"; out.htmlFor.add(name);
    input.oninput=()=>{ style[name]=input.valueAsNumber; sync(name) };
    row.append(caption,input,out); $("sliders").append(row);
  }
  $("duration_ms").onchange=()=>play(mode);
  $("speed").onchange=()=>{ sync("speed"); play(mode) };
  $("accent").oninput=e=>{ style.accent=parseInt(e.target.value.slice(1),16); sync("accent") };
  sync();
}
$("tune").onclick=()=>togglePanel(panel.hidden);
$("dark").onclick=()=>setDark(!dark);
$("photos").onclick=()=>$("file").click();
$("file").onchange=e=>{ if (e.target.files.length) showPhoto(e.target.files[0]); e.target.value="" };
$("restore").onclick=()=>showPhoto(null);
$("reset").onclick=()=>{ customOrigin=false; style={...defaults,origin:innerWidth<600?1:2}; $("speed").value="1"; sync("reset") };
$("copy").onclick=async()=>{
  try { await navigator.clipboard.writeText(center.literal()); announce("Blood style copied") }
  catch { const code=$("code"); code.hidden=false; code.focus(); code.select(); code.scrollIntoView({block:"nearest"}) }
};
for (const el of document.querySelectorAll("[data-icon]")) el.append(symbol(el.dataset.icon));
demo.ondragover=e=>{ if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); $("drop").hidden=false } };
demo.ondragleave=e=>{ if (!demo.contains(e.relatedTarget)) $("drop").hidden=true };
demo.ondrop=e=>{ e.preventDefault(); $("drop").hidden=true; if(e.dataTransfer.files.length) showPhoto(e.dataTransfer.files[0]) };
demo.addEventListener("pointerdown",e=>{ if (e.target===demo) togglePanel(false) });
tabs.forEach((tab,i)=>tab.onclick=()=>play(i));
picker.querySelector(".proto-picker-replay").onclick=()=>play(mode);
document.addEventListener("keydown",e=>{
  if (e.isComposing || e.metaKey || e.altKey || e.ctrlKey || e.shiftKey) return;
  if (e.key==="Escape") {
    if (!panel.hidden) { togglePanel(false); $("tune").focus() }
    else control.dismiss();
    return;
  }
  if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable) return;
  if (e.key==="ArrowUp"||e.key==="ArrowDown"){
    e.preventDefault();control.navigate(e.key==="ArrowDown");return;
  }
  if (/^[1234]$/.test(e.key)) play(Number(e.key)-1);
  else if (e.key.toLowerCase()==="r" && !e.repeat) play(mode);
  else if (e.key==="ArrowLeft" || e.key==="ArrowRight") {
    play((mode+(e.key==="ArrowRight"?1:3))%4);
    if (picker.contains(e.target)) tabs[mode].focus();
  }
});
// Names for controls without a caption. The first waits, its neighbors do not.
const tip=$("tip");
let tipOwner=null,tipTimer,tipEnd=-1e9;
const caption=el=>el&&el.getAttribute("aria-expanded")!=="true"&&el.matches(".tool,.proto-picker-replay")?el.getAttribute("aria-label"):"";
function hideTip(){
  clearTimeout(tipTimer);
  if(!tip.hidden)tipEnd=performance.now();
  tip.hidden=true;
}
function showTip(still){
  const text=caption(tipOwner),host=demo.getBoundingClientRect(),r=tipOwner?.getBoundingClientRect();
  if(!text||!r.width)return;
  tip.textContent=text;tip.toggleAttribute("data-still",still);tip.hidden=false;
  const x=Math.max(8,Math.min(r.left-host.left+(r.width-tip.offsetWidth)/2,host.width-tip.offsetWidth-8));
  const above=r.top-host.top-tip.offsetHeight-8;
  tip.style.left=x+"px";tip.style.top=(above<8?r.bottom-host.top+8:above)+"px";
}
function aimTip(el,still){
  if(el===tipOwner)return;
  hideTip();tipOwner=el;
  if(!caption(el))return;
  if(still||performance.now()-tipEnd<300)showTip(true);
  else tipTimer=setTimeout(()=>showTip(false),500);
}
demo.addEventListener("pointermove",e=>{if(e.pointerType==="mouse"&&!e.buttons)aimTip(e.target.closest("button"),false)});
demo.addEventListener("pointerleave",()=>aimTip(null,false));
demo.addEventListener("focusin",e=>{if(keys)aimTip(e.target.closest("button"),true)});
demo.addEventListener("focusout",()=>{if(keys)aimTip(null,true)});
addEventListener("pointerdown",hideTip,true);
addEventListener("keydown",e=>{if(["Escape","Enter"," "].includes(e.key))hideTip()},true);
demo.toggleAttribute("data-full",!embedded);
art.decode().then(async()=>{
  const initial=Number(new URLSearchParams(location.search).get("v"));
  controls(); setDark(dark); backend();
  play([1,2,3,4].includes(initial)?initial-1:0,true);
  // Give the inline viewer a legible poster on its first capture. Replay
  // and the standalone app always show the full entrance from the edge.
  if (embedded && mode===0) center.frame({width:root.clientWidth,height:root.clientHeight},185);
  requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
  addEventListener("resize",()=>{
    hideTip();
    if(customOrigin)return resize();
    style.origin=innerWidth<600?1:2;
    sync();
  });
  document.fonts.ready.then(()=>resize());
  if (!new URLSearchParams(location.search).has("canvas")) {
    try { renderer=await webGPU(fallback); await upload() } catch { fallback() }
  }
});
addEventListener("pagehide",e=>{
  if (e.persisted) return;
  control.close(); renderer?.close();
  if (photoURL) URL.revokeObjectURL(photoURL);
});
