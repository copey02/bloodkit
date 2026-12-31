// Software implementation of glass/optics.wgsl for offline viewers.
// Cache the photo mip chain once. Moving or changing blur never recaptures it.
function canvasGlass() {
  let source, levels;
  const surfaces=new WeakMap();
  const unit=x=>Math.max(0,Math.min(x,1));
  function ease(x) { const t=unit(x); return t*t*(3-2*t) }
  function prepare(image) {
    if (source===image.src) return;
    const ratio=Math.min(1,2048/Math.max(image.naturalWidth,image.naturalHeight));
    const w=Math.max(1,Math.round(image.naturalWidth*ratio)),h=Math.max(1,Math.round(image.naturalHeight*ratio));
    levels=[];
    const canvas=document.createElement("canvas"),g=canvas.getContext("2d",{willReadFrequently:true});
    for(let i=0;i<7;i++) {
      const width=canvas.width=Math.max(1,w>>i), height=canvas.height=Math.max(1,h>>i);
      g.imageSmoothingQuality="high";
      g.drawImage(image,0,0,width,height);
      levels.push({width,height,data:g.getImageData(0,0,width,height).data});
      if(width===1 && height===1) break;
    }
    source=image.src;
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
      const k=Math.min(p.br*1.8,8+pull*13), bevel=Math.max(.01,Math.min(11,hh*.44));
      const depth=Math.min(11,hh*.46)*(1+.30*pull)*strength;
      const lightX=-.54+.36*pull,invLight=1/Math.sqrt(lightX*lightX+.84*.84);
      const pxRadius=opaque?0:levels[0].width*dx*blur*1.8;
      out.fill(0);
      for(let j=0;j<H;j++) {
        const y=(j+.5-H/2)*pixel,qy=Math.abs(y)-hh+r,ey=Math.max(0,qy);
        if(Math.abs(y)>hh+32 && (p.br<.05 || Math.abs(y-by)>p.br+32)) continue;
        const guard=1-ease((Math.abs(y)/Math.max(hh,.1)-.44)/.4);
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
          const shadow=a===1?0:(.15*Math.exp(-Math.max(0,sd-ny*(3.5+1.8*pull))*.145)+
            .13*Math.exp(-Math.abs(sd)*.68))*ease((32-sd)/9)*(1-a);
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
            const lod=Math.min(levels.length-1,Math.log2(Math.max(1,pxRadius*(1-rim))));
            const cr=sample(lod,u+nx*split*dx,v+ny*split*dy,0);
            const cg=sample(lod,u,v,1);
            const cb=sample(lod,u-nx*split*dx,v-ny*split*dy,2);
            const lum=(cr*.2126+cg*.7152+cb*.0722)*(1-saturation);
            const tint=amount*(1-.64*rim);
            red=unit((cr*saturation+lum)*(1-tint)+fr*tint);
            green=unit((cg*saturation+lum)*(1-tint)+fg*tint);
            blue=unit((cb*saturation+lum)*(1-tint)+fb*tint);
            if(d<13) {
              const light=(nx*lightX-ny*.84)*invLight;
              const l2=light*light,l4=l2*l2;
              const key=light>0?l4*l2:0,fill=light<0?l4*l4:0;
              const grazing=1-ci,g2=grazing*grazing;
              const fresnel=.035+.965*g2*g2*grazing;
              const edge=unit(.5+(Math.max(.76,pixel)-d)*scale);
              const arc=Math.exp(-Math.abs(d-2.85-pull*1.6)*1.30);
              const shine=unit(edge*(.14+.67*key+.49*fill+.4*fresnel)+
                arc*(.19+.29*pull)*(.18+.65*key+fill)+fresnel*rim*(.18+.34*pull));
              const gain=(1-Math.exp(-Math.abs(d-1.32)*1.85)*(.18+.14*darkInk))*(1-shine);
              red=red*gain+shine; green=green*gain+shine; blue=blue*gain+shine;
            }
            const band=guard*ease((d-4)/8);
            if(darkInk) {
              const l=red*.2126+green*.7152+blue*.0722;
              const lift=band*unit((.515-l)/Math.max(.001,1-l));
              red+=(1-red)*lift; green+=(1-green)*lift; blue+=(1-blue)*lift;
            } else {
              const rms=Math.sqrt(.2126*red*red+.7152*green*green+.0722*blue*blue);
              const gain=1-band*unit(1-.414/Math.max(.001,rms));
              red*=gain; green*=gain; blue*=gain;
            }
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
