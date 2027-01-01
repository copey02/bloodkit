// Two independently refracting surfaces sample one source. The top pass moves
// coverage from the glyph mask. No per-frame DOM text or GPU readback.
function prismSurface(rail,repaint,report,hardware) {
  const meter=photoMeter(),software=canvasGlass(),ink=canvasInk();
  let gpu,source,ready=false,closed=false,failed=false,lastBackend;
  function layers() {
    return ["track","lens","ink"].map(name=>{
      const canvas=document.createElement("canvas");
      canvas.className="prism-"+name;
      canvas.setAttribute("aria-hidden","true");
      return canvas;
    });
  }
  let stack=layers();
  function fallback(error) {
    if(closed||failed) return;
    failed=true;ready=false;gpu?.close();gpu=null;
    report?.("Canvas",error);
    repaint();
  }
  async function upload() {
    const img=source,src=img?.src;
    if(!gpu||!img?.naturalWidth||closed) return;
    try {
      if(await gpu.upload(img) && !closed && img.src===src && img===source) {
        ready=true;repaint();
      }
    } catch(error) { fallback(error) }
  }
  if(hardware) webGPU(fallback).then(renderer=>{
    if(closed||failed) renderer?.close();
    else { gpu=renderer;upload() }
  }).catch(fallback);
  function uniforms(g) {
    return [g.refraction,g.saturation,g.blur,+g.dark_ink,g.red,g.green,g.blue,g.amount];
  }
  return {
    image(img) { source=img;ready=false;upload() },
    draw(model,f,view,raster,scale,grade,dark,solid) {
      const {canvas:mask,scale:inkScale}=raster;
      const {body,rail:r}=f.layout,l=f.lens;
      const opaque=solid||!view.image?.naturalWidth;
      const track={x:body.w/2,y:body.h/2,w:body.w,h:body.h,radius:r.radius,tension:0};
      const thumb={x:l.cx,y:l.cy,w:l.width,h:l.height,radius:l.radius,tension:l.lift};
      const luma=opaque?-1:meter(view,{...track,x:view.x+track.x,y:view.y+track.y});
      const finish=model.finish(luma,dark,opaque,l.lift);
      const backend=ready?"WebGPU":"Canvas";
      if(backend!==lastBackend) {
        if(lastBackend) { for(const canvas of stack) canvas.remove();stack=layers() }
        lastBackend=backend;report?.(backend);
      }
      if(stack[0].parentNode!==rail) rail.prepend(...stack);
      const [base,lens,labels]=stack;
      const renderer=ready?gpu:software;
      function glass(canvas,p,g) {
        canvas.style.left=p.x+"px";canvas.style.top=p.y+"px";
        const x=view.x+p.x,y=view.y+p.y;
        renderer.draw(canvas,{...p,x,y,opacity:1,bx:x,by:y,br:0,grade},view,uniforms(g),scale,opaque);
      }
      try {
        glass(base,track,finish.track);
        lens.hidden=!f.active;
        if(f.active) glass(lens,thumb,finish.thumb);
        if(labels.width!==mask.width||labels.height!==mask.height) {
          labels.width=mask.width;labels.height=mask.height;
        }
        labels.style.width=mask.width/inkScale+"px";labels.style.height=mask.height/inkScale+"px";
        (ready?gpu.ink:ink)(labels,mask,inkUniforms(f,inkScale,mask,finish.track));
      } catch(error) {
        if(ready) { fallback(error);return }
        throw error;
      }
    },
    close() { closed=true;gpu?.close() }
  };
}
