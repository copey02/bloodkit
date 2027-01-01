function sidebarBox(box,view){
  return view.rtl?{...box,x:view.width-box.x-box.w}:box;
}

// Separate plates let a moving selection reuse the stationary glass around it.
function sidebarSurface(node,repaint,report,hardware) {
  let source,device,ready=false,closed=false,failed=false,last;
  const cpu=canvasGlass(),layers=new Map();
  let pending=null;
  function fallback(error){
    if(closed||failed)return;
    failed=true;ready=false;device?.close();device=null;
    pending?.();
    if(error)report?.("Canvas",error);
    repaint();
  }
  // Keep sampling the previous texture until every mip of its replacement
  // is ready. Swap the photograph and its refracting plates together.
  async function upload(image,publish){
    source=image;
    function finish(){
      if(closed||pending!==finish)return;
      pending=null;ready=!!(device&&image);
      for(const layer of layers.values())layer.key=null;
      publish?.();repaint();
    }
    pending=finish;
    if(!device||!image?.naturalWidth){finish();return}
    try{
      if(await device.upload(image))finish();
    }catch(error){if(pending===finish)fallback(error)}
  }
  if(hardware)webGPU(fallback).then(gpu=>{
    if(closed||failed)gpu?.close();
    else if(gpu){device=gpu;if(source)upload(source)}
  }).catch(fallback);
  function reset(){
    for(const layer of layers.values())layer.canvas.remove();
    layers.clear();
  }
  return {
    image:upload,
    draw(f,view,finish,scale){
      const gpu=ready&&device,engine=gpu||cpu;
      const backend=gpu?"WebGPU":"Canvas";
      if(last!==backend){reset();last=backend;report?.(backend)}
      const visible=new Set();
      const {panel,lens:raised}=finish;
      function lens(id,box,radius,g,pull){
        if(!box.w)return;
        visible.add(id);
        let layer=layers.get(id);
        if(!layer){
          const canvas=document.createElement("canvas");
          canvas.setAttribute("aria-hidden","true");
          canvas.className="vantage-glass";
          canvas.dataset.lens=id;
          layer={canvas};layers.set(id,layer);node.append(canvas);
        }
        const {canvas}=layer;
        canvas.hidden=false;
        const x=box.x+box.w/2,y=box.y+box.h/2;
        const local=view.crop;
        const px=x-(local.x||0),py=y-(local.y||0);
        const uniforms=[g.refraction,g.saturation,g.blur,+g.dark_ink,g.red,g.green,g.blue,g.amount];
        // Limit the software renderer's pixel cost during live resizing.
        // Stationary plates retain their full resolution while a pill glides.
        const moving=!gpu&&(f.moving||f.dragging);
        const adjusting=moving&&layer.key&&(layer.key[0]!==x||layer.key[1]!==y||layer.key[2]!==box.w);
        const ratio=adjusting?Math.min(scale,Math.sqrt(45000/(box.w*box.h))):
          moving&&layer.ratio?layer.ratio:scale;
        const key=[x,y,box.w,box.h,radius,pull,local.width,local.height,px,py,ratio,g.opaque,...uniforms];
        if(layer.key&&key.every((n,i)=>n===layer.key[i]))return;
        canvas.style.left=x+"px";canvas.style.top=y+"px";
        engine.draw(canvas,{x:px,y:py,w:box.w,h:box.h,radius,tension:pull,bx:px,by:py,br:0,opacity:1},
          local,uniforms,ratio,g.opaque);
        layer.key=key;layer.ratio=ratio;
      }
      try{
        for(const item of f.lenses){
          const box=sidebarBox(item.box,view);
          lens(item.id,box,item.radius,item.raised?raised:panel,item.tension);
        }
        for(const [id,layer] of layers)layer.canvas.hidden=!visible.has(id);
      }catch(error){if(gpu)fallback(error);else throw error}
    },
    close(){closed=true;device?.close();reset()}
  };
}
