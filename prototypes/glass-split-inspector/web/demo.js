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
const app=mountLoom(byId("stage"),{
  images:prints,renderer:query.get("renderer"),globalKeys:true,
  blocked:()=>panel.open||manual.open,
  onAction({action}){
    if(action==="style"){
      saved=app.state.style;controls(saved);
      panel.showModal();
    }
  }
});
for(const [name,title,min,max,step] of [
  ["refraction","Refraction",0,1,.01],["blur","Blur",0,24,.1],["tint","Tint",0,.8,.005],
  ["radius","Corners",12,44,1],["spring","Spring",0,1,.01],
  ["sidebar","Sidebar",170,352,1],["inspector","Inspector",182,384,1]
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
// Touch can synthesize a click on the backdrop after the release that
// opened this dialog. Only dismiss a press that began on the backdrop.
let outside=null;
function backdrop(e){
  const b=panel.getBoundingClientRect();
  return e.target===panel&&(e.clientX<b.left||e.clientX>b.right||e.clientY<b.top||e.clientY>b.bottom);
}
panel.onpointerdown=e=>{outside=backdrop(e)?e.pointerId:null};
panel.onpointercancel=()=>{outside=null};
panel.onpointerup=e=>{
  if(outside===e.pointerId&&backdrop(e))panel.close();
  outside=null;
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
