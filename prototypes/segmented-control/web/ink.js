// Only rasterize when text or geometry changes. The spring moves a sampling
// window over this mask, so even half-covered letters refract continuously.
async function inkPipeline(device,format) {
  const module=device.createShaderModule({code:inkShader});
  const pipeline=await device.createRenderPipelineAsync({
    layout:"auto",vertex:{module,entryPoint:"vertex"},fragment:{module,entryPoint:"ink",targets:[{format}]}
  });
  const sampler=device.createSampler({magFilter:"linear",minFilter:"linear"});
  const buffer=device.createBuffer({size:48,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
  const surfaces=new WeakMap();
  return (canvas,mask,params)=>{
    let surface=surfaces.get(canvas);
    if(!surface) {
      const context=canvas.getContext("webgpu");
      if(!context) throw new Error("No WebGPU ink surface");
      context.configure({device,format,alphaMode:"premultiplied"});
      surface={context};surfaces.set(canvas,surface);
    }
    if(surface.source!==mask) {
      const size=[mask.width,mask.height];
      const texture=device.createTexture({format:"rgba8unorm",size,
        usage:GPUTextureUsage.COPY_DST|GPUTextureUsage.TEXTURE_BINDING|GPUTextureUsage.RENDER_ATTACHMENT});
      device.queue.copyExternalImageToTexture({source:mask},{texture},size);
      surface.texture?.destroy();surface.texture=texture;surface.source=mask;
      surface.group=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[
        {binding:0,resource:{buffer}},{binding:1,resource:texture.createView()},{binding:2,resource:sampler}
      ]});
    }
    device.queue.writeBuffer(buffer,0,new Float32Array(params));
    const encoder=device.createCommandEncoder();
    const pass=encoder.beginRenderPass({colorAttachments:[{view:surface.context.getCurrentTexture().createView(),
      clearValue:[0,0,0,0],loadOp:"clear",storeOp:"store"}]});
    pass.setPipeline(pipeline);pass.setBindGroup(0,surface.group);pass.draw(3);pass.end();
    device.queue.submit([encoder.finish()]);
  };
}

// Software counterpart of prismRay. Bilinear filtering keeps the contours
// smooth at fractional positions. Read the small source strip just once.
function canvasInk() {
  let source,alpha,image;
  function ease(t) { return t<=0?0:t>=1?1:t*t*(3-2*t) }
  return (canvas,mask,params)=>{
    const ctx=canvas.getContext("2d");
    const [cx,cy,hw,hh,red,green,blue,,w,h,gain,active]=params;
    if(source!==mask) {
      const pixels=mask.getContext("2d").getImageData(0,0,w,h).data;
      alpha=new Uint8Array(w*h);
      for(let i=0;i<alpha.length;i++) alpha[i]=pixels[i*4+3];
      image=ctx.createImageData(w,h);source=mask;
    }
    const out=image.data,r=Math.max(.01,Math.min(hw,hh));
    const face=active?Math.min(.071,.16*r/Math.max(hw,hh)):0;
    for(let j=0,k=0;j<h;j++) {
      const y=j+.5-cy,qy=Math.sign(y)*Math.max(0,Math.abs(y)-(hh-r));
      for(let i=0;i<w;i++,k++) {
        const x=i+.5-cx;
        let a=alpha[k],inside=0;
        if(active && Math.abs(x)<hw+.5 && Math.abs(y)<hh+.5) {
          const qx=Math.sign(x)*Math.max(0,Math.abs(x)-(hw-r));
          const d=Math.sqrt(qx*qx+qy*qy),t=d/r;
          inside=Math.min(1,Math.max(0,.5-(d-r)));
          const g=gain*(1-ease((t-.84)/.16));
          if(g>0) {
            const edge=.17*ease((t-.42)/.52);
            const u=Math.max(0,Math.min(w-1,i-g*(x*face+qx*edge)));
            const v=Math.max(0,Math.min(h-1,j-g*(y*face+qy*edge)));
            const ix=u|0,iy=v|0,dx=u-ix,dy=v-iy;
            const l=iy*w+ix,b=l+(ix+1<w?1:0),row=iy+1<h?w:0;
            const top=alpha[l]+(alpha[b]-alpha[l])*dx;
            a=top+dy*(alpha[l+row]+(alpha[b+row]-alpha[l+row])*dx-top);
          }
        }
        out[k*4+3]=a;
        if(!a) continue;
        out[k*4]=255*(red+inside*(1-2*red));
        out[k*4+1]=255*(green+inside*(1-2*green));
        out[k*4+2]=255*(blue+inside*(1-2*blue));
      }
    }
    ctx.putImageData(image,0,0);
  };
}

function inkUniforms(f,scale,mask,g) {
  const l=f.lens,c=g.dark_ink?[.03,.043,.064]:[.97,.957,.936];
  return [l.cx*scale,l.cy*scale,l.width*scale/2,l.height*scale/2,...c,1,
    mask.width,mask.height,f.active&&!g.opaque?f.gain:0,+f.active];
}
