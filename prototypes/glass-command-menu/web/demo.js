const byId=id=>document.getElementById(id);
const panel=byId("glass"),manual=byId("manual"),note=byId("message");
const query=new URLSearchParams(location.search);
let timer,saved;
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
const storage="bloodkit.chord.recent.v1";
const app=mountChord(byId("stage"),{
  images:prints,fitKeyboard:true,renderer:query.get("renderer"),globalKeys:true,autofocus:true,
  blocked:()=>panel.open||manual.open,
  onRecent(ids){
    try{localStorage.setItem(storage,JSON.stringify(ids))}catch{/* Keep recents in memory. */}
  },
  onAction({action}){
    if(action===":style"){
      saved=app.state.style;controls(saved);
      panel.showModal();
    }
  }
});
try{
  const raw=localStorage.getItem(storage);
  if(raw&&raw.length<1024)app.restore(JSON.parse(raw));
}catch{/* Start without previous commands. */}
if(query.get("mode")==="context"){
  app.context(Math.max(16,app.root.clientWidth*.21),Math.max(16,app.root.clientHeight*.22));
}else if(query.get("mode")==="idle")app.dismiss();
else if(query.has("q"))app.show(query.get("q"));
for(const [name,title,min,max,step] of [
  ["refraction","Refraction",0,1,.01],["blur","Blur",0,24,.1],["tint","Tint",0,.8,.005],
  ["radius","Corners",12,44,1],["spring","Spring",0,1,.01],["row","Row height",44,54,1],
  ["width","Palette width",300,620,1],["menu","Menu width",224,356,1]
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
panel.onclose=()=>app.focus(app.snapshot().mode==="palette"?":search":":style");
byId("reset").onclick=()=>{
  app.configure();
  requestAnimationFrame(()=>controls(app.state.style));
};
byId("copy").onclick=()=>{
  app.configure(readStyle());
  requestAnimationFrame(()=>{panel.close();copy(app.state.literal,"Style copied")});
};
window.addEventListener("pagehide",e=>{if(!e.persisted)app.close()});
