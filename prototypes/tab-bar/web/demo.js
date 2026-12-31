Object.assign(icons, {
  next:'<path d="m10 5 7 7-7 7" stroke-width="2.4"/>',
  coast:'<circle class="solid" cx="12" cy="12" r="9.5"/><path class="cut" stroke-width="1.6" d="M16.6 7.4 13.9 14l-6.5 2.6 2.7-6.5Z"/><path class="cut-fill" fill="currentColor" stroke="none" d="m16.6 7.4-2.7 6.5-3.8-3.8Z"/>',
  peaks:'<path class="solid" d="M2.6 18.6 9.8 5.3a1.2 1.2 0 0 1 2.1 0l3.5 6.5 1.5-2.6a.95.95 0 0 1 1.7 0l4 9.4a1 1 0 0 1-.92 1.4H3.5a1 1 0 0 1-.9-1.4Z"/><path class="cut" stroke-width="1.5" d="m7.3 10.6 2 1.5 2.3-1.7 2.4 1.8 1.1-.9"/>',
  harbor:'<path class="solid" d="M11.5 2.1 3.8 13h7.7ZM15 5l5.3 8H15ZM2 16.4h20l-3.1 4.7H6.4Z" stroke-linejoin="round" stroke-width="1.65"/>',
  sunset:'<circle class="solid" cx="12" cy="12" r="5.1"/><path d="M12 1.6v2.2m0 16.4v2.2M4.6 4.6l1.6 1.6m11.6 11.6 1.6 1.6M1.6 12h2.2m16.4 0h2.2M4.6 19.4l1.6-1.6M17.8 6.2l1.6-1.6"/>'
});
const $=id=>document.getElementById(id);
const demo=$("demo"), panel=$("panel"), art=$("art"), root=$("destinations"), initialPhoto=art.src;
const picker=document.querySelector(".proto-picker"), highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
const places=["Coast","Peaks","Harbor","Sunset"].map(label=>({label,icon:label.toLowerCase()}));
const bar=tabBarEngine(bytes)(places.length,0,{tour:true});
const defaults={layout:0,edge:0,...bar.preset(0),liquid:.82,refraction:.9,width:390,inset:24,gap:12,accent:0x329DFF};
const ranges=[
  ["tint","Tint",0,1,.01,"%"],["blur","Blur",0,28,.5," pt"],
  ["refraction","Refraction",0,1,.01,"%"],["liquid","Liquid",0,1,.01,"%"],
  ["width","Max width",180,600,1," pt"],["inset","Inset",0,100,1," pt"],["gap","Gap",4,32,1," pt"]
];
let style={...defaults}, dark=matchMedia("(prefers-color-scheme: dark)").matches;
let renderer, ready=false, photoURL="", revision=0, noticeTimer;
const control=mountTabs(root,bar,places,{
  renderer:()=>ready?renderer:null, dark:()=>dark, image:art, panel:$("view"), fallback, symbol,
  scale:()=>Math.min(1.65,Math.max(.85,parseFloat(getComputedStyle(document.documentElement).fontSize)/16)),
  extent(){
    const [,,dx,dy]=photoCrop({width:demo.clientWidth,height:demo.clientHeight,image:art});
    return {uw:dx*demo.clientWidth,vh:dy*demo.clientHeight};
  },
  present(crop){
    const width=demo.clientWidth, height=demo.clientHeight;
    const w=width/crop.w, h=height/crop.h, left=width/2-w*crop.x, top=height/2-h*crop.y;
    // Texture sampling and the visible photo share a single crop. A transform
    // lets the browser composite pans without resizing the source image.
    const scale=Math.max(width/art.naturalWidth,height/art.naturalHeight);
    art.style.width=art.naturalWidth*scale+"px"; art.style.height=art.naturalHeight*scale+"px";
    art.style.transform="translate3d("+left+"px,"+top+"px,0) scale("+(w/(art.naturalWidth*scale))+")";
    return {w,h,left,top};
  }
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
function resize(){
  if (!embedded) demo.style.height=innerHeight+"px";
  demo.toggleAttribute("data-short",demo.clientHeight<418);
  demo.toggleAttribute("data-side",!panel.hidden && demo.clientWidth>=630);

  const reserve=style.inset+84;
  demo.style.setProperty("--panel-bottom",Math.max(10,Math.min(reserve,demo.clientHeight-224))+"px");
  highlight.style.width=tabs[style.layout].offsetWidth+"px";
  highlight.style.transform="translateX("+tabs[style.layout].offsetLeft+"px)";
  control.update();
}
function layout(next){
  style.layout=next;
  try {
    const url=new URL(location.href);
    url.searchParams.set("v",next+1);
    history.replaceState(null,"",url);
  } catch { /* Opaque embedded origins can disallow replaceState. */ }
  sync();
}
function setDark(value){
  dark=value; demo.toggleAttribute("data-dark",dark);
  $("dark").setAttribute("aria-pressed",String(dark));
  $("dark").replaceChildren(symbol(dark?"sun":"moon"));
  control.update();
}
function togglePanel(visible){
  panel.hidden=!visible;
  $("tune").setAttribute("aria-expanded",String(visible));
  if (!visible) $("code").hidden=true;

  resize();
}
function sync(){
  tabs.forEach((tab,i)=>{
    tab.toggleAttribute("data-active",style.layout===i);
    if (style.layout===i) tab.setAttribute("aria-current","true");
    else tab.removeAttribute("aria-current");
  });
  for (const [name,,,,,unit] of ranges) {
    const slider=$(name), n=style[name];
    slider.value=n;
    const value=unit==="%"?Math.round(n*100)+"%":n+unit;
    $(name+"Value").value=value; slider.setAttribute("aria-valuetext",value);
  }
  $("gap").parentElement.hidden=style.layout!==2;
  $("finish").querySelectorAll("input")[style.material].checked=true;
  $("edge").selectedIndex=style.edge;
  $("accent").value="#"+style.accent.toString(16).padStart(6,"0");
  demo.toggleAttribute("data-top",!!style.edge);
  picker.dataset.position=style.edge?"bottom":"top";
  control.configure(style,Number($("speed").value));
  $("code").value=bar.literal();
  resize();
}
function controls(){
  $("finish").onchange=e=>{ Object.assign(style,bar.preset(Number(e.target.value))); sync() };
  $("edge").onchange=e=>{ style.edge=e.target.selectedIndex; sync() };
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
  $("speed").onchange=()=>{ sync(); control.arrow(true) };
  $("accent").oninput=e=>{ style.accent=parseInt(e.target.value.slice(1),16); sync() };
  sync();
}
$("tune").onclick=()=>togglePanel(panel.hidden);
$("dark").onclick=()=>setDark(!dark);
$("photos").onclick=()=>$("file").click();
$("file").onchange=e=>{ if (e.target.files.length) showPhoto(e.target.files[0]); e.target.value="" };
$("restore").onclick=()=>showPhoto(null);
$("reset").onclick=()=>{ style={...defaults}; $("speed").value="1"; layout(0) };
$("copy").onclick=async()=>{
  try { await navigator.clipboard.writeText(bar.literal()); announce("Blood style copied") }
  catch { const code=$("code"); code.hidden=false; code.focus(); code.select(); code.scrollIntoView({block:"nearest"}) }
};
for (const el of document.querySelectorAll("[data-icon]")) el.append(symbol(el.dataset.icon));
demo.ondragover=e=>{ if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); $("drop").hidden=false } };
demo.ondragleave=e=>{ if (!demo.contains(e.relatedTarget)) $("drop").hidden=true };
demo.ondrop=e=>{ e.preventDefault(); $("drop").hidden=true; if(e.dataTransfer.files.length) showPhoto(e.dataTransfer.files[0]) };
demo.addEventListener("pointerdown",e=>{ if (e.target===demo) togglePanel(false) });

tabs.forEach((tab,i)=>tab.onclick=()=>layout(i));
picker.querySelector(".proto-picker-replay").onclick=()=>control.arrow(true);
document.addEventListener("keydown",e=>{
  if (e.defaultPrevented || e.isComposing || e.metaKey || e.altKey || e.ctrlKey || e.shiftKey) return;
  if (e.key==="Escape") {
    if (!panel.hidden) { togglePanel(false); $("tune").focus() }
    else control.cancel();
    return;
  }
  if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable) return;
  if (/^[123]$/.test(e.key)) layout(Number(e.key)-1);
  else if (e.key.toLowerCase()==="r" && !e.repeat) control.arrow(true);
  else if (e.key==="ArrowLeft" || e.key==="ArrowRight") control.arrow(e.key==="ArrowRight");
});
demo.toggleAttribute("data-full",!embedded);
art.decode().then(async()=>{
  const initial=Number(new URLSearchParams(location.search).get("v"));
  style.layout=[1,2,3].includes(initial)?initial-1:0;
  controls(); setDark(dark); backend();
  requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
  addEventListener("resize",resize);
  document.fonts.ready.then(resize);
  if (!new URLSearchParams(location.search).has("canvas")) {
    try { renderer=await webGPU(fallback); await upload() } catch { fallback() }
  }
});
addEventListener("pagehide",e=>{
  if (e.persisted) return;
  control.close(); renderer?.close();
  if (photoURL) URL.revokeObjectURL(photoURL);
});
