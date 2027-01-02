const byId=id=>document.getElementById(id);
const panel=byId("glass"),manual=byId("manual"),note=byId("message");
const query=new URLSearchParams(location.search);
let timer,began;
// Keys land at once. The mouse lets things move.
const trip=byId("trip"),input=byKey=>{trip.toggleAttribute("data-keys",byKey);trip.toggleAttribute("data-still",byKey)};
addEventListener("keydown",()=>input(true),true);
addEventListener("pointerdown",e=>{began=e.target;input(false)},true);
addEventListener("pointermove",e=>{if(e.pointerType==="mouse"&&(e.movementX||e.movementY))trip.removeAttribute("data-keys")},true);
async function copy(text,confirmation){
  try{
    await navigator.clipboard.writeText(text);
    note.textContent=confirmation;note.hidden=false;
    clearTimeout(timer);timer=setTimeout(()=>note.hidden=true,1600);
  }catch{
    const field=manual.querySelector("textarea");
    field.value=text;manual.showModal();field.focus();field.select();
  }
}
function controls(style){
  for(const input of panel.querySelectorAll("input")){
    if(input.type==="color")input.value="#"+style.accent.toString(16).padStart(6,"0");
    else{
      input.value=style[input.id];
      input.previousElementSibling.textContent=input.value;
    }
  }
}
const app=mountModal(byId("stage"),{
  images:photos,renderer:query.get("renderer"),globalKeys:true,inline:INLINE_MODE,
  blocked:()=>panel.open||manual.open,
  onCommand({action}){
    clearTimeout(timer);
    note.hidden=action!=="unsaved";
    if(!note.hidden){
      note.textContent="Unsaved changes. Cancel discards changes.";
      timer=setTimeout(()=>note.hidden=true,2600);
    }
    if(action==="style"){
      controls(app.state.finish.style);
      panel.showModal();
    }
  }
});
if(query.has("popover")){
  app.dismiss();
  app.inspect(byId("stage").clientWidth * .75,54);
}
if(query.has("alert"))app.confirm();
if(query.has("large"))app.send("expand","",1);
for(const [name,title,min,max,step] of [
  ["width","Sheet width",288,520,1],["radius","Corner radius",16,20,1],
  ["refraction","Refraction",0,1,.01],["blur","Diffusion",0,24,.1],["tint","Ultra clear · Regular · Fully tinted",0,1,.01],["response","Spring response",.12,.8,.01]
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
  for(const f of panel.querySelectorAll("input"))style[f.id]=f.type==="range"?+f.value:parseInt(f.value.slice(1),16);
  return style;
}
panel.oninput=()=>{
  const style=readStyle();controls(style);app.configure(style);
};
panel.onclick=e=>{
  // A press that began on a slider never closes it, wherever it ends.
  if(e.target===panel&&began===panel&&e.detail){
    const b=panel.getBoundingClientRect();
    if(e.clientX<b.left||e.clientX>b.right||e.clientY<b.top||e.clientY>b.bottom)panel.close();
  }
};
byId("done").onclick=()=>panel.close();
panel.onclose=()=>app.focus("style");
byId("reset").onclick=()=>{
  app.configure();
  requestAnimationFrame(()=>controls(app.state.finish.style));
};
byId("copy").onclick=()=>{
  const style=app.state.literal;
  panel.close();copy(style,"Style copied");
};
window.addEventListener("pagehide",e=>{if(!e.persisted)app.close()});
