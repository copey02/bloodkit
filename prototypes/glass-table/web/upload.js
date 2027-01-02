  // Keep one mip chain for the artwork and one for the live row surface.
  // Filtering on the GPU avoids a bitmap round trip on every scroll event.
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
        const steps=pyramidSteps(texture,levels);
        info={texture,w,h,steps,bind:device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[
          {binding:0,resource:{buffer}},{binding:1,resource:texture.createView()},{binding:2,resource:sampler}
        ]})};
        surfaces.set(image,info);
      }
      group=info.bind;
      if(info.source===image.src)return;
      info.source=image.src;
      device.queue.copyExternalImageToTexture({source:image},{texture:info.texture},[w,h]);
      filterPyramid(info.steps);
    },
