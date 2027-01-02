// The photo editor is a client of mountSlider. The rail has no knowledge of
// exposure, colour temperature, the image loader or the level histogram.
Object.assign(icons,{
  clear:'<path d="M3 11a9 9 0 1 1 2 7M3 4v7h7"/>',
  saturation:'<path d="M12 2C9 6 4.7 10.6 4.7 14.7a7.3 7.3 0 0 0 14.6 0C19.3 10.6 15 6 12 2Z"/><path d="M12 10v8.8a4.3 4.3 0 0 0 4.3-4.2c0-1.1-1.7-3.4-4.3-6.5Z" fill="currentColor" stroke="none"/>',
  degrees:'<path d="M8 12.8V5a3 3 0 1 1 6 0v7.8a5.2 5.2 0 1 1-6 0ZM11 10v7m6-12h3m-3 4h2"/><circle cx="11" cy="17" r="1.8" fill="currentColor"/>',
  trim:'<path d="M8 4H4v16h4M16 4h4v16h-4M8.5 12h7"/>',
  adjust:'<circle cx="12" cy="12" r="8.5"/><path d="M12 3.5a8.5 8.5 0 0 1 0 17Z" fill="currentColor"/>',
  levels:'<path d="M3 18v-3m3.6 3V9m3.6 9V5m3.6 13v-6m3.6 6V8m3.6 10v-4" stroke-width="2.3"/>'
});
const $=id=>document.getElementById(id);
const demo=$("demo"),art=$("art"),stage=$("stage"),panel=$("panel");
const make=sliderEngine(bytes);
// What the last input was. A change made with a key lands at once.
let keys=false;
const input=byKey=>{keys=byKey;demo.toggleAttribute("data-keys",byKey)};
addEventListener("keydown",e=>{if(!/^(Shift|Alt|Meta|Control)$/.test(e.key))input(true)},true);
addEventListener("pointerdown",()=>input(false),true);
const initialPhoto=art.src;
const flat=matchMedia("(prefers-reduced-transparency: reduce)");
const contrast=matchMedia("(prefers-contrast: more)");
let dark=matchMedia("(prefers-color-scheme: dark)").matches;
let style,defaults,mode=0,rows=[],renderer,ready=false,photoURL="",revision=0,noticeTimer;
const original={enabled:1,brightness:50,start:-18,end:15,exposure:0,saturation:100,kelvin:5500,black:0,white:255};
// Start with a modest contrast adjustment, so the interval can move both ways.
const edits={...original,black:14,white:241};
const definitions=[
  [
    {key:"exposure",center:true,label:"Exposure",icon:"sun",min:-2,max:2,unit:"EV",
      display:v=>(Math.abs(v)<.005?"0.00":(v<0?"−":"+")+Math.abs(v).toFixed(2))},
    {key:"saturation",label:"Saturation",icon:"saturation",min:0,max:250,unit:"%",display:Math.round}
  ],
  [{key:"kelvin",label:"Temperature",icon:"degrees",min:3000,max:8000,steps:20,unit:"K",display:Math.round}],
  [{key:"black",other:"white",label:"Levels",icon:"levels",min:0,max:255,steps:255,gap:48,range:true,display:Math.round}],
  [{key:"start",other:"end",label:"Trim",icon:"trim",min:-30,max:30,range:true,gap:12,unit:"s",display:n=>(n<0?"−":"")+Math.abs(n).toFixed(2)},
   {key:"brightness",label:"Brightness",icon:"sun",min:0,max:100,unit:"%",display:Math.round},
   {key:"enabled",label:"Adjustments",icon:"adjust",toggle:true,display:n=>n>=.5?"On":"Off"}]
];
const ranges=[
  ["thumb","Thumb",16,34,1," pt"],["track","Track",2,14,.5," pt"],
  ["refraction","Refraction",0,1,.01,"%"],["tint","Tint",0,1,.01,"%"],["blur","Blur",.5,20,.5," pt"],
  ["elasticity","Elasticity",0,1,.01,"%"],["response","Response",0,650,5," ms"]
];
let grade=[];
function adjust(){
  const {exposure,saturation,kelvin,black,white,brightness}=edits.enabled>=.5?edits:original;
  const gain=2**(exposure/2)*255/(white-black),sat=saturation/100,warm=(kelvin-5500)/2500;
  const offset=-black/(white-black)+(brightness-50)*.0045;
  const weights=[.2126,.7152,.0722],tint=[1+warm*.27,1-Math.abs(warm)*.045,1-warm*.33];
  const svg=[];
  grade=[];
  for(let c=0;c<3;c++){
    const row=weights.map((w,i)=>((1-sat)*w+(i===c?sat:0))*gain*tint[c]);
    grade.push(...row,offset);
    svg.push(...row,0,offset);
  }
  $("matrix").setAttribute("values",[...svg,0,0,0,1,0].join(" "));
}
function announce(text){
  clearTimeout(noticeTimer);$("message").textContent=text;
  $("message").toggleAttribute("data-still",keys);$("message").hidden=false;
  noticeTimer=setTimeout(()=>$("message").hidden=true,1800);
}
function backend(){
  $("backend").textContent="Blood Wasm · "+(ready?"WebGPU":"Canvas");
  demo.toggleAttribute("data-gpu",ready);
}
function redraw(){for(const r of rows)r.control?.draw()}
function fallback(){
  ready=false;renderer?.close();renderer=null;backend();redraw();
}
async function upload(){
  const active=renderer;
  if(!active)return;
  try{
    if(await active.upload(art)&&active===renderer){ready=true;backend();redraw()}
  }catch{if(active===renderer)fallback()}
}
function showPhoto(file){
  const ticket=++revision;
  if(file&&!file.type.startsWith("image/")){announce("Choose an image file");return}
  const img=new Image(),url=file?URL.createObjectURL(file):"";
  img.src=url||initialPhoto;
  img.decode().then(async()=>{
    if(ticket!==revision){if(url)URL.revokeObjectURL(url);return}
    if(photoURL)URL.revokeObjectURL(photoURL);
    photoURL=url;ready=false;backend();
    art.alt=file?file.name:"A sunset over a wooded headland and the sea";
    art.src=img.src;$("restore").hidden=!file;
    await art.decode();
    if(ticket!==revision)return;
    histogram=sampleHistogram();resize();upload();
  }).catch(()=>{
    if(url)URL.revokeObjectURL(url);
    if(ticket===revision)announce("This image couldn’t be opened");
  });
}

// The histogram describes the source, so the user can see which tones a
// change will clip. Sample once on load and shade the selected bins on drag.
let histogram;
function sampleHistogram(){
  const c=document.createElement("canvas"),g=c.getContext("2d");
  c.width=192;c.height=192;
  g.imageSmoothingEnabled=false;g.drawImage(art,0,0,192,192);
  const rgba=g.getImageData(0,0,192,192).data,bins=new Float32Array(80);
  for(let i=0;i<rgba.length;i+=4){
    if(rgba[i+3]<32)continue;
    const luma=(54*rgba[i]+183*rgba[i+1]+19*rgba[i+2])>>8;
    bins[(luma*80)>>8]++;
  }
  const peak=Math.max(1,...bins);
  return bins.map(v=>Math.sqrt(v/peak));
}
function bars(canvas,f){
  if(!histogram)return;
  const scale=Math.min(devicePixelRatio||1,3);
  const w=Math.round(f.travel*scale),h=Math.round(48*scale);
  if(canvas.width!==w||canvas.height!==h){canvas.width=w;canvas.height=h}
  canvas.style.marginInline=f.inset+"px";
  canvas.style.width=f.travel+"px";
  const g=canvas.getContext("2d"),pitch=w/histogram.length;
  g.clearRect(0,0,w,h);
  const fill=`rgba(${railColor(f.style.accent,dark)},.92)`;
  for(let i=0;i<histogram.length;i++){
    const t=(i+.5)/histogram.length;
    const active=t>=f.low/255&&t<=f.high/255;
    g.fillStyle=active?fill:dark?"#ffffff66":"#0c183e66";
    const height=Math.round(histogram[i]*h);
    g.fillRect(Math.round((f.rtl?histogram.length-1-i:i)*pitch),h-height,Math.max(1,Math.round(pitch-scale)),height);
  }
}

function node(tag,cls){
  const el=document.createElement(tag);el.className=cls;return el;
}
function makeRow(def){
  const wrap=node("div","adjustment"),title=node("div","readout");
  const name=node("strong",""),value=node("output",""),fine=node("span","fine");
  const host=node("div","host"),distribution=node("canvas","distribution");
  name.textContent=def.label;fine.textContent="Fine";fine.hidden=true;
  value.setAttribute("aria-hidden","true");
  title.append(symbol(def.icon,18),name,fine,value);wrap.append(title);
  if(def.toggle)wrap.classList.add("switch-row");
  if(def.key==="black"){distribution.setAttribute("aria-hidden","true");wrap.append(distribution)}
  wrap.append(host);
  if(mode===1){
    const scale=node("div","scale");
    scale.setAttribute("aria-hidden","true");
    for(const n of [3000,4250,5500,6750,8000]){
      const mark=node("span","");mark.textContent=n;scale.append(mark);
    }
    wrap.append(scale);
  }
  stage.append(wrap);
  const hardware=node("canvas",""),software=node("canvas","");
  hardware.setAttribute("aria-hidden","true");software.setAttribute("aria-hidden","true");
  const cpu=canvasGlass(software),row={def,rect:null};
  function paint(rail,f) {
    fine.hidden=!f.fine;
    if(!art.naturalWidth)return;
    if(def.key==="black")bars(distribution,f);
    if(!row.rect){
      const r=rail.getBoundingClientRect(),b=art.getBoundingClientRect();
      const fit=Math.max(b.width/art.naturalWidth,b.height/art.naturalHeight);
      const w=fit*art.naturalWidth,h=fit*art.naturalHeight;
      row.rect=[(r.left-b.left+(w-b.width)/2)/w,(r.top-b.top+(h-b.height)/2)/h,1/w,1/h];
    }
    const canvas=ready?hardware:software;
    if(canvas.parentNode!==rail){rail.querySelector("canvas")?.remove();rail.prepend(canvas)}
    const args=[f,row.rect,Math.min(3,devicePixelRatio||1),dark,grade,flat.matches||contrast.matches,def.center?-1:def.range?0:def.steps||0];
    if(ready){
      try{renderer.draw(hardware,...args)}catch{fallback()}
    }else cpu(art,...args);
  }
  const unit=node("span","unit");
  unit.textContent=def.unit||"";
  const number=document.createTextNode("");
  value.append(number,unit);
  const format=n=>def.display(n)+(def.unit?" "+def.unit:"");
  row.control=mountSlider(make,host,{
    spec:{...def,low:edits[def.key],high:edits[def.other]},style,
    label:def.key==="start"?"Trim start":def.range?"Black point":def.label,upperLabel:def.key==="start"?"Trim end":"White point",
    speed:()=>Number($("speed").value),format,paint,
    onInput(f){
      edits[def.key]=f.low;
      if(def.range)edits[def.other]=f.high;
      number.data=def.range?def.display(f.low)+" – "+def.display(f.high):String(def.display(f.low));
      adjust();
      for(const r of rows)if(r!==row)r.control.draw();
    }
  });
  return row;
}

const picker=document.querySelector(".proto-picker");
const highlight=picker.querySelector(".proto-picker-highlight");
const tabs=[...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
function moveHighlight(still=true){
  highlight.toggleAttribute("data-still",still);
  const t=tabs[mode];
  highlight.style.width=t.offsetWidth+"px";highlight.style.transform="translateX("+t.offsetLeft+"px)";
}
function resize(tabsToo=true){
  if(!embedded)demo.style.height=innerHeight+"px";
  demo.toggleAttribute("data-short",demo.clientHeight<418);
  const segments=window.viewport?.segments||window.visualViewport?.segments;
  if(segments?.length===2){
    const pane=[...segments].sort((a,b)=>b.y-a.y||a.x-b.x)[0];
    stage.style.left=pane.x+pane.width/2+"px";
    stage.style.width=Math.min(406,pane.width-32)+"px";
  }else{stage.style.left="";stage.style.width=""}
  if(tabsToo)moveHighlight();
  for(const row of rows){row.rect=null;row.control.resize(style)}
  const bottom=demo.getBoundingClientRect().bottom-stage.getBoundingClientRect().top;
  demo.style.setProperty("--panel-bottom",(demo.clientWidth>=1010?14:Math.ceil(bottom)+10)+"px");
}
function activate(next){
  if(next<0||next>=tabs.length)return;
  const still=keys||next===mode;
  for(const r of rows)r.control.close();
  rows=[];stage.replaceChildren();mode=next;
  stage.toggleAttribute("data-ruler",mode===1);
  tabs.forEach((t,i)=>{
    t.toggleAttribute("data-active",i===mode);
    if(i===mode)t.setAttribute("aria-current","true");else t.removeAttribute("aria-current");
  });
  try{
    const url=new URL(location.href);url.searchParams.set("v",mode+1);
    history.replaceState(null,"",url);
  }catch{ /* Sandboxed viewers can block replacing the URL. */ }
  for(const def of definitions[mode])rows.push(makeRow(def));
  if(!style){
    defaults=Object.fromEntries(Object.entries(rows[0].control.frame.style).map(([k,n])=>[k,+n.toFixed(3)]));
    style={...defaults};
  }
  resize(false);moveHighlight(still);
}
function setDark(value){
  dark=value;demo.toggleAttribute("data-dark",dark);
  $("dark").setAttribute("aria-pressed",String(dark));
  $("dark").replaceChildren(symbol(dark?"sun":"moon"));redraw();
}
function togglePanel(visible){
  panel.toggleAttribute("data-still",keys);panel.hidden=!visible;
  $("tune").setAttribute("aria-expanded",String(visible));
  if(!visible)$("code").hidden=true;
}
function sync(){
  const i=[0,.5,1].indexOf(style.tint);
  $("clarity").selectedIndex=i>=0&&style.blur===[.5,7,4][i]?i:3;
  for(const [name,,,,,unit] of ranges){
    const slider=$(name),n=style[name];
    slider.value=n;
    const value=unit==="%"?Math.round(n*100)+"%":n+unit;
    $(name+"Value").value=value;slider.setAttribute("aria-valuetext",value);
  }
  $("accent").value="#"+style.accent.toString(16).padStart(6,"0");
  for(const row of rows)row.control.resize(style);
  $("code").value=rows[0].control.literal();
}
function controls(){
  $("clarity").onchange=()=>{
    const i=$("clarity").selectedIndex;
    Object.assign(style,{tint:[0,.5,1][i],blur:[.5,7,4][i]});sync();
  };
  for(const [name,text,min,max,step] of ranges){
    const row=node("label",""),caption=node("span",""),input=node("input",""),out=node("output","");
    caption.textContent=text;
    Object.assign(input,{type:"range",id:name,min,max,step});
    input.setAttribute("aria-label",text);
    out.id=name+"Value";out.htmlFor.add(name);
    input.oninput=()=>{style[name]=input.valueAsNumber;sync()};
    row.append(caption,input,out);$("sliders").append(row);
  }
  $("accent").oninput=e=>{style.accent=parseInt(e.target.value.slice(1),16);sync()};
  sync();
}
$("tune").onclick=()=>togglePanel(panel.hidden);
$("dark").onclick=()=>setDark(!dark);
$("photos").onclick=()=>$("file").click();
$("file").onchange=e=>{if(e.target.files.length)showPhoto(e.target.files[0]);e.target.value=""};
$("restore").onclick=()=>showPhoto(null);
$("clear").onclick=()=>{
  for(const r of rows)r.control.cancel();
  Object.assign(edits,original);adjust();
  for(const r of rows)r.control.reset(original[r.def.key],original[r.def.other],keys);
  announce("Adjustments reset");
};
$("reset").onclick=()=>{style={...defaults};$("speed").value="1";sync()};
$("copy").onclick=async()=>{
  try{await navigator.clipboard.writeText(rows[0].control.literal());announce("Blood style copied")}
  catch{const code=$("code");code.hidden=false;code.focus();code.select();code.scrollIntoView({block:"nearest"})}
};
for(const el of document.querySelectorAll("[data-icon]"))el.append(symbol(el.dataset.icon));
demo.ondragover=e=>{if(e.dataTransfer.types.includes("Files")){e.preventDefault();$("drop").hidden=false}};
demo.ondragleave=e=>{if(!demo.contains(e.relatedTarget))$("drop").hidden=true};
demo.ondrop=e=>{e.preventDefault();$("drop").hidden=true;if(e.dataTransfer.files.length)showPhoto(e.dataTransfer.files[0])};
document.addEventListener("pointerdown",e=>{
  if(!panel.hidden&&![panel,$("tune"),stage,picker].some(x=>x.contains(e.target)))togglePanel(false);
},true);
tabs.forEach((t,i)=>t.onclick=()=>activate(i));
function replay(){rows[0]?.control.replay()}
picker.querySelector(".proto-picker-replay").onclick=replay;
document.addEventListener("keydown",e=>{
  if(e.key==="Escape"&&!panel.hidden){togglePanel(false);$("tune").focus();return}
  if(e.metaKey||e.altKey||e.ctrlKey||e.shiftKey||e.isComposing||e.target.isContentEditable||(!e.target.closest('.glass-slider')&&/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName)))return;
  if(/^[1234]$/.test(e.key))activate(Number(e.key)-1);
  else if(e.key==="ArrowRight"||e.key==="ArrowLeft")activate((mode+(e.key==="ArrowRight"?1:3))%4);
  else if(e.key.toLowerCase()==="r"&&!e.repeat)replay();
});
demo.toggleAttribute("data-full",!embedded);
setDark(dark);backend();adjust();
const initial=Number(new URLSearchParams(location.search).get("v"));
activate([1,2,3,4].includes(initial)?initial-1:0);controls();
requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
// Names for controls without a caption. The first waits, its neighbors do not.
const tip=$("tip");
let tipOwner=null,tipTimer,tipEnd=-1e9;
const caption=el=>el&&el.getAttribute("aria-expanded")!=="true"&&(el.matches(".tool,.proto-picker-replay"))?el.getAttribute("aria-label"):"";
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
  tip.style.left=x+"px";tip.style.top=r.bottom-host.top+8+"px";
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
addEventListener("resize",()=>{hideTip();resize()});
for(const pref of [contrast,flat])pref.addEventListener("change",redraw);
document.fonts.ready.then(resize);
art.decode().then(async()=>{
  histogram=sampleHistogram();resize();
  if(location.search.includes("canvas"))return;
  try{renderer=await webGPU(fallback);await upload()}catch{fallback()}
});
addEventListener("pagehide",e=>{
  if(e.persisted)return;
  for(const r of rows)r.control.close();
  renderer?.close();if(photoURL)URL.revokeObjectURL(photoURL);
});
