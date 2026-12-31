const $=id=>document.getElementById(id);
const demo=$("demo"), art=$("art"), stage=$("stage"), panel=$("panel");
const make=segmentEngine(bytes);
const createCanvas=()=>{
  const c=document.createElement("canvas");c.setAttribute("aria-hidden","true");return c;
};
const hardware=createCanvas(),software=createCanvas(),drawCPU=canvasGlass(software);
const picker=document.querySelector(".proto-picker");
const highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
const contrast=matchMedia("(prefers-contrast: more)");
const flat=matchMedia("(prefers-reduced-transparency: reduce)");
const initialPhoto=art.src;
const choices=["Original","Vivid","Mono"].map(name=>({name,icon:size=>symbol(name.toLowerCase(),size)}));
let dark=matchMedia("(prefers-color-scheme: dark)").matches;
let choice=0,mode=0,component,style,defaults,renderer,ready=false,grade=0,photoURL="",revision=0;
let coordinates,noticeTimer;
const ranges=[
  ["refraction","Refraction",0,1,.01,"%"],["tint","Tint",0,1,.01,"%"],["blur","Blur",.5,24,.5," pt"],
  ["elasticity","Elasticity",0,1,.01,"%"],["padding","Padding",2,10,.5," pt"],
  ["radius","Radius",4,40,1," pt"],["response","Response",0,650,5," ms"]
];
function announce(text) {
  clearTimeout(noticeTimer);$("message").textContent=text;$("message").hidden=false;
  noticeTimer=setTimeout(()=>$("message").hidden=true,2200);
}
function markBackend(){
  $("backend").textContent="Blood Wasm · "+(ready?"WebGPU":"Canvas");
  demo.toggleAttribute("data-gpu",ready);
}
function fallback(){
  ready=false;renderer?.close();renderer=null;markBackend();component?.draw();
}
async function upload(){
  const active=renderer;
  if(!active)return;
  try {
    if(await active.upload(art)&&active===renderer){
      ready=true;markBackend();component?.draw();
    }
  } catch {if(active===renderer)fallback()}
}
function paint(rail,f) {
  if(!art.naturalWidth||!f.width)return;
  // Both renderers sample the exact object-fit:cover crop under the control.
  if(!coordinates){
    const r=rail.getBoundingClientRect(),box=art.getBoundingClientRect();
    const fit=Math.max(box.width/art.naturalWidth,box.height/art.naturalHeight);
    const w=fit*art.naturalWidth,h=fit*art.naturalHeight;
    coordinates=[(r.left-box.left+(w-box.width)/2)/w,(r.top-box.top+(h-box.height)/2)/h,1/w,1/h];
  }
  const canvas=ready?hardware:software;
  if(canvas.parentNode!==rail){rail.querySelector("canvas")?.remove();rail.prepend(canvas)}
  const scale=Math.min(3,devicePixelRatio||1), opaque=flat.matches||contrast.matches;
  if(ready) {
    try {renderer.draw(f,coordinates,scale,dark,grade,opaque)}
    catch {fallback()}
  } else drawCPU(art,f,coordinates,scale,dark,grade,opaque);
}
function showPhoto(file) {
  const ticket=++revision;
  if(file&&!file.type.startsWith("image/")){announce("Choose an image file");return}
  const img=new Image();
  const url=file?URL.createObjectURL(file):"";
  img.src=url||initialPhoto;
  img.decode().then(async()=>{
    if(ticket!==revision){if(url)URL.revokeObjectURL(url);return}
    if(photoURL)URL.revokeObjectURL(photoURL);
    photoURL=url;ready=false;markBackend();
    art.alt=file?file.name:"A sunset over a wooded headland and the sea";
    art.src=img.src;$("restore").hidden=!file;
    await art.decode();
    if(ticket!==revision)return;
    coordinates=null;component.draw();upload();
  }).catch(()=>{
    if(url&&url!==photoURL)URL.revokeObjectURL(url);
    if(ticket===revision)announce("This image couldn’t be opened");
  });
}
function moveHighlight(){
  const t=tabs[mode];
  highlight.style.width=t.offsetWidth+"px";highlight.style.transform="translateX("+t.offsetLeft+"px)";
}
function measure(){
  return {available:Math.max(0,demo.clientWidth-40)};
}
function updateBounds(){
  coordinates=null;
  if(!embedded)demo.style.height=innerHeight+"px";
  const short=demo.clientHeight<405;
  demo.toggleAttribute("data-short",short);
  demo.style.setProperty("--panel-bottom",short?"10px":Math.round(demo.clientHeight*.13+(mode===2&&demo.clientWidth<400?86:72))+"px");
  moveHighlight();
  component?.resize(style);
}
function activate(next) {
  if(next<0||next>=tabs.length)return;
  mode=next;coordinates=null;component?.close();component=null;
  tabs.forEach((t,i)=>{
    t.toggleAttribute("data-active",i===mode);
    if(i===mode)t.setAttribute("aria-current","true");else t.removeAttribute("aria-current");
  });
  updateBounds();
  try {
    const url=new URL(location.href);
    url.searchParams.set("v",mode+1);
    history.replaceState(null,"",url);
  } catch { /* A sandboxed preview may disallow URL changes. */ }
  component=mountSegments(make,stage,{
    items:choices, mode, choice, style, label:"Photo treatment", measure, paint,
    onPreview(index){grade=index;art.dataset.grade=String(index)},
    onChange(index){choice=index},
    speed:()=>Number($("speed").value)
  });
  if(!style) {
    defaults=Object.fromEntries(Object.entries(component.frame.style).map(([k,n])=>[k,+n.toFixed(3)]));
    style={...defaults};
  }
}
function setDark(value){
  dark=value;demo.toggleAttribute("data-dark",value);
  $("dark").setAttribute("aria-pressed",String(value));
  $("dark").replaceChildren(symbol(value?"sun":"moon"));
  component?.draw();
}
function togglePanel(show) {
  panel.hidden=!show;
  $("tune").setAttribute("aria-expanded",String(show));
  if(!show)$("code").hidden=true;
}
function sync(){
  for(const [name,,,,,unit] of ranges){
    const slider=$(name),x=style[name];
    slider.value=x;
    const value=unit==="%"?Math.round(x*100)+"%":x+unit;
    $(name+"Value").value=value;
    slider.setAttribute("aria-valuetext",value);
  }
  coordinates=null;component.resize(style);
  $("code").value=component.literal();
}
function controls(){
  for(const [name,label,min,max,step] of ranges){
    const row=document.createElement("label");
    const caption=document.createElement("span");
    caption.textContent=label;
    const input=document.createElement("input");
    Object.assign(input,{type:"range",id:name,min,max,step});
    input.setAttribute("aria-label",label);
    input.oninput=()=>{style[name]=input.valueAsNumber;sync()};
    const output=document.createElement("output");
    output.id=name+"Value";output.htmlFor.add(name);
    row.append(caption,input,output);$("sliders").append(row);
  }
  sync();
}
$("tune").onclick=()=>togglePanel(panel.hidden);
$("dark").onclick=()=>setDark(!dark);
$("photos").onclick=()=>$("file").click();
$("file").onchange=e=>{if(e.target.files.length)showPhoto(e.target.files[0]);e.target.value=""};
$("restore").onclick=()=>showPhoto(null);
$("reset").onclick=()=>{style={...defaults};$("speed").value="1";sync()};
$("copy").onclick=async()=>{
  try {await navigator.clipboard.writeText(component.literal());announce("Blood style copied")}
  catch { const code=$("code");code.hidden=false;code.focus();code.select();code.scrollIntoView({block:"nearest"}) }
};
for(const el of document.querySelectorAll("[data-icon]"))el.append(symbol(el.dataset.icon));
demo.ondragover=e=>{if(e.dataTransfer.types.includes("Files")){e.preventDefault();$("drop").hidden=false}};
demo.ondragleave=e=>{if(!demo.contains(e.relatedTarget))$("drop").hidden=true};
demo.ondrop=e=>{e.preventDefault();$("drop").hidden=true;if(e.dataTransfer.files.length)showPhoto(e.dataTransfer.files[0])};
document.addEventListener("pointerdown",e=>{
  if(!panel.hidden&&![panel,$("tune"),stage,picker].some(x=>x.contains(e.target)))togglePanel(false);
},true);
tabs.forEach((t,i)=>t.onclick=()=>activate(i));
picker.querySelector(".proto-picker-replay").onclick=()=>component?.replay();
document.addEventListener("keydown",e=>{
  if(e.key==="Escape"&&!panel.hidden){togglePanel(false);$("tune").focus();return}
  if(e.metaKey||e.altKey||e.ctrlKey||e.isComposing||e.target.isContentEditable||/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName))return;
  if(/^[123]$/.test(e.key))activate(Number(e.key)-1);
  else if(e.key==="ArrowRight"||e.key==="ArrowLeft")activate((mode+(e.key==="ArrowRight"?1:2))%3);
  else if(e.key.toLowerCase()==="r"&&!e.repeat)component?.replay();
});
demo.toggleAttribute("data-full",!embedded);
setDark(dark);markBackend();updateBounds();
const initial=Number(new URLSearchParams(location.search).get("v"));
activate([1,2,3].includes(initial)?initial-1:0);controls();
requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
addEventListener("resize",updateBounds);
for (const pref of [contrast,flat])pref.addEventListener("change",()=>component.draw());
document.fonts.ready.then(updateBounds);
art.decode().then(async()=>{
  updateBounds();
  try {renderer=await webGPU(hardware,fallback);await upload()}catch{fallback()}
});
addEventListener("pagehide",e=>{
  if(e.persisted)return;
  component.close();renderer?.close();if(photoURL)URL.revokeObjectURL(photoURL);
});
