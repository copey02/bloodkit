// Metal and WebGPU use Relay’s optical profile. Keep each plate in an
// independent surface so advancing the clock never resamples the artwork.
function transportSurface(node,repaint,report,hardware) {
  let source,device,ready=false,closed=false,failed=false,last;
  const cpu=canvasGlass(),layers=new Map();
  function fallback(error){
    if(closed||failed)return;
    failed=true;ready=false;device?.close();device=null;
    report?.("Canvas",error);repaint();
  }
  async function upload(){
    const image=source,url=image?.src;
    if(!device||!image?.naturalWidth||closed)return;
    try{
      if(await device.upload(image)&&!closed&&source===image&&image.src===url){
        ready=true;repaint();
      }
    }catch(error){fallback(error)}
  }
  if(hardware)webGPU(fallback).then(gpu=>{
    if(closed||failed)gpu?.close();
    else {device=gpu;upload()}
  }).catch(fallback);
  function reset(){
    for(const layer of layers.values())layer.canvas.remove();
    layers.clear();
  }
  return {
    image(image){source=image;ready=false;upload();for(const layer of layers.values())layer.key=null},
    draw(f,view,finish,scale){
      const {bar,sources,play,compact}=f.layout;
      const gpu=ready&&device,engine=gpu||cpu;
      const backend=gpu?"WebGPU":"Canvas";
      if(last!==backend){reset();last=backend;report?.(backend)}
      const visible=new Set();
      const {plate,button}=finish;
      function lens(id,box,radius,g=plate,pull=0){
        if(!box.w)return;
        visible.add(id);
        let layer=layers.get(id);
        if(!layer){
          const canvas=document.createElement("canvas");
          canvas.setAttribute("aria-hidden","true");
          canvas.className="cadence-glass "+id;
          layer={canvas};layers.set(id,layer);node.append(canvas);
        }
        const {canvas}=layer;
        canvas.hidden=false;
        const x=box.x+box.w/2,y=box.y+box.h/2;
        const uniforms=[g.refraction,g.saturation,g.blur,+g.dark_ink,g.red,g.green,g.blue,g.amount];
        const key=[x,y,box.w,box.h,radius,pull,view.width,view.height,scale,g.opaque,...uniforms];
        if(layer.key&&key.every((n,i)=>n===layer.key[i]))return;
        canvas.style.left=x+"px";canvas.style.top=y+"px";
        engine.draw(canvas,{x,y,w:box.w,h:box.h,radius,tension:pull,bx:x,by:y,br:0,opacity:1},
          view,uniforms,scale,g.opaque);
        layer.key=key;
      }
      try{
        if(bar.w){
          lens("bar",bar,compact?37:bar.h/2);
          const press=4*f.morph*(1-f.morph);
          const inset=2+1.7*press;
          lens("action",{x:play.x+inset,y:play.y+inset,w:play.w-2*inset,h:play.h-2*inset},play.w/2-inset,button,.27+.45*press);
          if(sources.w&&!f.scrubbing){
            lens("sources",{...sources,y:sources.y+3,h:38},19);
            const dx=(sources.w/2-3)*f.slide;
            lens("choice",{x:sources.x+3+dx,y:sources.y+6,w:sources.w/2-3,h:32},16,button,.23);
          }
          const a=f.layout.gain;
          if(a.w>1)lens("volume",{x:Math.min(a.x-4,f.layout.volume.x+2),y:a.y+2,w:a.w+46,h:40},20);
          if(f.scrubbing)lens("timecode",f.tip,23,plate,.4);
        }
        for(const [id,layer] of layers)layer.canvas.hidden=!visible.has(id);
      }catch(error){if(gpu)fallback(error);else throw error}
    },
    close(){closed=true;device?.close();reset()}
  };
}
