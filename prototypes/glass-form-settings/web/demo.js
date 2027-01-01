const byId=id=>document.getElementById(id);
const panel=byId("glass"),manual=byId("manual"),note=byId("message");
const query=new URLSearchParams(location.search);
let timer,saved;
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
const app=mountLedger(byId("stage"),{
  image:summit,globalKeys:true,renderer:query.get("renderer"),
  blocked:()=>panel.open||manual.open,
  onAction({action}){
    if(action==="style"){
      saved=app.state.finish.style;controls(saved);
      panel.showModal();
    }
  }
});
let defaults;
requestAnimationFrame(()=>{defaults=app.state.finish.style});
for(const [name,title,min,max,step] of [
  ["refraction","Refraction",0,1,.01],["blur","Blur",0,24,.1],["tint","Tint",0,.8,.005],
  ["thumb","Thumb",18,30,.5],["track","Track",3,12,.5],
  ["elasticity","Stretch",0,1,.01],["response","Settle (ms)",0,650,5],
  ["width","Width",288,610,1],["radius","Radius",12,44,1]
]){
  const label=document.createElement("label"),field=document.createElement("input");
  Object.assign(field,{type:"range",id:name,min,max,step});
  const output=document.createElement("output");
  output.setAttribute("for",name);output.setAttribute("aria-hidden","true");
  label.htmlFor=name;
  label.append(title,output,field);
  byId("sliders").append(label);
}
const accent=document.createElement("input"),label=document.createElement("label");
accent.id="accent";accent.type="color";label.htmlFor="accent";label.append("Accent",accent);byId("sliders").append(label);
function readStyle(){
  const style={};
  for(const f of panel.querySelectorAll("input"))style[f.id]=f.type==="range"?+f.value:parseInt(f.value.slice(1),16);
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
panel.onclose=()=>app.focus(":style");
byId("reset").onclick=()=>{
  app.configure(defaults);
  requestAnimationFrame(()=>controls(app.state.finish.style));
};
byId("copy").onclick=()=>{
  app.configure(readStyle());
  requestAnimationFrame(()=>{panel.close();copy(app.state.literal,"Style copied")});
};
window.addEventListener("pagehide",e=>{if(!e.persisted)app.close()});
