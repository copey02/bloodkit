// The host image uses centered cover. Its pixels must be readable by Canvas.
export async function mountDial(host,image,options) {
  await image.decode();
  let gpu,control;
  const fallback=()=>{gpu?.close();gpu=null;control?.draw()};
  if(!options.canvas){
    try{gpu=await webGPU(fallback);await gpu?.upload(image)}catch{fallback()}
  }
  const hardware=document.createElement("canvas"),software=document.createElement("canvas");
  const cpu=canvasGlass(software);
  const scheme=matchMedia("(prefers-color-scheme: dark)"),contrast=matchMedia("(prefers-contrast: more)"),
    flat=matchMedia("(prefers-reduced-transparency: reduce)");
  const identity=[1,0,0,0,0,1,0,0,0,0,1,0];
  control=mountSlider(sliderEngine(bytes),host,{...options,paint(rail,f){
    const b=image.getBoundingClientRect(),r=rail.getBoundingClientRect();
    const fit=Math.max(b.width/image.naturalWidth,b.height/image.naturalHeight);
    const w=image.naturalWidth*fit,h=image.naturalHeight*fit;
    const crop=[(r.left-b.left+(w-b.width)/2)/w,(r.top-b.top+(h-b.height)/2)/h,1/w,1/h];
    const args=[f,crop,Math.min(3,devicePixelRatio),options.dark??scheme.matches,
      identity,contrast.matches||flat.matches,options.spec?.center?-1:options.ticks||0];
    const surface=gpu?hardware:software;
    if(surface.parentNode!==rail){rail.querySelector("canvas")?.remove();rail.prepend(surface)}
    if(gpu){try{gpu.draw(surface,...args)}catch{fallback()}}
    else cpu(image,...args);
  }});
  const observer=new ResizeObserver(()=>control.resize());
  observer.observe(image);observer.observe(host);
  for(const media of [scheme,contrast,flat])media.addEventListener("change",control.draw);
  const close=control.close;
  control.close=()=>{
    observer.disconnect();
    for(const media of [scheme,contrast,flat])media.removeEventListener("change",control.draw);
    close();gpu?.close();
  };
  return control;
}
