const byId=id=>document.getElementById(id);
const panel=byId("glass"),manual=byId("manual"),note=byId("message");
const query=new URLSearchParams(location.search);
let timer,restore="style";
async function copy(text,confirmation){
  try{
    await navigator.clipboard.writeText(text);
    note.textContent=confirmation;note.hidden=false;
    clearTimeout(timer);timer=setTimeout(()=>note.hidden=true,1600);
  }catch{
    const field=manual.querySelector("textarea");
    restore=confirmation==="Rows copied"?"copy":"style";
    byId("copyTitle").textContent=restore==="copy"?"Copy selected rows":"Copy Blood style";
    field.value=text;manual.showModal();field.focus();field.select();
  }
}
function controls(style){
  for(const input of panel.querySelectorAll("input")){
    if(input.type==="checkbox")input.checked=style.compact;
    else if(input.type==="color")input.value="#"+style.accent.toString(16).padStart(6,"0");
    else{
      input.value=style[input.id];
      input.previousElementSibling.textContent=input.value;
    }
  }
}
const app=mountCairn(byId("stage"),{
  background:photos.Summit,atlas:photos.Trails,renderer:query.get("renderer"),
  blocked:()=>panel.open||manual.open,
  onCopy(text){copy(text,"Rows copied")},
  onChange({action}){
    if(action==="style"){
      controls(app.state.finish.style);
      panel.showModal();
    }
  }
});
for(const [name,title,min,max,step] of [
  ["refraction","Refraction",0,1,.01],["blur","Blur",0,22,.1],["tint","Tint",0,.85,.01],
  ["radius","Radius",6,34,1],["glow","Glow",0,1,.01],["response","Settle (ms)",0,650,5]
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
  for(const f of panel.querySelectorAll("input"))style[f.id]=f.type==="checkbox"?f.checked:f.type==="range"?+f.value:parseInt(f.value.slice(1),16);
  return style;
}
panel.oninput=()=>{
  const style=readStyle();controls(style);app.configure(style);
};
// The opening touch can dispatch its click to the newly visible backdrop.
// Dismiss only a gesture that both starts and ends outside the sheet.
let outside=null;
function onBackdrop(e){
  const b=panel.getBoundingClientRect();
  return e.target===panel&&(e.clientX<b.left||e.clientX>b.right||e.clientY<b.top||e.clientY>b.bottom);
}
panel.onpointerdown=e=>{outside=e.isPrimary&&e.button===0&&onBackdrop(e)?e.pointerId:null};
panel.onpointercancel=()=>{outside=null};
panel.onpointerup=e=>{
  if(e.pointerId===outside&&onBackdrop(e))panel.close();
  outside=null;
};
byId("done").onclick=()=>panel.close();
panel.onclose=()=>{if(!manual.open)app.focus("style")};
manual.onclose=()=>app.focus(restore);
byId("reset").onclick=()=>{
  app.configure();
  requestAnimationFrame(()=>controls(app.state.finish.style));
};
byId("copy").onclick=()=>{
  app.configure(readStyle());
  requestAnimationFrame(()=>{panel.close();copy(app.state.literal,"Style copied")});
};
window.addEventListener("pagehide",e=>{if(!e.persisted)app.close()});
