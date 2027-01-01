const byId=id=>document.getElementById(id);
const panel=byId("glass"),manual=byId("manual"),note=byId("message");
const query=new URLSearchParams(location.search);
let timer,saved,sessionOnly=false;
async function copy(text,confirmation){
  try{
    await navigator.clipboard.writeText(text);
    feedback(confirmation);
  }catch{
    const field=manual.querySelector("textarea");
    field.value=text;manual.showModal();field.focus();field.select();
  }
}
function controls(style){
  for(const input of panel.querySelectorAll("input")){
    input.value=style[input.id];
    input.previousElementSibling.textContent=input.value;
  }
}
function feedback(message){
  note.textContent=message;note.hidden=false;
  clearTimeout(timer);timer=setTimeout(()=>note.hidden=true,1800);
}
const app=mountOpal(byId("stage"),{
  image:pond,renderer:query.get("renderer"),
  blocked:()=>panel.open||manual.open,
  onSwatches(values){
    try{
      localStorage.setItem("bloodkit.opal.palette.v1",JSON.stringify(values));
      sessionOnly=false;
    }catch{sessionOnly=true}
  },
  onAction({action,css,message}){
    if(action==="copy")copy(css,"Color copied");
    if(action==="palette"&&sessionOnly)feedback("Palette updated for this session only");
    else if(action==="palette"||action==="contrast"||message.startsWith("Adjusted")||action==="full")feedback(message);
    if(action==="style"){
      saved=app.state.style;controls(saved);
      panel.showModal();
    }
  }
});
try{
  const raw=localStorage.getItem("bloodkit.opal.palette.v1");
  if(raw!==null&&raw.length<2048){
    const swatches=JSON.parse(raw);
    if(Array.isArray(swatches))app.replace({...app.snapshot().model,swatches});
  }
}catch{feedback("Using the starter palette")}
for(const [name,title,min,max,step] of [
  ["refraction","Refraction",0,1,.01],["blur","Blur",0,24,.1],["tint","Tint",0,.8,.005],
  ["radius","Corners",12,44,1],["response","Settle (ms)",0,650,5],
  ["width","Width",284,480,1],["loupe","Loupe",40,92,1],["zoom","Magnification",1,5,.1]
]){
  const label=document.createElement("label"),field=document.createElement("input");
  Object.assign(field,{type:"range",id:name,min,max,step});
  const output=document.createElement("output");
  output.setAttribute("for",name);output.setAttribute("aria-hidden","true");
  label.htmlFor=name;
  label.append(title,output,field);
  byId("sliders").append(label);
}
function readStyle(){
  const style={};
  for(const f of panel.querySelectorAll("input"))style[f.id]=+f.value;
  return style;
}
panel.oninput=()=>{
  const style=readStyle();controls(style);app.configure(style);
};
panel.onclick=e=>{
  if(e.target===panel){
    const b=panel.getBoundingClientRect();
    if(e.clientX<b.left||e.clientX>b.right||e.clientY<b.top||e.clientY>b.bottom)panel.close();
  }
};
byId("done").onclick=()=>panel.close();
panel.oncancel=()=>{if(saved)app.configure(saved)};
panel.onclose=()=>app.focus("style");
byId("reset").onclick=()=>{
  app.configure();
  requestAnimationFrame(()=>controls(app.state.style));
};
byId("copy").onclick=()=>{
  app.configure(readStyle());
  requestAnimationFrame(()=>{panel.close();copy(app.state.literal,"Style copied")});
};
window.addEventListener("pagehide",e=>{if(!e.persisted)app.close()});
