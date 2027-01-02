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

const stage=byId("stage"),theme=byId("theme"),lights=byId("lights");
const inline=document.documentElement.dataset.host==="inline";
const handheld=matchMedia("(max-width:560px),(max-height:410px)");
const auto=matchMedia("(prefers-color-scheme:dark)");
const wallpaper=images.Summit;
if(!inline)document.body.style.backgroundImage="url("+wallpaper+")";
let savedTheme="System",defaults;
function controls(style){
  for(const input of panel.querySelectorAll("input")){
    if(input.type==="color")input.value="#"+style.accent.toString(16).padStart(6,"0");
    else{
      input.value=style[input.id];
      const labels={0:"Ultra clear",.5:"Regular",1:"Fully tinted"};
      input.previousElementSibling.textContent=input.id==="tint"?
        (labels[input.value]||Math.round(input.value*100)+"%"):input.value;
    }
  }
}
function appearance(){
  const dark=theme.value==="System"?null:theme.value==="Dark";
  document.documentElement.style.colorScheme=dark??auto.matches?"dark":"light";
  app.update({dark,window:(inline||!handheld.matches)&&!stage.classList.contains("zoomed")});
}
const app=mountMariner(stage,{
  images,image:wallpaper,globalKeys:true,renderer:query.get("renderer"),lights:true,
  blocked:()=>panel.open||manual.open||stage.hidden,
  onFrame({frame,style}){
    defaults??=style;
    lights.hidden=!frame.layout.lights;
    stage.style.borderRadius=app.root.style.borderRadius;
  },
  onAction({action}){
    if(action==="style"){
      saved=app.snapshot().style;savedTheme=theme.value;
      controls(saved);panel.showModal();
    }
  }
});
appearance();
auto.addEventListener("change",appearance);
handheld.addEventListener("change",appearance);
for(const [name,title,min,max,step] of [
  ["tint","Liquid Glass",0,1,.01],["blur","Diffusion",0,28,.5],
  ["refraction","Refraction",0,1,.01],["sidebar","Sidebar width",180,360,1],
  ["radius","Window radius",0,32,1],["response","Settle time (ms)",0,550,5]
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

panel.oninput=e=>{
  if(e.target===theme){appearance();return}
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

byId("cancel").onclick=()=>{panel.oncancel();panel.close()};
panel.oncancel=()=>{
  if(saved)app.configure(saved);
  theme.value=savedTheme;appearance();
};
panel.onclose=()=>app.focus(":style");
byId("reset").onclick=()=>{
  app.configure(defaults);controls(defaults);theme.value="System";appearance();
};
byId("copy").onclick=()=>{
  app.configure(readStyle());
  requestAnimationFrame(()=>{panel.close();copy(app.state.literal,"Style copied")});
};
const restore=byId("restore");
function hideWindow(minimized){
  app.send("suspend");stage.hidden=true;restore.hidden=false;
  restore.textContent=minimized?"Restore Photos":"Open Photos";
  restore.focus({preventScroll:true});
}
byId("close").onclick=()=>hideWindow(false);
byId("minimize").onclick=()=>hideWindow(true);
byId("zoom").onclick=()=>{stage.classList.toggle("zoomed");appearance()};
restore.onclick=()=>{stage.hidden=false;restore.hidden=true;appearance();app.focus(":toggle")};
window.addEventListener("pagehide",e=>{if(!e.persisted)app.close()});
