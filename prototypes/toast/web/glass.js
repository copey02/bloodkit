// The backing store grows in steps to avoid reallocating on every spring frame.
function sizeGlass(canvas, p, scale) {
  const w = Math.ceil((p.w + 84) / 64)*64, h = 176;
  const width = Math.round(w*scale), height = Math.round(h*scale);
  if (canvas.width !== width || canvas.height !== height) {
    canvas.width = width; canvas.height = height;
    canvas.style.width = w+"px"; canvas.style.height = h+"px";
  }
}

// Match object-fit: cover in the host photograph.
function photoCrop({width, height, image}) {
  const scale = Math.max(width/image.naturalWidth, height/image.naturalHeight);
  const dx = 1/(image.naturalWidth*scale), dy = 1/(image.naturalHeight*scale);
  return [(.5-width*dx/2), (.5-height*dy/2), dx, dy];
}

// One small read when the photograph changes. Meter the same 9 by 3 patch
// as the Apple host, in cover-crop UVs. No GPU readback during animation.
function photoMeter() {
  let source, grid;
  const size=128;
  return (view,p) => {
    const {image}=view;
    if (!image.naturalWidth || !image.complete) return -1;
    if (image.src!==source) {
      const canvas=document.createElement("canvas");
      canvas.width=canvas.height=size;
      const g=canvas.getContext("2d",{willReadFrequently:true});
      g.imageSmoothingQuality="high";
      g.drawImage(image,0,0,size,size);
      const bytes=g.getImageData(0,0,size,size).data;
      grid=new Float32Array(size*size);
      for (let i=0; i<grid.length; i++) {
        const j=i*4;
        grid[i]=(.2126*bytes[j]+.7152*bytes[j+1]+.0722*bytes[j+2])/255;
      }
      source=image.src;
    }
    const [left,top,dx,dy]=photoCrop(view);
    const cell=v=>Math.max(0,Math.min(size-1,Math.floor(v*size)));
    let sum=0;
    for(let row=-1;row<=1;row++){
      const y=cell(top+(p.y+row*.17*p.h)*dy);
      for(let col=-4;col<=4;col++) sum+=grid[y*size+cell(left+(p.x+col*.095*p.w)*dx)];
    }
    return sum/27;
  };
}

// Share a device, pipeline, texture and uniform buffer across all cards.
async function webGPU(fail) {
  if (!navigator.gpu) return null;
  const adapter=await navigator.gpu.requestAdapter();
  if (!adapter) return null;
  const device=await adapter.requestDevice();
  device.lost.then(info=>{if(info.reason!=="destroyed")fail()});
  device.addEventListener("uncapturederror",fail);
  const format=navigator.gpu.getPreferredCanvasFormat();
  const module=device.createShaderModule({code:shader});
  const pipeline=await device.createRenderPipelineAsync({
    layout:"auto",vertex:{module,entryPoint:"vertex"},fragment:{module,entryPoint:"glass",targets:[{format}]}
  });
  const contexts=new WeakMap();
  const uniforms=new Float32Array(24);
  const buffer=device.createBuffer({size:uniforms.byteLength,usage:GPUBufferUsage.COPY_DST|GPUBufferUsage.UNIFORM});
  const sampler=device.createSampler({magFilter:"linear",minFilter:"linear",mipmapFilter:"linear"});
  const down=device.createRenderPipeline({
    layout:"auto",vertex:{module,entryPoint:"vertex"},
    fragment:{module,entryPoint:"downsample",targets:[{format:"rgba8unorm"}]}
  });
  function pyramidSteps(texture,levels) {
    const view=i=>texture.createView({baseMipLevel:i,mipLevelCount:1});
    const steps=[];
    for(let i=1;i<levels;i++)steps.push({
      view:view(i),bind:device.createBindGroup({layout:down.getBindGroupLayout(0),entries:[
        {binding:1,resource:view(i-1)},{binding:2,resource:sampler}
      ]})
    });
    return steps;
  }
  function filterPyramid(steps) {
    const encoder=device.createCommandEncoder();
    for(const {view,bind} of steps){
      const pass=encoder.beginRenderPass({colorAttachments:[{view,loadOp:"clear",storeOp:"store"}]});
      pass.setPipeline(down);pass.setBindGroup(0,bind);pass.draw(3);pass.end();
    }
    device.queue.submit([encoder.finish()]);
  }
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
        const bitmap=await createImageBitmap(image,{resizeWidth:w,resizeHeight:h,resizeQuality:"high"});
        try {
          if(token!==generation){next.destroy();return false}
          device.queue.copyExternalImageToTexture({source:bitmap},{texture:next},[w,h]);
        } finally {bitmap.close()}
        filterPyramid(pyramidSteps(next,levels));
      } catch(error) {next.destroy();throw error}
      texture?.destroy();texture=next;
      group=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[
        {binding:0,resource:{buffer}},{binding:1,resource:texture.createView()},{binding:2,resource:sampler}
      ]});
      return true;
    },
    draw(canvas, p, view, glass, scale, opaque) {
      sizeGlass(canvas, p, scale);
      let context=contexts.get(canvas);
      if(!context) {
        context=canvas.getContext("webgpu");
        if(!context)throw new Error("No WebGPU surface");
        context.configure({device,format,alphaMode:"premultiplied"});
        contexts.set(canvas,context);
      }
      const [x, y, dx, dy] = photoCrop(view);
      uniforms.set([p.w/2, p.h/2, p.radius, p.tension,
        p.bx-p.x, p.by-p.y, p.br, +opaque,
        ...glass,
        x + p.x*dx, y + p.y*dy, dx, dy,
        canvas.width/2, canvas.height/2, 1/scale, p.opacity]);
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
