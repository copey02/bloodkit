// Canvas uses the same sRGB transform for the photograph and for every
// refracted sample. The SVG matrix keeps full photo updates off the JS loop.
function glintMatrix({saturation:s,gain,offset,warmth}) {
  const luma=[.2126,.7152,.0722],values=[];
  for(let i=0;i<3;i++){
    const factor=gain*(1+(1-i)*warmth);
    for(let j=0;j<3;j++)values.push(factor*((i===j?s:0)+(1-s)*luma[j]));
    values.push(0,offset);
  }
  return [...values,0,0,0,1,0];
}

// Small software equivalent of glass/drop.wgsl. Only pixels in the rail
// or its moving shadow need to sample the source or run the rim lighting.
function softwareDrop(surface,p,view,sample,scale,solid){
  const {im,g}=surface,{width:W,height:H,data:out}=im;
  const {rail:[run,thickness,center,stops],drop:[hw,hh,level,toggle],accent,palette}=p;
  const [left,top,dx,dy]=photoCrop(view),px=1/scale;
  const unit=x=>Math.max(0,Math.min(1,x));
  const ease=x=>{const t=unit(x);return t*t*(3-2*t)};
  const radius=thickness*.5,r=Math.min(hw,hh),lift=p.tension;
  const bevel=Math.min(11,hh*.44),depth=Math.min(11,hh*.46)*(1+.30*lift)*p.strength;
  const lx=-.56+.30*lift,norm=Math.hypot(lx,.87);
  const track=new Float64Array(4),back=new Float64Array(3);
  function rail(x,y,pixel){
    const d=radius-Math.hypot(Math.max(0,Math.abs(x)-run),y);
    const cover=unit(.5+d/pixel);
    if(!cover){track.fill(0);return}
    let t=toggle?level:unit(.5+(center-x)/pixel),alpha=solid?1:.36+.64*t;
    let tick=0;
    if(stops){
      const step=2*run/stops;
      const stop=Math.min(run,Math.round(Math.abs(x+run)/step)*step-run);
      tick=unit(.5+(Math.min(1.3,radius*.58)-Math.hypot(x-stop,y))/pixel);
      alpha+=(1-alpha)*tick;
    }
    const upper=unit(.5-.5*y/radius);
    const edge=unit(.5+(.85-d)/pixel)*(.06+.22*upper)+toggle*.12*upper*upper;
    for(let c=0;c<3;c++){
      const base=solid?[.39,.42,.47][c]:[.79,.86,.93][c];
      let v=base+(accent[c]-base)*t;
      v+=(.03+.05*c-v)*tick*.76;
      track[c]=(v+(1-v)*edge)*(1-toggle*.10*(1-upper));
    }
    track[3]=cover*alpha;
  }
  out.fill(0);
  for(let j=0;j<H;j++){
    const y=(j+.5-H/2)*px;
    if(Math.abs(y)>Math.max(hh+17,radius+1))continue;
    const qy=Math.abs(y)-hh+r,ey=Math.max(0,qy);
    for(let i=0;i<W;i++){
      const x=(i+.5-W/2)*px*accent[3],rx=x-center;
      if(Math.abs(rx)>hw+17&&(Math.abs(y)>radius+1||Math.abs(x)>run+radius+1))continue;
      const qx=Math.abs(rx)-hw+r,ex=Math.max(0,qx),len=Math.sqrt(ex*ex+ey*ey);
      const sd=len+Math.min(0,Math.max(qx,qy))-r;
      const nx=Math.sign(rx)*(len>.001?ex/len:+(qx>qy)),ny=Math.sign(y)*(len>.001?ey/len:+(qy>=qx));
      const coverage=unit(.5-sd*scale),d=Math.max(0,-sd);
      const shadow=sd>=17?0:.36*Math.exp(-Math.max(0,sd-ny*(2.5+lift))*.39)*ease((17-sd)/7);
      rail(x,y,px);
      const mix=track[3]*(1-shadow)*(1-coverage);
      for(let c=0;c<3;c++)back[c]=track[c]*mix;
      const alpha=coverage+mix+shadow*(1-coverage);
      if(alpha<.001)continue;
      const offset=(j*W+i)*4;
      if(coverage>0){
        if(solid){
          const v=.04+.96*unit(.5+(d-1.6)*scale);
          for(let c=0;c<3;c++)back[c]+=v*coverage;
        }else{
          const si=.988*(1-ease(d/bevel)),ci=Math.sqrt(1-si*si),st=si/1.46,ct=Math.sqrt(1-st*st);
          const bend=.74*depth*(si*ct-ci*st)/(ci*ct+si*st),zoom=(.32+.13*lift)*p.strength;
          const tx=x-rx*zoom-nx*bend,ty=y-y*zoom-ny*bend;
          rail(tx,ty,.68*px);
          const u=left+(p.x+tx*accent[3])*dx,v=top+(p.y+ty)*dy;
          const red=sample(0,u,v,0),green=sample(0,u,v,1),blue=sample(0,u,v,2);
          const light=(nx*lx-ny*.87)/norm;
          const key=Math.max(0,light)**4,bounce=Math.max(0,-light)**6;
          const edge=unit(.5+(Math.max(.88,px)-d)*scale);
          const lip=Math.exp(-Math.abs(d-1.9)*1.72),arc=Math.exp(-Math.abs(d-3.4-lift)*1.03);
          const glow=.072+.08*toggle+.045*lift+.11*Math.max(0,-ny)*Math.exp(-d*.25);
          const shine=unit(edge*(.45+.63*key+.47*bounce)+arc*(.07+.51*key+.52*bounce));
          for(let c=0;c<3;c++){
            const k=c*5;
            let v=unit(palette[k]*red+palette[k+1]*green+palette[k+2]*blue+palette[k+4]);
            v+=(track[c]-v)*(toggle ? .12+.62*Math.exp(-d*.42) : .91)*track[3];
            v+=([.92,.98,1][c]-v)*glow;
            v*=1-lip*.29;
            back[c]+=(v+(1-v)*shine)*coverage;
          }
        }
      }
      for(let c=0;c<3;c++)out[offset+c]=255*back[c]/alpha;
      out[offset+3]=alpha*255*p.opacity;
    }
  }
  g.putImageData(im,0,0);
}
