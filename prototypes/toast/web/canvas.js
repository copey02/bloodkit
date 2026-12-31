// Software shader for offline viewers without WebGPU. Cache the backdrop at
// two blur levels. Only pixels in the neighbourhood of each lens are shaded.
function canvasGlass() {
  let src, w, h, blur, sharp, soft, iw, ih, dx, dy;
  const surfaces = new WeakMap();
  const unit = x => Math.max(0, Math.min(x, 1));
  function prepare(view, radius) {
    const {width, height, image} = view;
    if (src === image.src && w === width && h === height && radius === blur) return;
    src = image.src; w = width; h = height; blur = radius;
    const [x, y, sx, sy] = photoCrop(view);
    const ratio = Math.min(1, 1920/Math.max(w,h));
    const c = document.createElement("canvas");
    iw = c.width = Math.ceil(w*ratio); ih = c.height = Math.ceil(h*ratio);
    dx = iw/w; dy = ih/h;
    const g = c.getContext("2d", {willReadFrequently:true});
    g.drawImage(image, -x*dx/sx, -y*dy/sy, dx/sx, dy/sy);
    sharp = g.getImageData(0,0,iw,ih).data;
    if (!blur) { soft = sharp; return }
    // Downsample then upsample with edge-clamped filtering, also on Safari.
    const b = document.createElement("canvas");
    b.width = Math.max(1, Math.round(w/(blur*1.35)));
    b.height = Math.max(1, Math.round(h/(blur*1.35)));
    const small = b.getContext("2d");
    small.imageSmoothingQuality = "high";
    small.drawImage(c,0,0,b.width,b.height);
    g.drawImage(b,0,0,iw,ih);
    soft = g.getImageData(0,0,iw,ih).data;
  }
  return {
    draw(canvas, p, view, s, ratio, dark, opaque) {
      prepare(view, s.blur);
      const scale = Math.min(2, ratio);
      sizeGlass(canvas, p, scale);
      const W = canvas.width, H = canvas.height;
      let surface = surfaces.get(canvas);
      if (!surface || surface.im.width !== W || surface.im.height !== H) {
        const g = canvas.getContext("2d");
        surface = {g, im:g.createImageData(W,H)};
        surfaces.set(canvas, surface);
      }
      const {im, g} = surface, out = im.data;
      const hw=p.w/2, hh=p.h/2, bx=p.bx-p.x, by=p.by-p.y, r=p.radius, pull=p.tension;
      const k = Math.min(p.br*1.8, 8+pull*13);
      const baseR = dark?13:255, baseG = dark?16:255, baseB = dark?21:255;
      out.fill(0);
      for (let j=0; j<H; j++) {
        const y=(j+.5-H/2)/scale, qy=Math.abs(y)-hh+r, ey=Math.max(0,qy);
        if (Math.abs(y) > hh+32 && (p.br<.05 || Math.abs(y-by)>p.br+32)) continue;
        for (let i=0; i<W; i++) {
          const x=(i+.5-W/2)/scale, qx=Math.abs(x)-hw+r, ex=Math.max(0,qx);
          const len=Math.sqrt(ex*ex+ey*ey);
          let sd=len + Math.min(0,Math.max(qx,qy))-r;
          let nx=Math.sign(x)*(len>.001?ex/len:+(qx>qy)), ny=Math.sign(y)*(len>.001?ey/len:+(qy>=qx));
          if (p.br>.05) {
            const tx=x-bx, ty=y-by, l=Math.sqrt(tx*tx+ty*ty);
            const weight=unit(.5+.5*(sd-l+p.br)/k);
            if (weight>0) {
              sd+=(l-p.br-sd)*weight-k*weight*(1-weight);
              nx+=(tx/Math.max(.001,l)-nx)*weight;
              ny+=(ty/Math.max(.001,l)-ny)*weight;
              const norm=1/Math.max(.01,Math.sqrt(nx*nx+ny*ny));
              nx*=norm; ny*=norm;
            }
          }
          if (sd>32) continue;
          const offset=(j*W+i)*4;
          const a=unit(.5-sd*scale), d=Math.max(0,-sd);
          const shadow=a===1 ? 0 : (.16*Math.exp(-Math.max(0,sd-ny*(4+2*pull))*.12)+
            .12*Math.exp(-Math.abs(sd)*.56))*unit((32-sd)/9)*(1-a);
          const alpha=a+shadow;
          if (alpha<=.001) continue;
          let red=0, green=0, blue=0;
          if (a>0 && opaque) {
            red=green=blue=255*(dark?unit(.5+(sd+1.5)*scale):unit(.5-(sd+1.5)*scale));
          } else if (a>0) {
            const t=unit(d/Math.min(13,hh*.55)), rim=1-t*t*(3-2*t);
            const bend=rim*(9.5+7*pull)*s.refraction, mag=1-(.075+.06*pull)*s.refraction;
            const px=Math.max(0,Math.min(iw-1,Math.floor((p.x+x*mag-nx*bend)*dx)));
            const py=Math.max(0,Math.min(ih-1,Math.floor((p.y+y*mag-ny*bend)*dy)));
            const at=(py*iw+px)*4, detail=rim*.86;
            const cr=soft[at]+(sharp[at]-soft[at])*detail;
            const cg=soft[at+1]+(sharp[at+1]-soft[at+1])*detail;
            const cb=soft[at+2]+(sharp[at+2]-soft[at+2])*detail;
            const lum=(cr*.213+cg*.715+cb*.072)*.48;
            const tint=Math.max(.05,Math.min(.98,.44+.51*s.tint-rim*.4-pull*.075));
            const light=Math.abs(nx*.44002+ny*.898)**3;
            const edge=unit(.5+(sd+Math.max(.75,1/scale))*scale);
            const glow=unit(edge*(.24+.73*light)+rim*rim*(.08+.2*pull)*light+
              Math.exp(-Math.abs(d-3.2-pull*2)*.73)*(.09+.18*pull)*light);
            const v=(1-.12*Math.exp(-Math.abs(d-1.65)*1.18))*(1-glow);
            red=((cr*1.48-lum)*(1-tint)+baseR*tint)*v+glow*255;
            green=((cg*1.48-lum)*(1-tint)+baseG*tint)*v+glow*255;
            blue=((cb*1.48-lum)*(1-tint)+baseB*tint)*v+glow*255;
          }
          out[offset]=(red*a+5*shadow)/alpha;
          out[offset+1]=(green*a+9*shadow)/alpha;
          out[offset+2]=(blue*a+22*shadow)/alpha;
          out[offset+3]=alpha*255*p.opacity;
        }
      }
      g.putImageData(im,0,0);
    }
  };
}
