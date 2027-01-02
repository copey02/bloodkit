// The image must cover the host, centered, with readable (same-origin) pixels.
export async function mountBeacon(host, image, options={}) {
  await image.decode();
  let gpu;
  const fallback=()=>{gpu?.close();gpu=null};
  if(!options.canvas){
    try { gpu=await webGPU(fallback); await gpu?.upload(image) }
    catch { fallback() }
  }
  const root=document.createElement("section");
  root.className="beacon-host";
  root.setAttribute("aria-label","Notifications");
  root.innerHTML='<div class="bridge" hidden></div><p class="sr" role="status" aria-atomic="true"></p>';
  host.append(root);
  const scheme=matchMedia("(prefers-color-scheme: dark)");
  const control=mountCenter(root,toastEngine(bytes)(),{
    renderer:()=>gpu, image, fallback, dark:()=>options.dark??scheme.matches,
    scale:()=>options.scale??1, fold:options.fold, onClosed:options.onClosed
  });
  function resize(){
    control.configure({origin:host.clientWidth<600?1:2,stack:0,accent:0x138755,material:1,...options.style});
  }
  root.onkeydown=e=>{
    if(e.key==="Escape")control.dismiss();
    else if(["ArrowUp","ArrowDown"].includes(e.key))control.navigate(e.key==="ArrowDown");
    else return;
    e.preventDefault();e.stopPropagation();
  };
  const observer=new ResizeObserver(resize);
  observer.observe(host);
  scheme.addEventListener("change",control.update);
  resize();
  const close=control.close;
  control.close=()=>{
    observer.disconnect();scheme.removeEventListener("change",control.update);
    close();fallback();root.remove();
  };
  return control;
}
