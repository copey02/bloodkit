function sidebarBox(box,view){
  return view.rtl?{...box,x:view.width-box.x-box.w}:box;
}

const cairnSymbols={
  "bookmark":"M5 4.8Q5 2.5 7.4 2.5H16.6Q19 2.5 19 4.8V21.5L12 16.9L5 21.5Z",
  "bookmark.slash":"M5 6.8V21.5L12 16.9L18.4 21M8 2.5H16.6Q19 2.5 19 4.8V14M2 2L22 22",
  "chevron.up.chevron.down":"M5 9L12 2L19 9M5 15L12 22L19 15",
  "arrow.up":"M12 21V3M4.6 10.5L12 3L19.4 10.5",
  "arrow.down":"M12 3V21M4.6 13.5L12 21L19.4 13.5",
  checkmark:"M3 12.5L9.2 18.5L21 5.5",minus:"M4 12H20",
  "doc.on.doc":"M8 16H5Q3 16 3 14V4Q3 2 5 2H13Q15 2 15 4V7M10 7H19Q21 7 21 9V20Q21 22 19 22H10Q8 22 8 20V9Q8 7 10 7Z",
  "point.topleft.down.to.point.bottomright.curvepath":"M7 5A2.5 2.5 0 1 1 2 5A2.5 2.5 0 1 1 7 5M4.5 7.5V9Q4.5 12 8 12H16Q19.5 12 19.5 15V16.5M22 19A2.5 2.5 0 1 1 17 19A2.5 2.5 0 1 1 22 19"
};

function cairnSurface(canvas,redraw,options){
  const layer=()=>document.createElement("canvas");
  const back=layer(),scene=layer(),marks=layer(),g=canvas.getContext("2d"),base=back.getContext("2d"),rows=scene.getContext("2d");
  const paint=sidebarInk(marks,{...cairnSymbols,...options.symbols});
  const cards=canvasGlass(),chrome=canvasGlass(),cache=new Map();
  let engine,closed=false,failed=false,backend,lastBack,serial=0,previousOffset,polish=0;
  function fallback(error){
    if(closed||failed)return;
    failed=true;
    engine?.close();engine=null;
    cache.clear();
    options.onError?.(error);redraw();
  }
  if(options.renderer!=="canvas")webGPU(fallback).then(device=>{
    if(closed||failed)device?.close();
    else if(device){engine=device;cache.clear();redraw()}
  }).catch(fallback);

  function load(src){
    if(!src)return null;
    const image=new Image();
    if(!src.startsWith("data:"))image.crossOrigin="anonymous";
    image.onload=()=>{if(!closed)redraw()};
    image.onerror=()=>{if(!closed)options.onError?.(new Error("Image unavailable"))};
    image.src=src;
    return image;
  }
  const photo=load(options.background),atlas=load(options.atlas);
  function stamp(image){
    image.naturalWidth=image.width;image.naturalHeight=image.height;
    image.src=++serial;
  }
  function prepare(width,height){
    const key=[width,height,photo?.naturalWidth||0].join("/");
    if(key===lastBack)return;
    lastBack=key;
    for(const c of [canvas,back,scene]){c.width=width;c.height=height}
    base.fillStyle="#102936";base.fillRect(0,0,width,height);
    if(photo?.naturalWidth){
      const k=Math.max(width/photo.naturalWidth,height/photo.naturalHeight);
      const w=k*photo.naturalWidth,h=k*photo.naturalHeight;
      base.drawImage(photo,(width-w)*.5,0,w,h);
    }
    base.fillStyle="rgba(3,15,24,.13)";base.fillRect(0,0,width,height);
    stamp(back);
  }
  function draw({frame:f,finish},view){
    if(closed)return;
    const renderer=engine?"WebGPU":"Canvas";
    if(backend!==renderer){
      backend=renderer;canvas.dataset.renderer=renderer;options.onRenderer?.(renderer);
    }
    const {width,height}=view;
    const scale=Math.min(2.5,window.devicePixelRatio||1,4096/Math.max(width,height));
    const W=Math.max(1,Math.round(width*scale)),H=Math.max(1,Math.round(height*scale));
    prepare(W,H);
    // With software glass a full material pass per card can stall touch
    // scrolling. Only subsample the moving lenses. Keep all type and the
    // stationary table backing sharp, then redraw once at rest.
    const scrolling=!engine&&!finish.plate.opaque&&previousOffset!=null&&
      Math.abs(f.offset-previousOffset)>.1;
    previousOffset=f.offset;
    clearTimeout(polish);
    if(scrolling)polish=setTimeout(redraw,105);
    canvas.dataset.sampling=scrolling?"scroll":"full";
    const live=new Set();
    function lenses(destination,source,items,m,software){
      if(!items.length)return;
      if(engine)engine.upload(source);
      const {refraction,saturation,blur,dark_ink,red,green,blue,amount,opaque}=m;
      const uniforms=[refraction,saturation,blur,+dark_ink,red,green,blue,amount];
      for(const lens of items){
        const {id,radius}=lens,b=sidebarBox(lens.box,view);
        const x=b.x+b.w*.5,y=b.y+b.h*.5;
        const detail=source===back?(scrolling&&f.compact ? .5:1):(scrolling ? .625:1.25);
        const ratio=engine?scale:Math.min(scale,detail);
        live.add(id);
        let tmp=cache.get(id);
        if(!tmp){tmp=layer();cache.set(id,tmp)}
        (engine||software).draw(tmp,{x,y,w:b.w,h:b.h,radius,tension:0,bx:x,by:y,br:0,opacity:1},
          {width,height,image:source},uniforms,ratio,opaque);
        const w=tmp.width*scale/ratio,h=tmp.height*scale/ratio;
        destination.drawImage(tmp,Math.round(x*scale-w/2),Math.round(y*scale-h/2),w,h);
      }
    }
    try{
      // First refract the photograph in the cards. Capture the resulting
      // pixels and all scrolling ink together for the fixed glass surfaces.
      rows.drawImage(back,0,0);
      lenses(rows,back,f.cards,finish.cell,cards);
      paint({ink:f.rows},view,scale,atlas);
      rows.drawImage(marks,0,0);
      stamp(scene);
      // The undistorted photograph fills the negative space between pills.
      g.drawImage(back,0,0);
      const b=sidebarBox(f.area,view),y=f.header.y+f.header.h;
      g.save();g.beginPath();
      if(!f.compact&&f.cards.length){
        const plate=f.cards[0],r=sidebarBox(plate.box,view);
        g.roundRect(r.x*scale,r.y*scale,r.w*scale,r.h*scale,plate.radius*scale);
      }else g.rect(b.x*scale,y*scale,b.w*scale,Math.max(0,b.y+b.h-y)*scale);
      g.clip();
      g.drawImage(scene,0,0);g.restore();
      lenses(g,scene,f.lenses,finish.plate,chrome);
      paint({ink:f.ink},view,scale,atlas);
      g.drawImage(marks,0,0);
      for(const [id] of cache)if(!live.has(id))cache.delete(id);
    }catch(error){
      if(!engine)throw error;
      fallback(error);
    }
  }
  return {draw,close(){closed=true;clearTimeout(polish);engine?.close();cache.clear()}};
}
