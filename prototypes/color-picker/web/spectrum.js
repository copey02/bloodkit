// The optics and spectrum pipelines share a device and submission queue.
// Keep their surfaces separate so changing color doesn't resample the photo.
async function irisPipeline(device,format) {
  const module=device.createShaderModule({code:spectrumShader});
  const pipeline=await device.createRenderPipelineAsync({layout:"auto",
    vertex:{module,entryPoint:"triangle"},fragment:{module,entryPoint:"spectrum",targets:[{format}]}});
  const buffer=device.createBuffer({size:112,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
  const group=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[{binding:0,resource:{buffer}}]});
  const contexts=new WeakMap();
  return (canvas,f,scale,pad)=>{
    let ctx=contexts.get(canvas);
    if (!ctx) {
      ctx=canvas.getContext("webgpu");
      if (!ctx) throw new Error("WebGPU spectrum unavailable");
      ctx.configure({device,format,alphaMode:"premultiplied"});
      contexts.set(canvas,ctx);
    }
    const {field,corner}=f.layout,c=f.sample;
    const box=r=>[r.x,r.y,r.w,r.h];
    const data=new Float32Array([1/scale,pad,corner,f.mode,c.hue/360,c.saturation,c.value,c.alpha,
      ...box(field),...box(f.hue),...box(f.opacity),
      f.center.x-field.x,f.center.y-field.y,f.radius,f.magnification,
      f.hue_radius,f.alpha_radius,0,0]);
    device.queue.writeBuffer(buffer,0,data);
    const encoder=device.createCommandEncoder();
    const pass=encoder.beginRenderPass({colorAttachments:[{view:ctx.getCurrentTexture().createView(),
      loadOp:"clear",storeOp:"store",clearValue:[0,0,0,0]}]});
    pass.setPipeline(pipeline);pass.setBindGroup(0,group);pass.draw(3);pass.end();
    device.queue.submit([encoder.finish()]);
  };
}

// Canvas draws analytic gradients with the browser's rasterizer, then
// evaluates curved rays only on the small disc under each thumb.
function canvasSpectrum(canvas,f,scale,pad) {
  const ctx=canvas.getContext("2d",{willReadFrequently:true}),c=f.sample;
  ctx.resetTransform();
  ctx.clearRect(0,0,canvas.width,canvas.height);
  ctx.setTransform(scale,0,0,scale,pad*scale,pad*scale);
  const sat=x=>Math.max(0,Math.min(1,x));
  function hue(h,i) {
    h*=6;
    return sat(i===0?Math.abs(h-3)-1:2-Math.abs(h-2*i));
  }
  const ramp=[0,1,2].map(i=>hue(c.hue/360,i));
  const ink=ramp.map(v=>c.value*(1+(v-1)*c.saturation));
  function paint(r,kind,corner,x,y,R,zoom) {
    const {w,h}=r;
    ctx.save();
    ctx.translate(r.x,r.y);
    ctx.save();
    ctx.beginPath();ctx.roundRect(0,0,w,h,corner);ctx.clip();
    const gradient=ctx.createLinearGradient(0,0,w,0);
    if (!kind) {
      gradient.addColorStop(0,"white");gradient.addColorStop(1,"hsl("+c.hue+" 100% 50%)");
    } else if (kind===1) {
      for (let i=0;i<=6;i++) gradient.addColorStop(i/6,"hsl("+i*60+" 100% 50%)");
    } else {
      ctx.fillStyle="#fbfbfb";ctx.fillRect(0,0,w,h);
      ctx.fillStyle="#bdbdbd";
      for (let j=0;j<h;j+=5) for (let i=j%10;i<w;i+=10) ctx.fillRect(i,j,5,5);
      const rgb=ink.map(v=>Math.round(v*255)).join(" ");
      gradient.addColorStop(0,"rgb("+rgb+" / 0)");gradient.addColorStop(1,"rgb("+rgb+")");
    }
    ctx.fillStyle=gradient;ctx.fillRect(0,0,w,h);
    if (!kind) {
      const shade=ctx.createLinearGradient(0,0,0,h);
      shade.addColorStop(0,"#0000");shade.addColorStop(1,"#000");
      ctx.fillStyle=shade;ctx.fillRect(0,0,w,h);
    }
    ctx.restore();
    ctx.shadowBlur=4.8*scale;ctx.shadowColor="#0007";ctx.shadowOffsetY=2.1*scale;
    ctx.beginPath();ctx.arc(x,y,R,0,Math.PI*2);ctx.fillStyle="#000";ctx.fill();
    ctx.restore();
    const X=(r.x+x+pad)*scale,Y=(r.y+y+pad)*scale;
    const left=Math.floor(X-R*scale-1),top=Math.floor(Y-R*scale-1);
    const size=Math.ceil(2*R*scale+3);
    // Read just the antialiased fringe so a partial pixel can be composited
    // over either the underlying spectrum or a transparent panel edge.
    const img=ctx.getImageData(left,top,size,size),data=img.data;
    function channel(i,a,b) {
      const u=sat(a/w);
      if (!kind) return (1-sat(b/h))*(1+(ramp[i]-1)*u);
      if (kind===1) return hue(u,i);
      const paper=((Math.floor(a*.2)+Math.floor(b*.2))&1)?.985:.74;
      return paper+(ink[i]-paper)*u;
    }
    const smooth=v=>{v=sat(v);return v*v*(3-2*v)};
    for (let j=0,k=0;j<size;j++) {
      const dy=(j+.5+top-Y)/scale;
      for (let i=0;i<size;i++,k+=4) {
        const dx=(i+.5+left-X)/scale, d=Math.sqrt(dx*dx+dy*dy), dist=d-R;
        const mask=sat(.5-dist*scale);
        if (!mask) continue;
        const u=d/R, bend=u**6, ray=1/zoom-1.78*bend;
        const facing=(-.47*dx-.883*dy)/Math.max(d,.01),rim=smooth((u-.48)*2);
        const glint=Math.abs(facing)**5*rim*.75+.18*bend;
        const line=smooth(.5+(dist+2.5)*scale)*(.92+.08*facing*facing);
        const key=1-.34*smooth(.5+(dist+.45)*scale);
        const behind=(1-mask)*data[k+3]/255,alpha=mask+behind;
        for (let ch=0;ch<3;ch++) {
          const off=ray+(1-ch)*.071*bend;
          let v=channel(ch,x+dx*off,y+dy*off)*(1-rim*.32);
          v+=(1-v)*glint;
          v+=(1-v)*line;
          data[k+ch]=(v*key*255*mask+data[k+ch]*behind)/alpha;
        }
        data[k+3]=alpha*255;
      }
    }
    ctx.putImageData(img,left,top);
  }
  paint(f.hue,1,f.hue.h/2,f.hue.w*c.hue/360,f.hue.h/2,f.hue_radius,2.75);
  paint(f.opacity,2,f.opacity.h/2,f.opacity.w*c.alpha,f.opacity.h/2,f.alpha_radius,2.75);
  const field=f.layout.field;
  if (!f.mode) paint(field,0,f.layout.corner,f.center.x-field.x,f.center.y-field.y,f.radius,f.magnification);
}
