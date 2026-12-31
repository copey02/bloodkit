// The canvas extends beyond the rail so lifting and dragging past an end cannot clip the lens.
const margin = 24;
function sizeSurface(canvas, f, scale) {
  const width=f.width+margin*2, height=f.height+margin*2;
  const w=Math.round(width*scale), h=Math.round(height*scale);
  if (canvas.width!==w || canvas.height!==h) {
    canvas.width=w; canvas.height=h;
    canvas.style.width=width+"px"; canvas.style.height=height+"px";
  }
}

// Keep the device, pipeline and texture alive across changes of label format.
async function webGPU(canvas, fail) {
  if (!navigator.gpu) return null;
  const adapter=await navigator.gpu.requestAdapter();
  if (!adapter) return null;
  const context=canvas.getContext("webgpu");
  if (!context) return null;
  const device=await adapter.requestDevice();
  device.lost.then(info=>{if(info.reason!=="destroyed")fail()});
  device.addEventListener("uncapturederror",fail);
  const format=navigator.gpu.getPreferredCanvasFormat();
  const module=device.createShaderModule({code:shader});
  const pipeline=await device.createRenderPipelineAsync({
    layout:"auto",vertex:{module,entryPoint:"vertex"},fragment:{module,entryPoint:"glass",targets:[{format}]}
  });
  context.configure({device,format,alphaMode:"premultiplied"});
  const uniforms=new Float32Array(20);
  const buffer=device.createBuffer({size:uniforms.byteLength,usage:GPUBufferUsage.COPY_DST|GPUBufferUsage.UNIFORM});
  const sampler=device.createSampler({magFilter:"linear",minFilter:"linear",mipmapFilter:"linear"});
  let texture, group, generation=0;
  return {
    async upload(image) {
      const token=++generation;
      const ratio=Math.min(1,4096/Math.max(image.naturalWidth,image.naturalHeight));
      const w=Math.max(1,Math.round(image.naturalWidth*ratio)),h=Math.max(1,Math.round(image.naturalHeight*ratio));
      const levels=Math.min(7,1+Math.floor(Math.log2(Math.max(w,h))));
      const next=device.createTexture({format:"rgba8unorm",size:[w,h],mipLevelCount:levels,
        usage:GPUTextureUsage.COPY_DST|GPUTextureUsage.TEXTURE_BINDING|GPUTextureUsage.RENDER_ATTACHMENT});
      try {
        for(let mipLevel=0;mipLevel<levels;mipLevel++) {
          const size=[Math.max(1,w>>mipLevel),Math.max(1,h>>mipLevel)];
          const bitmap=await createImageBitmap(image,{resizeWidth:size[0],resizeHeight:size[1],resizeQuality:"high"});
          try {
            if(token!==generation){next.destroy();return false}
            device.queue.copyExternalImageToTexture({source:bitmap},{texture:next,mipLevel},size);
          } finally {bitmap.close()}
        }
      } catch(error) {next.destroy();throw error}
      texture?.destroy();texture=next;
      group=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[
        {binding:0,resource:{buffer}},{binding:1,resource:texture.createView()},{binding:2,resource:sampler}
      ]});
      return true;
    },
    draw(f, backdrop, scale, dark, grade, opaque) {
      sizeSurface(canvas,f,scale);
      const s=f.style;
      uniforms.set([f.width,f.height,f.radius,1/scale, f.cx,f.cy,f.w,f.h,
        f.r,f.lift,s.refraction,s.tint, ...backdrop, s.blur,+dark,grade,+opaque]);
      device.queue.writeBuffer(buffer,0,uniforms);
      const encoder=device.createCommandEncoder();
      const pass=encoder.beginRenderPass({colorAttachments:[{view:context.getCurrentTexture().createView(),
        clearValue:[0,0,0,0],loadOp:"clear",storeOp:"store"}]});
      pass.setPipeline(pipeline);pass.setBindGroup(0,group);pass.draw(3);pass.end();
      device.queue.submit([encoder.finish()]);
    },
    close() {generation++;texture?.destroy();device.destroy()}
  };
}
