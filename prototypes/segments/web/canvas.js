// Embedded views without GPU contexts use the same optical profile on a small tile.
// Cache the blurred crops, so only the pixels under the moving lens need resampling.
function canvasGlass(canvas) {
  const ctx=canvas.getContext("2d");
  const frost=document.createElement("canvas"), clear=document.createElement("canvas");
  const tile=document.createElement("canvas"), target=tile.getContext("2d");
  let key="", source, pixels, buffer;
  function lens(f,scale,dark,opaque){
    const left=Math.floor((f.cx-f.w/2)*scale)-1, top=Math.floor((f.cy-f.h/2)*scale)-1;
    const width=Math.ceil(f.w*scale)+3, height=Math.ceil(f.h*scale)+3;
    if(!buffer||width>tile.width||height>tile.height) {
      tile.width=Math.max(tile.width,width+12);
      tile.height=Math.max(tile.height,height+12);
      buffer=target.createImageData(tile.width,tile.height);
    }
    const dst=buffer.data, face=dark?[54,59,66]:[255,255,255];
    const rimSize=Math.min(14,f.h*.34);
    for(let j=0;j<height;j++){
      const y=(top+j+.5)/scale-f.cy, qy=Math.abs(y)-f.h*.5+f.r, by=Math.max(0,qy);
      for(let i=0;i<width;i++){
        const at=(j*tile.width+i)*4;
        const x=(left+i+.5)/scale-f.cx, qx=Math.abs(x)-f.w*.5+f.r, bx=Math.max(0,qx);
        const dist=Math.sqrt(bx*bx+by*by);
        const d=dist+Math.min(Math.max(qx,qy),0)-f.r;
        const alpha=Math.min(1,.5-d*scale);
        if(alpha<=0){dst[at+3]=0;continue}
        const nx=Math.sign(x)*(dist>0?bx/dist:Number(qx>qy));
        const ny=Math.sign(y)*(dist>0?by/dist:Number(qy>=qx));
        const depth=Math.max(0,-d), t=Math.max(0,1-depth/rimSize);
        const rim=t*t*(3-2*t), bend=rim*(10+5*f.lift), zoom=.08+.09*f.lift;
        const u=Math.floor((2*margin+f.cx+x-(nx*bend+x*zoom)*f.style.refraction)*scale);
        const v=Math.floor((2*margin+f.cy+y-(ny*bend+y*zoom)*f.style.refraction)*scale);
        const src=(Math.max(0,Math.min(clear.height-1,v))*clear.width+Math.max(0,Math.min(clear.width-1,u)))*4;
        const milk=opaque?1:.45+f.style.tint*.42-f.lift*.14;
        const spec=Math.abs(nx*.55+ny*.84);
        const edge=Math.max(0,Math.min(1,.5+(d+Math.max(.55,.9/scale))*scale));
        const glint=opaque?0:edge*(.16+.48*spec*spec*spec);
        const phase=(x*.06711056+y*.00583715)*scale,wave=52.9829189*(phase-Math.floor(phase));
        const noise=opaque?0:wave-Math.floor(wave)-.5;
        for(let c=0;c<3;c++){
          dst[at+c]=(pixels[src+c]*(1-milk)+face[c]*milk)*(1-glint)+255*glint+noise;
        }
        dst[at+3]=alpha*255;
      }
    }
    target.putImageData(buffer,0,0,0,0,width,height);
    ctx.drawImage(tile,0,0,width,height,left/scale,top/scale,width/scale,height/scale);
  }
  function crop(target,image,box,scale,blur,grade) {
    const [u,v,sx,sy]=box;
    const g=target.getContext("2d",{willReadFrequently:target===clear});
    target.width=canvas.width+Math.ceil(margin*2*scale);
    target.height=canvas.height+Math.ceil(margin*2*scale);
    g.filter=(grade===1?"saturate(1.86) contrast(1.12) ":grade===2?"grayscale(1) contrast(1.13) ":"")+"blur("+blur*scale+"px)";
    g.drawImage(image,(margin*2-u/sx)*scale,(margin*2-v/sy)*scale,scale/sx,scale/sy);
  }
  function shape(x,y,w,h,r) {
    ctx.beginPath();
    ctx.roundRect(x-w/2,y-h/2,w,h,Math.min(Math.max(0,r),w/2,h/2));
  }
  function outline(x,y,w,h,r,scale,dark) {
    const line=Math.max(.6,1/scale);
    shape(x,y,w-line,h-line,r-line/2);
    const shine=ctx.createLinearGradient(x-w*.18,y-h*.5,x+w*.18,y+h*.5);
    shine.addColorStop(0,"rgba(255,255,255,.9)");
    shine.addColorStop(.4,"rgba(255,255,255,.14)");
    shine.addColorStop(.63,"rgba(255,255,255,.07)");
    shine.addColorStop(1,dark?"rgba(255,255,255,.65)":"rgba(255,255,255,.86)");
    ctx.strokeStyle=shine;ctx.lineWidth=line;ctx.stroke();
  }
  return function draw(image,f,box,scale,dark,grade,opaque) {
    sizeSurface(canvas,f,scale);
    const s=f.style;
    const next=[...box,scale,grade,s.blur,canvas.width,canvas.height].join("|");
    if(next!==key||source!==image.src) {
      crop(frost,image,box,scale,s.blur,grade);
      crop(clear,image,box,scale,s.blur*.24,grade);
      pixels=clear.getContext("2d").getImageData(0,0,clear.width,clear.height).data;
      key=next;source=image.src;
    }
    ctx.setTransform(1,0,0,1,0,0);
    ctx.clearRect(0,0,canvas.width,canvas.height);
    ctx.setTransform(scale,0,0,scale,scale*margin,scale*margin);
    const x=f.cx,y=f.cy,w=f.w,h=f.h,r=f.r;
    ctx.save();
    shape(f.width/2,f.height/2,f.width,f.height,f.radius);ctx.clip();
    ctx.drawImage(frost,-2*margin,-2*margin,frost.width/scale,frost.height/scale);
    const alpha=opaque?1:.29+.47*s.tint+(dark?.09:0);
    ctx.fillStyle=dark?`rgba(16,19,23,${alpha})`:`rgba(252,254,255,${alpha})`;
    ctx.fill();
    outline(f.width/2,f.height/2,f.width,f.height,f.radius,scale,dark);
    shape(x,y,w,h,r);
    ctx.shadowColor=`rgba(0,10,26,${.25+.14*f.lift})`;
    ctx.shadowBlur=scale*5;ctx.shadowOffsetY=scale*2;
    ctx.fillStyle="#172636";ctx.fill();
    ctx.restore();
    lens(f,scale,dark,opaque);
    if(opaque)outline(x,y,w,h,r,scale,dark);
  };
}
