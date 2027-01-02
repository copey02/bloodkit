// One overlay per positioned host. The host owns the image and trigger.
export const createLoom=contextEngine(bytes);
let serial=0;
export async function mountLoom(host,trigger,image,pages,options={}){
  await image.decode();
  const model=createLoom(pages);
  const style={icons:true,accent:0x006ae3,material:1,...options.style};
  try{model.configure(style)}catch(e){model.close();throw e}
  const stage=document.createElement("div");
  stage.className="loom-stage";
  stage.style.setProperty("--accent","#"+(style.accent&0xffffff).toString(16).padStart(6,"0"));
  for(const name of ["main","child"]){
    const card=document.createElement("div");
    card.className="menu";card.id="loom-"+(++serial)+"-"+name;
    card.tabIndex=-1;card.hidden=true;card.setAttribute("role","menu");
    stage.append(card);
  }
  let gpu=null,disposed=false;
  const dark=matchMedia("(prefers-color-scheme:dark)");
  const old=["aria-expanded","aria-controls","aria-haspopup"].map(k=>[k,trigger.getAttribute(k)]);
  trigger.setAttribute("aria-controls",stage.firstChild.id);
  trigger.setAttribute("aria-haspopup","menu");
  host.append(stage);
  function fallback(){
    const prior=gpu;gpu=null;prior?.close();
    if(!disposed)control.update();
  }
  const control=mountContextMenu(stage,trigger,model,{
    renderer:()=>gpu,style:()=>style,backdrop(){
      const {left,top,width,height}=image.getBoundingClientRect();
      return {left,top,width,height,image};
    },
    dark:()=>options.dark??dark.matches,touch:()=>options.touch??matchMedia("(pointer: coarse)").matches,
    hinge:options.hinge,speed:()=>1,present:()=>{},run:event=>options.onCommand?.(event),fallback
  });
  dark.addEventListener("change",control.update);
  if(options.renderer!=="canvas"){
    try{
      const candidate=await webGPU(fallback);
      if(candidate&&await candidate.upload(image))gpu=candidate;
      else candidate?.close();
    }catch{fallback()}
  }
  control.update();
  return {
    open(x,y){control.dispatch("show",{x,y,keyboard:true})},
    get frame(){return control.frame},
    close(){
      if(disposed)return;
      disposed=true;dark.removeEventListener("change",control.update);
      control.close();gpu?.close();stage.remove();
      for(const [k,v] of old)if(v===null)trigger.removeAttribute(k);else trigger.setAttribute(k,v);
    }
  };
}
