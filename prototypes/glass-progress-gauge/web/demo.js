const byId=id=>document.getElementById(id);
const panel=byId("glass"),manual=byId("manual"),note=byId("message");
const query=new URLSearchParams(location.search);
let timer;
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
const theme=byId("theme"),clarity=byId("clarity"),seek=byId("seek");
theme.selectedIndex=+matchMedia("(prefers-color-scheme:dark)").matches;
const presets=[{tint:0,blur:0.5},{tint:.34,blur:7},{tint:.8,blur:19}];
const appearance=()=>({light:theme.value==="Light",...presets[clarity.selectedIndex]});
const app=mountHalo(byId("stage"),{
  style:appearance(),
  onFrame({frame}){
    const value=frame.targets.find(t=>t.id==="total")?.number;
    if(value==null)return;
    seek.value=Math.round(value*100);
    byId("percent").value=seek.value+"%";
  },
  images:photos,renderer:query.get("renderer"),
  blocked:()=>panel.open||manual.open,
  onChange({action}){
    if(action==="style"){
      controls(app.state.finish.style);
      panel.showModal();
    }
  }
});
for(const [name,title,min,max,step] of [
  ["refraction","Refraction",0,1,.01],["blur","Blur",0,22,.1],["tint","Tint",0,.8,.005],
  ["width","Ring",3,36,.5],["gap","Spacing",1,14,.5],["track","Track",3,32,.5],
  ["glow","Glow",0,1,.01],["period","Orbit (s)",.5,4,.05],["response","Settle (ms)",0,900,5]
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
  const style={light:theme.value==="Light"};
  for(const f of panel.querySelectorAll("input"))style[f.id]=f.type==="range"?+f.value:parseInt(f.value.slice(1),16);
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
manual.onclose=()=>app.focus("style");
byId("reset").onclick=()=>{
  app.configure(appearance());
  requestAnimationFrame(()=>controls(app.state.finish.style));
};
byId("copy").onclick=()=>{
  app.configure(readStyle());
  requestAnimationFrame(()=>{panel.close();copy(app.state.literal,"Style copied")});
};
window.addEventListener("pagehide",e=>{if(!e.persisted)app.close()});

// Drag to follow on a spring. A key lands at once.
let typed=false;
seek.addEventListener("keydown",()=>typed=true);
seek.addEventListener("pointerdown",()=>typed=false);
seek.oninput=()=>app.send("set","progress",Number(seek.value)/100,+typed);
function refresh(){
  document.body.dataset.mode=theme.value;
  app.configure({...app.state?.finish.style,...appearance()});
}
theme.onchange=clarity.onchange=refresh;
refresh();

// Convert screen segments into a hinge in the stage's local coordinates.
function fold(){
  const panes=window.viewport?.segments??visualViewport?.segments;
  byId("stage").toggleAttribute("data-fold",panes?.length===2);
  const b=byId("stage").getBoundingClientRect();
  const deck=byId("deck");
  deck.style.removeProperty("max-width");
  deck.style.removeProperty("left");
  let hinge={};
  if(panes?.length===2){
    const [a,c]=[...panes].sort((a,b)=>a.y-b.y||a.x-b.x);
    if(c.x>a.x+a.width-1){
      const x=a.x+a.width;
      hinge={x:x-b.x,y:0,w:c.x-x,h:b.height};
      deck.style.maxWidth=(a.width-16)+"px";
      deck.style.left=(a.x+a.width/2)+"px";
    }else{
      const y=a.y+a.height;
      hinge={x:0,y:y-b.y,w:b.width,h:c.y-y};
    }
  }
  app.viewport({hinge});
}
window.addEventListener("resize",fold);
fold();
