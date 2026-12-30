// The image is shared with the Apple demo. WebGPU can sample our texture, but cannot read arbitrary
// page pixels. In the scrollable conversation the browser filters the live DOM under our GPU tint.
async function createGlass(canvas, picture, shader, fail) {
  if (!navigator.gpu) return null;
  const adapter = await navigator.gpu.requestAdapter();
  if (!adapter) return null;
  const device = await adapter.requestDevice();
  device.lost.then(info => { if (info.reason !== "destroyed") fail(info.message); });
  device.addEventListener("uncapturederror", e => fail(e.error.message));
  const context = canvas.getContext("webgpu");
  if (!context) { device.destroy(); return null; }
  const format = navigator.gpu.getPreferredCanvasFormat();
  context.configure({device, format, alphaMode: "premultiplied"});
  const module = device.createShaderModule({code: shader});
  const pipeline = await device.createRenderPipelineAsync({
    layout: "auto", vertex: {module, entryPoint: "vertex"},
    fragment: {module, entryPoint: "glass", targets: [{format}]}
  });
  await picture.decode();
  const w = picture.naturalWidth, h = picture.naturalHeight;
  const levels = 7;
  const texture = device.createTexture({size: [w,h], format: "rgba8unorm", mipLevelCount: levels,
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST | GPUTextureUsage.RENDER_ATTACHMENT});
  // Prepare once. No image readback, texture allocation or JS blur in the frame loop.
  for (let mipLevel = 0; mipLevel < levels; mipLevel++) {
    const size = [w >> mipLevel, h >> mipLevel];
    const src = await createImageBitmap(picture, {resizeWidth:size[0], resizeHeight:size[1], resizeQuality:"high"});
    device.queue.copyExternalImageToTexture({source:src}, {texture, mipLevel}, size);
    src.close();
  }
  const params = new Float32Array(28);
  const buffer = device.createBuffer({size:params.byteLength, usage:GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST});
  const sampler = device.createSampler({magFilter:"linear", minFilter:"linear", mipmapFilter:"nearest"});
  const group = device.createBindGroup({layout:pipeline.getBindGroupLayout(0), entries:[
    {binding:0,resource:{buffer}}, {binding:1,resource:texture.createView()}, {binding:2,resource:sampler}
  ]});
  // Overlay canvases can share the uploaded artwork, shader and device.
  const surfaces = new WeakMap([[canvas, context]]);
  return {
    draw(frame, host, backdrop, style, dark, face, focused, useImage, contrast, target=canvas) {
      if (!surfaces.has(target)) {
        // If the host only supplies one context, let the second surface use browser blur.
        const extra=target.getContext("webgpu");
        if (!extra) return false;
        try { extra.configure({device, format, alphaMode:"premultiplied"}); }
        catch { return false; }
        surfaces.set(target,extra);
      }
      const scale = Math.min(devicePixelRatio, 3);
      const width = Math.round(host.width * scale), height = Math.round(host.height * scale);
      if (!width || !height || !backdrop.width || !backdrop.height) return;
      if (target.width !== width) target.width = width;
      if (target.height !== height) target.height = height;
      const fit = Math.max(backdrop.width / w, backdrop.height / h);
      const u = 1/(w*fit), v = 1/(h*fit);
      const tint = dark ? [36/255,36/255,38/255] : [1,1,1];
      const b = frame.face;
      params.set([host.width, host.height, frame.radius, 1/scale,
        (host.left-backdrop.left-backdrop.width/2)*u+.5, (host.top-backdrop.top-backdrop.height/2)*v+.5, u, v,
        ...tint, style.tint, +dark, style.blur, style.saturation, +useImage,
        b.x,b.y,b.w,b.h, ...face, frame.face_radius, frame.top.h || -10, +focused, +contrast]);
      device.queue.writeBuffer(buffer,0,params);
      const encoder = device.createCommandEncoder();
      const pass = encoder.beginRenderPass({colorAttachments:[{view:surfaces.get(target).getCurrentTexture().createView(),
        clearValue:[0,0,0,0], loadOp:"clear", storeOp:"store"}]});
      pass.setPipeline(pipeline);
      pass.setBindGroup(0,group);
      pass.draw(3);
      pass.end();
      device.queue.submit([encoder.finish()]);
      return true;
    },
    close() { device.destroy(); }
  };
}
