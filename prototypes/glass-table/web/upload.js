  // Keep one mip chain for the artwork and one for the live row surface.
  // Filtering on the GPU avoids a bitmap round trip on every scroll event.
  const reduce=device.createShaderModule({code:
    "@group(0) @binding(0) var img:texture_2d<f32>;\n"+
    "@group(0) @binding(1) var smp:sampler;\n"+
    "@vertex fn quad(@builtin(vertex_index) i:u32)->@builtin(position) vec4f {\n"+
    "  return vec4f(f32((i<<1u)&2u)*2.-1.,f32(i&2u)*2.-1.,0.,1.);\n"+
    "}\n"+
    "@fragment fn halfSize(@builtin(position) p:vec4f)->@location(0) vec4f {\n"+
    "  let size=max(vec2u(1u),textureDimensions(img)/2u);\n"+
    "  return textureSampleLevel(img,smp,p.xy/vec2f(size),0.);\n"+
    "}"});
  const down=device.createRenderPipeline({
    layout:"auto",vertex:{module:reduce,entryPoint:"quad"},
    fragment:{module:reduce,entryPoint:"halfSize",targets:[{format:"rgba8unorm"}]}
  });
  const surfaces=new Map();
  let group;
  return {
    upload(image){
      const w=image.width,h=image.height;
      let info=surfaces.get(image);
      if(!info||info.w!==w||info.h!==h){
        info?.texture.destroy();
        const levels=Math.min(7,1+Math.floor(Math.log2(Math.max(w,h))));
        const texture=device.createTexture({format:"rgba8unorm",size:[w,h],mipLevelCount:levels,
          usage:GPUTextureUsage.COPY_DST|GPUTextureUsage.TEXTURE_BINDING|GPUTextureUsage.RENDER_ATTACHMENT});
        const view=i=>texture.createView({baseMipLevel:i,mipLevelCount:1});
        const steps=[];
        for(let i=1;i<levels;i++)steps.push({
          view:view(i),bind:device.createBindGroup({layout:down.getBindGroupLayout(0),entries:[
            {binding:0,resource:view(i-1)},{binding:1,resource:sampler}
          ]})
        });
        info={texture,w,h,steps,bind:device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[
          {binding:0,resource:{buffer}},{binding:1,resource:texture.createView()},{binding:2,resource:sampler}
        ]})};
        surfaces.set(image,info);
      }
      group=info.bind;
      if(info.source===image.src)return;
      info.source=image.src;
      device.queue.copyExternalImageToTexture({source:image},{texture:info.texture},[w,h]);
      const encoder=device.createCommandEncoder();
      for(const {view,bind} of info.steps){
        const pass=encoder.beginRenderPass({colorAttachments:[{view,loadOp:"clear",storeOp:"store"}]});
        pass.setPipeline(down);pass.setBindGroup(0,bind);pass.draw(3);pass.end();
      }
      device.queue.submit([encoder.finish()]);
    },
