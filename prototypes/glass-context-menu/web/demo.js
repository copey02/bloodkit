const $=id=>document.getElementById(id);
const demo=$("demo"),stage=$("stage"),panel=$("panel"),art=$("art"),initialPhoto=art.src;
const safe=$("safe"),trigger=$("trigger");
const picker=document.querySelector(".proto-picker"),highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
const model=contextEngine(bytes)();
const defaults={material:0,tint:.05,blur:1.5,liquid:.8,refraction:.92,width:246,radius:25,row:40,accent:0x006ae3,icons:true};
const ranges=[
  ["tint","Clarity tint",0,1,.01,"%"],["blur","Blur",0,28,.5," pt"],["refraction","Refraction",0,1,.01,"%"],
  ["liquid","Liquid",0,1,.01,"%"],["width","Width",198,356,1," pt"],["radius","Corners",0,44,1," pt"],
  ["row","Row height",32,54,1," pt"]
];
let mode=0,style={...defaults},dark=matchMedia("(prefers-color-scheme: dark)").matches;
let renderer,ready=false,photoURL="",revision=0,noticeTimer,receiptTimer;
let photo={name:"Headlands.jpg"},replay=false;
// What the last input was. A change made with a key lands at once.
let keys=false;
const input=byKey=>{keys=byKey;demo.toggleAttribute("data-keys",byKey)};
addEventListener("keydown",e=>{if(!/^(Shift|Alt|Meta|Control)$/.test(e.key))input(true)},true);
addEventListener("pointerdown",()=>input(false),true);
addEventListener("pointermove",e=>{if(e.movementX||e.movementY)input(false)},true);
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
function title(text="") {
  clearTimeout(receiptTimer);
  trigger.toggleAttribute("data-restore",photo.trashed);
  $("status").textContent=photo.trashed?"Moved to Trash":text||photo.name;
  $("dots").replaceChildren(photo.trashed?"Undo":symbol("more",16));
  trigger.setAttribute("aria-label",photo.trashed?"Undo move to Trash":"Actions for "+photo.name);
  trigger.dataset.tip=photo.trashed?"Restore photo":touch()?"Touch and hold the photo":"Right-click the photo or press Shift+F10";
  if (text && !photo.trashed) receiptTimer=setTimeout(()=>title(),2000);
}
async function run({id,message,photo:next}) {
  photo=next;
  demo.dispatchEvent(new CustomEvent("command",{detail:{id,photo:{...photo}}}));
  if (id==="copy") {
    try { await navigator.clipboard.writeText(photo.name) }
    catch { message="Select the name to copy"; showCode(photo.name,"Photo name") }
  }
  title(message);
  $("live").textContent=message;
}
function selectTab(index,still=keys) {
  highlight.toggleAttribute("data-still",still);
  mode=index;
  tabs.forEach((tab,i)=>{
    tab.toggleAttribute("data-active",i===index);
    if (i===index) tab.setAttribute("aria-current","true");else tab.removeAttribute("aria-current");
  });
  const selected=tabs[index];
  highlight.style.width=selected.offsetWidth+"px";
  highlight.style.transform="translateX("+selected.offsetLeft+"px)";
}
const control=mountContextMenu(stage,trigger,model,{
  renderer:()=>ready?renderer:null,backdrop,dark:()=>dark,style:()=>style,speed:()=>Number($("speed").value),
  touch,hinge,run,shortcuts:true,fallback,
  restores:()=>photo.trashed,
  restore() {
    if (!photo.trashed) return false;
    control.dispatch("shortcut",{value:"restore"});return true;
  },
  escape() {
    if (panel.hidden) return false;
    togglePanel(false); $("tune").focus(); return true;
  },
  present(f) {
    if (f.opened) {
      const sub=!!(f.layout.sub.body.w||f.layout.main.depth);
      if (+sub!==mode) selectTab(+sub);
    } else if (replay && !f.moving) {
      replay=false;present(mode);
    }
  }
});
function present(index) {
  replay=false;control.cancel();
  control.dispatch("center",{keyboard:keys});
  if (index===1 && !photo.trashed) {
    // The example opens the first branch. Custom pages need no special IDs.
    control.dispatch("pick",{index:1,keyboard:keys});
  }
  selectTab(photo.trashed?0:index);
  try {
    const url=new URL(location.href);url.searchParams.set("v",mode+1);
    history.replaceState(null,"",url);
  } catch { /* The inline host may have a read-only URL. */ }
}
function replayOpening() {
  control.cancel();
  if (!control.frame?.opened) present(mode);
  else { replay=true;control.dispatch("close") }
}
function resize(still=true) {
  if (!embedded) demo.style.height=innerHeight+"px";
  demo.toggleAttribute("data-short",safe.clientHeight<407);
  const beside=!panel.hidden && safe.clientWidth>=640;
  demo.toggleAttribute("data-side",beside);demo.toggleAttribute("data-editor",!panel.hidden);
  stage.style.bottom=(!panel.hidden&&!beside?Math.min(panel.offsetHeight+16,Math.max(0,safe.clientHeight-236))+"px":"");
  selectTab(mode,still);control.update();
}
function setDark(value) {
  dark=value;demo.toggleAttribute("data-dark",dark);
  $("dark").setAttribute("aria-pressed",String(dark));
  $("dark").replaceChildren(symbol(dark?"sun":"moon"));
  control.update();
}
function togglePanel(visible) {
  panel.toggleAttribute("data-still",keys); panel.hidden=!visible;
  $("tune").setAttribute("aria-expanded",String(visible));
  if (!visible) $("code").hidden=true;
  if (visible && !control.frame?.opened) present(mode);
  resize(keys);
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
  $("icons").selectedIndex=Number(style.icons);
  $("accent").value="#"+style.accent.toString(16).padStart(6,"0");
  demo.style.setProperty("--accent",$("accent").value);
  model.configure(style);$("code").value=model.literal();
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
    photo=control.dispatch("photo",{value:file?.name||"Headlands.jpg"}).photo;
    title(); present(0); upload();
  } catch {
    if (url) URL.revokeObjectURL(url);
    if (ticket===revision) announce("This image couldn’t be opened");
  }
}
function controls(){
  $("finish").onchange=e=>{
    style.material=Number(e.target.value);
    model.configure({...style,tint:-1,blur:-1});
    const g=model.glass(.5,false,false);
    style.tint=[0,g.tint,1][style.material]; style.blur=g.blur;
    sync();
  };
  $("icons").onchange=e=>{ style.icons=!!e.target.selectedIndex; sync() };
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
$("reset").onclick=()=>{ style={...defaults}; $("speed").value="1"; sync(); present(0) };
$("copy").onclick=async()=>{
  try { await navigator.clipboard.writeText(model.literal()); announce("Blood style copied") }
  catch { showCode(model.literal(),"Blood style") }
};
for (const el of document.querySelectorAll("[data-icon]")) el.prepend(symbol(el.dataset.icon));
demo.ondragover=e=>{ if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); $("drop").hidden=false } };
demo.ondragleave=e=>{ if (!demo.contains(e.relatedTarget)) $("drop").hidden=true };
demo.ondrop=e=>{ e.preventDefault(); $("drop").hidden=true; if(e.dataTransfer.files.length) showPhoto(e.dataTransfer.files[0]) };
tabs.forEach((tab,i)=>tab.onclick=()=>present(i));
picker.querySelector(".proto-picker-replay").onclick=replayOpening;
document.addEventListener("keydown",e=>{
  if (e.defaultPrevented||e.isComposing||e.ctrlKey||e.metaKey||e.altKey||e.shiftKey||e.repeat||
      /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.tagName)) return;
  if (/^[12]$/.test(e.key)) present(Number(e.key)-1);
  if (e.key.toLowerCase()==="r" && !control.frame?.opened) replayOpening();
});
// Only a press that began on the photo closes things. One that slid off a button did not.
let began;
addEventListener("pointerdown",e=>began=e.target,true);
demo.addEventListener("click",e=>{
  if (e.target===began && (e.target===safe || e.target===demo)) {
    if (!panel.hidden) togglePanel(false);
    else control.dispatch("close");
  }
});
// Names for controls without a caption. The first waits, its neighbors do not.
const tip=$("tip");
let tipOwner=null,tipTimer,tipEnd=-1e9;
const caption=el=>!el||el.getAttribute("aria-expanded")==="true"?"":
  el===trigger?el.dataset.tip:el.matches(".tool,.proto-picker-replay")?el.getAttribute("aria-label"):"";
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
// Closing the menu puts focus back on its trigger. That is no question about its name.
demo.addEventListener("focusin",e=>{if(keys&&e.target!==trigger)aimTip(e.target.closest("button"),true)});
demo.addEventListener("focusout",()=>{if(keys)aimTip(null,true)});
addEventListener("pointerdown",hideTip,true);
addEventListener("keydown",e=>{if(["Escape","Enter"," "].includes(e.key))hideTip()},true);
demo.toggleAttribute("data-full",!embedded);
art.decode().then(async()=>{
  const query=new URLSearchParams(location.search), initial=Number(query.get("v"));
  mode=initial===2?1:0;
  controls();setDark(dark);backend();title();present(mode);
  requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
  addEventListener("resize",()=>{hideTip();resize()});
  document.fonts.ready.then(()=>resize());
  if (!query.has("canvas")) {
    try { renderer=await webGPU(fallback); await upload() } catch { fallback() }
  }
});
addEventListener("pagehide",e=>{
  if (e.persisted) return;
  clearTimeout(noticeTimer);clearTimeout(receiptTimer);control.close();renderer?.close();
  if (photoURL) URL.revokeObjectURL(photoURL);
});
