// Software equivalent of glass/flow.wgsl. Work in local points and
// discard the hollow center of an annulus before sampling the photograph.
function softwareFlow(surface,p,view,sample,scale,solid){
  const {im,g}=surface,{width:W,height:H,data:out}=im;
  const {flow:[kind,width,fraction,start],accent,motion:[wave,glow],tension:pulse}=p;
  const [left,top,dx,dy]=photoCrop(view),px=1/scale,flip=accent[3];
  const unit=v=>Math.max(0,Math.min(1,v));
  const ease=v=>{const x=unit(v);return x*x*(3-2*x)};
  const hw=p.w/2,hh=p.h/2,r=Math.max(.001,width/2),tau=2*Math.PI;
  const path=tau*(hw-r),end=path*(1-fraction),join=ease(end/(1.6*r));
  const bevel=Math.max(.2,Math.min(13,width*.49));
  const step=kind===2?hw-width-16:0;
  function readout(at,radius){
    const peak=Math.max(114.75,out[at],out[at+1],out[at+2]);
    const gain=1-(1-114.75/peak)*(1-ease((radius-.50)/.41));
    for(let n=0;n<3;n++)out[at+n]*=gain;
  }
  out.fill(0);
  for(let j=0;j<H;j++){
    const y=(j+.5-H*.5)*px;
    if(Math.abs(y)>hh+16)continue;
    const skip=Math.sqrt(Math.max(0,step*step-y*y));
    const border=Math.sqrt(Math.max(0,(hw+16)*(hw+16)-y*y));
    const bound=kind===1?hw+16:border;
    const hi=Math.min(W,Math.ceil(W/2+bound*scale));
    for(let i=Math.max(0,Math.floor(W/2-bound*scale));i<hi;i++){
      if(step>0&&i>W/2-skip*scale&&i<W/2+skip*scale)i=Math.floor(W/2+skip*scale);
      const x=(i+.5-W*.5)*px*flip,offset=(j*W+i)*4;
      let sd,nx,ny,cross;
      if(kind===1){
        const ax=x-Math.min(hw-r,Math.max(r-hw,x)),d=Math.sqrt(ax*ax+y*y);
        sd=d-r;nx=ax/Math.max(.001,d);ny=y/Math.max(.001,d);cross=y/r;
      }else{
        const d=Math.sqrt(x*x+y*y),across=d-hw+r;
        const inv=(kind===2?Math.sign(across):1)/Math.max(.001,d);
        sd=kind===2?Math.abs(across)-r:d-hw;
        nx=x*inv;ny=y*inv;cross=kind===2?across/r:d/hw;
      }
      if(sd>16)continue;
      let level,along;
      const bend=1-Math.sqrt(unit(1-cross*cross));
      if(fraction<=0){level=1e4;along=0}
      else if(fraction>=1){level=-1e4;along=1}
      else if(kind===1){
        const u=x+hw;
        level=Math.max(u-p.w*(start+fraction),start>0?p.w*start-u:-1e4)+(bend-.19)*r*(.83+wave*.22);
        along=unit(u/p.w);
      }else if(kind===2){
        let turn=1+Math.atan2(x,-y)/tau-start;
        turn-=Math.floor(turn);
        level=Math.min(Math.max(-turn,turn-fraction),1-turn)*path+(bend-.19)*r*.92*join;
        along=unit(turn/fraction);
      }else{
        const u=x/hw;
        const swell=.017*Math.sin(u*5.4+wave*2)+wave*(.06*Math.sin(u*3.6)+.052*u);
        const arc=(swell-.063*u**6)*ease(Math.min(fraction,1-fraction)/.07);
        level=hh*(1-2*fraction+arc)-y;along=unit(.86-y*.5/hh);
      }
      const a=unit(.5-sd*scale),fill=unit(.5-level*scale);
      if(solid){
        if(!a)continue;
        const edge=unit(.5+(sd+1.4)*scale);
        for(let ch=0;ch<3;ch++){
          const base=(ch===0?.19:ch===1?.22:.28)*(1-fill)+accent[ch]*fill;
          out[offset+ch]=(base+(0.93-base)*edge)*255;
        }
        if(kind===3&&edge===0)readout(offset,0);
        out[offset+3]=a*255;continue;
      }
      const fall=(1-ease((sd-10)/6))*(1-a),haloA=glow*fill*.19*Math.exp(-Math.max(0,sd)*.33);
      const shadow=.32*Math.exp(-Math.max(0,sd-2.3*ny)*.42);
      const alpha=a+(haloA+shadow)*fall;
      if(alpha<.001)continue;
      out[offset+3]=alpha*255;
      if(!a){
        for(let ch=0;ch<3;ch++)out[offset+ch]=accent[ch]*haloA*fall/alpha*255;
        continue;
      }
      const rim=unit(1+sd/bevel);
      const wall=Math.min(12,width*.46)*rim*(.38+1.18*rim);
      const cap=Math.min(4,width*.18)*Math.exp(-Math.abs(level)*.38);
      const zoom=kind===3?.082*(2-ease((level+2)/4)):0;
      const inv=1/Math.max(.1,Math.sqrt(x*x+y*y));
      const tx=kind===1?1:kind===2?-y*inv:0,ty=kind===1?0:kind===2?x*inv:-1;
      const u=left+(p.x+flip*(x-p.strength*(nx*wall+tx*cap+x*zoom)))*dx;
      const v=top+(p.y+y-p.strength*(ny*wall+ty*cap+y*zoom))*dy;
      const key=unit(.5-nx*.30-ny*.40),light=key**5+.79*(1-key)**7;
      const depth=Math.max(0,-sd),edge=unit(.5+(sd+Math.min(1.15,.15*width))*scale);
      const lip=Math.exp(-Math.abs(depth-Math.min(2.25,width*.23))*1.35);
      const spec=Math.exp(-Math.abs(depth-Math.min(3.6,width*.32))*1.1);
      const seam=Math.exp(-Math.abs(level)*1.2),halo=Math.exp(-Math.abs(level)*.24);
      const w=unit(Math.abs(cross)),inner=1-w*w;
      const shine=unit(edge*(.28+.80*light)+spec*light*.63+seam*.59+.11*fill*inner*key);
      const crescent=kind===3?Math.exp(-Math.abs(w-.935)*45)*key**14*.39:0;
      const swell=kind===3?Math.exp(-Math.abs(level+hw*.039)*.54):0;
      for(let ch=0;ch<3;ch++){
        const raw=sample(0,u,v,ch),t=accent[ch];
        const clear=raw*(.75+.14*key)+(ch===0?.10:ch===1?.155:.23)*(.58+.55*w);
        const beam=(t*t+(t-t*t)*(.18+.82*along))*(.71+.26*inner+.19*key)+(.04+.01*ch)*inner;
        let color=clear+(beam+(raw-beam)*(.12+.09*w)-clear)*fill;
        if(kind===3){
          const cold=raw*.49+(ch===0?.04:ch===1?.075:.12);
          color=cold+(beam*(.48+.28*w)+raw*.21-cold)*fill+t*(.16*swell+.24*halo);
        }
        color=color*(1-.33*lip)+t*(glow*(.35*halo+.18*inner*fill)+.17*pulse);
        color+=((ch===0?.97:ch===1?.995:1)-color)*shine;
        out[offset+ch]=(unit(color+crescent)*a+t*haloA*fall)/alpha*255;
      }
      if(kind===3&&w<.91)readout(offset,w);
    }
  }
  g.putImageData(im,0,0);
}
