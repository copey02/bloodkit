const $=id=>document.getElementById(id);
const demo=$("demo"),art=$("art"),stage=$("stage"),safe=$("safe"),panel=$("panel"),original=art.src;
const picker=demo.querySelector(".proto-picker"),highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll("button:not(.proto-picker-replay)")];
const query=new URLSearchParams(location.search);
const defaults={tint:.08,blur:1.5,refraction:.94,elasticity:.78,padding:5,response:255,width:0};
const ranges=[
  ["refraction","Refraction",0,1,.01,"%"],["tint","Tint",0,1,.01,"%"],["blur","Blur",0,24,.5," pt"],
  ["elasticity","Elasticity",0,1,.01,"%"],["padding","Padding",2,10,.5," pt"],
  ["response","Response",0,650,5," ms"],["width","Width",0,780,4," pt"]
];
let mode=({"2":1,"3":2})[query.get("v")]??0,style={...defaults},photoURL="",revision=0,noticeTimer;
let dark=matchMedia("(prefers-color-scheme: dark)").matches;
function items() {
  return [
    {label:"Original",symbol:"photo"},
    {label:"Edits",symbol:"slider.horizontal.3",count:$("badge").checked?2:0,disabled:$("disabled").checked},
    {label:"Mono",symbol:"circle.lefthalf.filled"}
  ];
}
function hinge(rect) {
  const segments=window.viewport?.segments||window.visualViewport?.segments;
  if(segments?.length!==2) return;
  const [a,b]=Array.from(segments).sort((a,b)=>a.x-b.x||a.y-b.y);
  if(a.right<=b.left) {
    const x=a.right-rect.left-4,w=b.left-a.right+8;
    return {x:getComputedStyle(stage).direction==="rtl"?rect.width-x-w:x,y:0,w,h:rect.height};
  }
  if(a.bottom<=b.top) return {x:0,y:a.bottom-rect.top-4,w:rect.width,h:b.top-a.bottom+8};
}
const control=mountPrism(stage,{
  label:"Photo treatment",items:items(),mode,style,selected:1,hinge,dark,shortcuts:true,
  gpu:query.get("renderer")!=="canvas",grade:index=>index,speed:()=>Number($("speed").value),
  onPreview(index) { art.dataset.grade=String(index) },
  onBackend(name,error) {
    $("backend").textContent="Blood Wasm · "+name;
    demo.toggleAttribute("data-gpu",name==="WebGPU");
    if(error) console.warn("Prism fell back to Canvas",error);
  }
});
function announce(text) {
  clearTimeout(noticeTimer);$("message").textContent=text;$("message").hidden=false;
  noticeTimer=setTimeout(()=>$("message").hidden=true,2100);
}
function resize() {
  if(!embedded) demo.style.height=(window.visualViewport?.height||innerHeight)+"px";
  demo.toggleAttribute("data-short",safe.clientHeight<407);
  const side=!panel.hidden&&safe.clientWidth>=652;
  demo.toggleAttribute("data-side",side);demo.toggleAttribute("data-editor",!panel.hidden);
  stage.style.bottom=(!panel.hidden&&!side?Math.min(panel.offsetHeight+16,Math.max(0,safe.clientHeight-204))+"px":"");
  highlight.style.width=tabs[mode].offsetWidth+"px";
  highlight.style.transform="translateX("+tabs[mode].offsetLeft+"px)";
  control.update({mode});
}
function select(index) {
  mode=index;control.cancel();
  tabs.forEach((tab,i)=>{
    tab.toggleAttribute("data-active",i===index);
    if(i===index) tab.setAttribute("aria-current","true");else tab.removeAttribute("aria-current");
  });
  resize();
  try {
    const url=new URL(location.href);url.searchParams.set("v",mode+1);history.replaceState(null,"",url);
  } catch { /* Offline viewers may disallow history edits. */ }
}
function appearance(value) {
  dark=value;demo.toggleAttribute("data-dark",dark);
  $("dark").replaceChildren(symbol(dark?"sun":"moon"));
  $("dark").setAttribute("aria-pressed",String(dark));
  control.update({dark});
}
function togglePanel(show) {
  panel.hidden=!show;$("tune").setAttribute("aria-expanded",String(show));
  if(!show) $("code").hidden=true;
  resize();
}
function sync() {
  for(const [name,,,,,unit] of ranges) {
    const input=$(name),x=style[name];
    input.value=x;
    const value=unit==="%"?Math.round(x*100)+"%":name==="width"&&!x?"Auto":x+unit;
    $(name+"Value").value=value;input.setAttribute("aria-valuetext",value);
  }
  control.update({style});
  $("code").value=control.literal();
}
for(const [name,label,min,max,step] of ranges) {
  const row=document.createElement("label"),caption=document.createElement("span");
  caption.textContent=label;
  const input=document.createElement("input");
  Object.assign(input,{type:"range",id:name,min,max,step});input.setAttribute("aria-label",label);
  input.oninput=()=>{style[name]=input.valueAsNumber;sync()};
  const output=document.createElement("output");output.id=name+"Value";output.htmlFor.add(name);
  row.append(caption,input,output);$("sliders").append(row);
}
for(const id of ["badge","disabled"]) $(id).onchange=()=>control.update({items:items()});
$("tune").onclick=()=>togglePanel(panel.hidden);
$("dark").onclick=()=>appearance(!dark);
$("reset").onclick=()=>{
  style={...defaults};$("speed").value="1";$("badge").checked=true;$("disabled").checked=false;
  control.update({items:items()});sync();
};
$("copy").onclick=async()=>{
  try { await navigator.clipboard.writeText(control.literal());announce("Blood style copied") }
  catch { const code=$("code");code.hidden=false;code.focus();code.select();code.scrollIntoView({block:"nearest"}) }
};
async function showPhoto(file) {
  if(file&&!file.type.startsWith("image/")) { announce("Choose an image file");return }
  const ticket=++revision,url=file?URL.createObjectURL(file):"";
  try {
    const img=new Image();img.src=url||original;await img.decode();
    if(ticket!==revision) return;
    if(photoURL) URL.revokeObjectURL(photoURL);
    photoURL=url;
    art.alt=file?file.name:"A sunset over a wooded headland and the sea";
    art.src=img.src;$("restore").hidden=!file;
    await art.decode();
    if(ticket===revision) control.update({image:art});
  } catch { if(ticket===revision) announce("This image couldn’t be opened") }
  finally { if(url&&photoURL!==url) URL.revokeObjectURL(url) }
}
$("photos").onclick=()=>$("file").click();
$("file").onchange=e=>{if(e.target.files.length) showPhoto(e.target.files[0]);e.target.value=""};
$("restore").onclick=()=>showPhoto(null);
for(const el of demo.querySelectorAll("[data-icon]")) el.append(symbol(el.dataset.icon));
demo.ondragover=e=>{if(e.dataTransfer.types.includes("Files")) { e.preventDefault();$("drop").hidden=false }};
demo.ondragleave=e=>{if(!demo.contains(e.relatedTarget)) $("drop").hidden=true};
demo.ondrop=e=>{e.preventDefault();$("drop").hidden=true;if(e.dataTransfer.files.length) showPhoto(e.dataTransfer.files[0])};
tabs.forEach((t,i)=>t.onclick=()=>select(i));
picker.querySelector(".proto-picker-replay").onclick=()=>control.replay();
document.addEventListener("pointerdown",e=>{
  if(!panel.hidden&&[stage,demo,safe].includes(e.target)) togglePanel(false);
});
document.addEventListener("keydown",e=>{
  if(e.key==="Escape"&&!panel.hidden) {togglePanel(false);$("tune").focus();return}
  if(e.metaKey||e.altKey||e.ctrlKey||e.isComposing||e.defaultPrevented||e.target.isContentEditable||
     /^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName)) return;
  if(/^[123]$/.test(e.key)) select(Number(e.key)-1);
  if(e.key.toLowerCase()==="r"&&!e.repeat) control.replay();
});
demo.toggleAttribute("data-full",!embedded);
appearance(dark);select(mode);sync();
requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
addEventListener("resize",resize);window.visualViewport?.addEventListener("resize",resize);
document.fonts.ready.then(resize);
art.decode().then(()=>{ if(!revision) control.update({image:art}) });
addEventListener("pagehide",e=>{
  if(!e.persisted) {control.close();if(photoURL) URL.revokeObjectURL(photoURL)}
});
