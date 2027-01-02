// Software implementation of glass/optics.wgsl for offline viewers.
// Cache the photo mip chain once. Moving or changing blur never recaptures it.
function lensNoise(x,y) {
  const phase=x*.06711056+y*.00583715;
  const wave=52.9829189*(phase-Math.floor(phase));
  return (wave-Math.floor(wave)-.5)/255;
}

function canvasGlass() {
  let source, levels;
  const surfaces=new WeakMap();
  const unit=x=>Math.max(0,Math.min(x,1));
  function ease(x) { const t=unit(x); return t*t*(3-2*t) }
  function prepare(image) {
    if (source===image.src) return;
    const ratio=Math.min(1,2048/Math.max(image.naturalWidth,image.naturalHeight));
    const w=Math.max(1,Math.round(image.naturalWidth*ratio)),h=Math.max(1,Math.round(image.naturalHeight*ratio));
    const canvas=document.createElement("canvas"),g=canvas.getContext("2d",{willReadFrequently:true});
    canvas.width=w; canvas.height=h; g.imageSmoothingQuality="high";
    g.drawImage(image,0,0,w,h);
    levels=[g.getImageData(0,0,w,h)];
    while(levels.length<7) {
      const prev=levels[levels.length-1];
      if(prev.width===1 && prev.height===1)break;
      levels.push(half(prev));
    }
    source=image.src;
  }
  // Match the GPU's separable 1:2:1 taps, including the fractional center
  // of an odd-sized level. Clamp each bilinear neighbor to the image.
  function half({width:w,height:h,data:src}) {
    const width=Math.max(1,w>>1),height=Math.max(1,h>>1),stride=4*width;
    const tmp=new Float32Array(stride*h),data=new Uint8ClampedArray(stride*height);
    for(let y=0;y<h;y++)for(let x=0;x<width;x++) {
      const pos=(x+.5)*w/width-.5,ix=Math.floor(pos),f=pos-ix;
      const i=4*(y*w+ix),lo=y*w*4,hi=lo+(w-1)*4;
      const a=Math.max(lo,i-8),b=Math.max(lo,i-4),c=Math.min(hi,i+4);
      const d=Math.min(hi,i+8),e=Math.min(hi,i+12),out=y*stride+x*4;
      for(let k=0;k<4;k++) {
        const first=src[a+k]+2*src[i+k]+src[d+k],next=src[b+k]+2*src[c+k]+src[e+k];
        tmp[out+k]=first+f*(next-first);
      }
    }
    for(let y=0;y<height;y++) {
      const pos=(y+.5)*h/height-.5,iy=Math.floor(pos),f=pos-iy;
      const i=iy*stride,hi=(h-1)*stride;
      const a=Math.max(0,i-2*stride),b=Math.max(0,i-stride),c=Math.min(hi,i+stride);
      const d=Math.min(hi,i+2*stride),e=Math.min(hi,i+3*stride);
      for(let x=0;x<stride;x++) {
        const first=tmp[a+x]+2*tmp[i+x]+tmp[d+x],next=tmp[b+x]+2*tmp[c+x]+tmp[e+x];
        data[y*stride+x]=(first+f*(next-first))/16;
      }
    }
    return {width,height,data};
  }
  function tap(level,u,v,c) {
    const {width,height,data}=levels[level];
    const x=Math.min(width-1,Math.max(0,u*width-.5)),y=Math.min(height-1,Math.max(0,v*height-.5));
    const ix=x|0,iy=y|0,fx=x-ix,fy=y-iy;
    const a=(iy*width+ix)*4+c,b=a+(ix+1<width?4:0),row=iy+1<height?width*4:0;
    const top=data[a]+(data[b]-data[a])*fx;
    return top+(data[a+row]+(data[b+row]-data[a+row])*fx-top)*fy;
  }
  function sample(lod,u,v,c) {
    const l=lod|0;
    const lo=tap(l,u,v,c);
    return (l===lod?lo:lo+(tap(l+1,u,v,c)-lo)*(lod-l))/255;
  }
  return {
    draw(canvas,p,view,glass,ratio,opaque) {
      if (!opaque) prepare(view.image);
      const scale=Math.min(2,ratio), pixel=1/scale;
      sizeGlass(canvas,p,scale);
      const W=canvas.width,H=canvas.height;
      let surface=surfaces.get(canvas);
      if(!surface || surface.im.width!==W || surface.im.height!==H) {
        const g=canvas.getContext("2d");
        surface={g,im:g.createImageData(W,H)};
        surfaces.set(canvas,surface);
      }
      // Spinner and text-only frames can reuse the exact same backdrop.
      const key=[view.width,view.height,p.x,p.y,p.w,p.h,p.radius,p.tension,
        p.bx,p.by,p.br,p.opacity,scale,opaque,...glass];
      if(surface.source===source && surface.key && key.every((v,i)=>v===surface.key[i])) return;
      surface.key=key;
      surface.source=source;
      const {im,g}=surface,out=im.data;
      const [strength,saturation,blur,darkInk,fr,fg,fb,amount]=glass;
      const [left,top,dx,dy]=photoCrop(view);
      const hw=p.w/2,hh=p.h/2,bx=p.bx-p.x,by=p.by-p.y,r=p.radius,pull=p.tension;
      const radius=Math.min(hw,hh),card=ease((radius-22)/42),wall=11+5*card;
      const k=Math.min(p.br*1.8,8+pull*13), bevel=Math.max(.01,Math.min(wall,radius*.44));
      const depth=Math.min(wall,radius*.46)*(1+.30*pull)*strength;
      const lightX=-.54+.36*pull,invLight=1/Math.sqrt(lightX*lightX+.84*.84);
      const frost=ease((blur-1.5)/7.5);
      const sigma=opaque?0:levels[0].width*dx*blur;
      const lod=opaque?0:Math.min(levels.length-1,0.5*Math.log2(1+sigma*sigma/.75));
      out.fill(0);
      for(let j=0;j<H;j++) {
        const y=(j+.5-H/2)*pixel,qy=Math.abs(y)-hh+r,ey=Math.max(0,qy);
        if(Math.abs(y)>hh+32 && (p.br<.05 || Math.abs(y-by)>p.br+32)) continue;
        for(let i=0;i<W;i++) {
          const x=(i+.5-W/2)*pixel,qx=Math.abs(x)-hw+r,ex=Math.max(0,qx);
          const len=Math.sqrt(ex*ex+ey*ey);
          let sd=len+Math.min(0,Math.max(qx,qy))-r;
          let nx=Math.sign(x)*(len>.001?ex/len:+(qx>qy)),ny=Math.sign(y)*(len>.001?ey/len:+(qy>=qx));
          if(p.br>.05) {
            const tx=x-bx,ty=y-by,l=Math.sqrt(tx*tx+ty*ty);
            const weight=unit(.5+.5*(sd-l+p.br)/k);
            if(weight>0) {
              sd+=(l-p.br-sd)*weight-k*weight*(1-weight);
              nx+=(tx/Math.max(.001,l)-nx)*weight;
              ny+=(ty/Math.max(.001,l)-ny)*weight;
              const norm=1/Math.max(.01,Math.sqrt(nx*nx+ny*ny));
              nx*=norm; ny*=norm;
            }
          }
          if(sd>32) continue;
          const offset=(j*W+i)*4;
          const a=unit(.5-sd*scale),d=Math.max(0,-sd);
          const noise=lensNoise(i+.5-W/2,j+.5-H/2);
          const shade=a===1?0:(.15*Math.exp(-Math.max(0,sd-ny*(2.7+1.8*pull))*.17)+
            .055*Math.exp(-Math.abs(sd)*.91))*ease((32-sd)/9);
          const shadow=(shade+noise*unit(shade*255))*(1-a);
          const alpha=a+shadow;
          if(alpha<=.001) continue;
          let red=0,green=0,blue=0;
          if(a>0 && opaque) {
            const line=unit(.5+(sd+1.5)*scale);
            red=fr+(1-2*fr)*line; green=fg+(1-2*fg)*line; blue=fb+(1-2*fb)*line;
          } else if(a>0) {
            const rim=1-ease(d/bevel),si=.988*rim,ci=Math.sqrt(1-si*si),st=si/1.46,ct=Math.sqrt(1-st*st);
            const shift=depth*(si*ct-ci*st)/(ci*ct+si*st);
            const split=shift*.052>.005?Math.min(.55,shift*.052):0;
            const u=left+(p.x+x-nx*shift)*dx,v=top+(p.y+y-ny*shift)*dy;
            const cr=sample(lod,u+nx*split*dx,v+ny*split*dy,0);
            const cg=sample(lod,u,v,1);
            const cb=sample(lod,u-nx*split*dx,v-ny*split*dy,2);
            const lum=(cr*.2126+cg*.7152+cb*.0722)*(1-saturation);
            red=(cr*saturation+lum)*(1-amount)+fr*amount;
            green=(cg*saturation+lum)*(1-amount)+fg*amount;
            blue=(cb*saturation+lum)*(1-amount)+fb*amount;
            const y0=red*.2126+green*.7152+blue*.0722;
            if(darkInk) {
              const lift=frost*(.61-.13*y0),scaleRGB=1-.52*frost;
              red=lift+red*scaleRGB; green=lift+green*scaleRGB; blue=lift+blue*scaleRGB;
              const gain=1/(1+(1.12-.90*frost)*(1-lift-y0*scaleRGB));
              red=1-(1-red)*gain; green=1-(1-green)*gain; blue=1-(1-blue)*gain;
            } else {
              const lift=.035+frost*(.085+.034*card+.34*y0),scaleRGB=.965-.245*frost;
              red=lift+red*scaleRGB; green=lift+green*scaleRGB; blue=lift+blue*scaleRGB;
              const rms=Math.sqrt(.2126*red*red+.7152*green*green+.0722*blue*blue);
              const gain=1/(1+(1.39+.84*card*frost)*rms);
              red*=gain; green*=gain; blue*=gain;
            }
            const edge=unit(.5+(Math.max(.64,.8*pixel)-d)*scale);
            if(edge>0) {
              const light=(nx*lightX-ny*.84)*invLight;
              const l2=light*light,l4=l2*l2;
              const key=light>0?l4*l2:0,fill=light<0?l4*l4:0;
              const grazing=1-ci,g2=grazing*grazing;
              const fresnel=.035+.965*g2*g2*grazing;
              const shine=edge*(.07+.36*key+.22*fill+.22*fresnel);
              red+=(1-red)*shine; green+=(1-green)*shine; blue+=(1-blue)*shine;
            }
            red=unit(red+noise);green=unit(green+noise);blue=unit(blue+noise);
          }
          out[offset]=255*(red*a+.01*shadow)/alpha;
          out[offset+1]=255*(green*a+.02*shadow)/alpha;
          out[offset+2]=255*(blue*a+.04*shadow)/alpha;
          out[offset+3]=alpha*255*p.opacity;
        }
      }
      g.putImageData(im,0,0);
    }
  };
}
