// Reuse the glass device. The optical layer and color layer switch
// renderers together if initialization, upload or a frame fails.
async function opalPipeline(device,format){
  const module=device.createShaderModule({code:opalShader});
  const blend={srcFactor:"one",dstFactor:"one-minus-src-alpha",operation:"add"};
  const pipeline=await device.createRenderPipelineAsync({
    layout:"auto",primitive:{topology:"triangle-strip"},
    vertex:{module,entryPoint:"samplePoint"},
    fragment:{module,entryPoint:"sampleColor",targets:[{format,blend:{color:blend,alpha:blend}}]}
  });
  const data=new Float32Array(4+64*16);
  const buffer=device.createBuffer({size:data.byteLength,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
  const group=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[{binding:0,resource:{buffer}}]});
  const contexts=new WeakMap();
  return (canvas,f,scale)=>{
    let ctx=contexts.get(canvas);
    if(!ctx){
      ctx=canvas.getContext("webgpu");
      if(!ctx)throw new Error("WebGPU color surface unavailable");
      ctx.configure({device,format,alphaMode:"premultiplied"});
      contexts.set(canvas,ctx);
    }
    const c=f.sample;
    data.set([canvas.width/scale,canvas.height/scale,1/scale,0]);
    const hsv=[c.hue/360,c.saturation,c.value,c.alpha];
    for(const [i,r] of f.ramps.entries()){
      const b=r.box,n=r.rgba;
      const color=r.kind===6?[n>>>24,n>>>16&255,n>>>8&255,n&255].map(v=>v/255):hsv;
      data.set([b.x,b.y,b.w,b.h,r.corner,r.kind,r.radius?r.radius+14:1,0,r.x,r.y,r.radius,r.zoom,...color],4+i*16);
    }
    device.queue.writeBuffer(buffer,0,data,0,4+f.ramps.length*16);
    const encoder=device.createCommandEncoder();
    const pass=encoder.beginRenderPass({colorAttachments:[{view:ctx.getCurrentTexture().createView(),
      loadOp:"clear",storeOp:"store",clearValue:[0,0,0,0]}]});
    pass.setPipeline(pipeline);pass.setBindGroup(0,group);pass.draw(4,f.ramps.length);pass.end();
    device.queue.submit([encoder.finish()]);
  };
}

function colorLayer(root){
  let canvas,backend,previous;
  return (gpu,f,view,scale)=>{
    if(!canvas||backend!==!!gpu){
      canvas?.remove();previous="";
      canvas=document.createElement("canvas");
      canvas.className="opal-ramps";
      canvas.setAttribute("aria-hidden","true");
      root.append(canvas);backend=!!gpu;
    }
    const w=Math.round(view.width*scale),h=Math.round(view.height*scale);
    const key=JSON.stringify([w,h,scale,view.rtl,f.ramps,f.sample]);
    if(previous===key)return;
    if(canvas.width!==w)canvas.width=w;
    if(canvas.height!==h)canvas.height=h;
    canvas.style.transform=view.rtl?"scaleX(-1)":"";
    if(gpu)gpu.ramps(canvas,f,scale);else canvasSpectrum(canvas,f,scale,0);
    previous=key;
  };
}
