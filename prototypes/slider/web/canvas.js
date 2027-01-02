// The embedded viewer can have a 2D canvas without a WebGPU adapter. Keep a
// blurred crop per rail and evaluate the optical profile on just the moving tiles.
function canvasGlass(canvas) {
  const output=canvas.getContext("2d");
  const crop=document.createElement("canvas"), sample=crop.getContext("2d",{willReadFrequently:true});
  const tile=document.createElement("canvas"), lens=tile.getContext("2d");
  let pixels,source,key,buffer;
  const cap=x=>Math.min(1,Math.max(0,x));
  function line(g,x,to,y,width,color) {
    g.beginPath();g.moveTo(x,y);g.lineTo(to,y);
    g.lineCap="round";g.strokeStyle=color;g.lineWidth=width;g.stroke();
  }
  return function draw(image,f,box,scale,dark,grade,opaque,ticks) {
    sizeSurface(canvas,f,scale);
    const {a,b,style:s,start,end,thickness:h}=f, cy=f.height/2;
    const signature=[...box,scale,canvas.width,canvas.height,s.blur].join("/");
    if(key!==signature||image.src!==source) {
      const [u,v,sx,sy]=box;
      crop.width=canvas.width;crop.height=canvas.height;
      sample.filter="blur("+s.blur*.37*scale+"px)";
      sample.drawImage(image,(margin-u/sx)*scale,(margin-v/sy)*scale,scale/sx,scale/sy);
      pixels=sample.getImageData(0,0,crop.width,crop.height).data;
      key=signature;source=image.src;
    }
    output.resetTransform();
    output.clearRect(0,0,canvas.width,canvas.height);
    output.setTransform(scale,0,0,scale,margin*scale,margin*scale);
    const ink=dark?[247,252,255]:[18,31,48], face=dark?[156,173,191]:[255,255,255];
    const fill=rgb(s.accent).map(x=>Math.round(x*255)), railAlpha=opaque?1:dark?.5:.37;
    const from=f.range?a.x:start,to=f.range?b.x:a.x;
    const lo=Math.min(from,to),hi=Math.max(from,to);
    if(ticks){
      for(let i=0;i<=ticks;i++){
        const x=start+(end-start)*i/ticks;
        const major=i%5===0, half=major?10:6;
        output.fillStyle=`rgba(${ink},${major?.84:.54})`;
        output.fillRect(x-(major?1:.68),cy-2-half,major?2:1.36,2*half);
      }
      const color=output.createLinearGradient(start,0,end,0);
      color.addColorStop(0,"#0e78ff");color.addColorStop(1,"#ff9614");
      line(output,start,end,cy+13,Math.max(2,h*.5),color);
    } else {
      line(output,start,end,cy,h,`rgba(${ink},${railAlpha})`);
      line(output,from,to,cy,h,`rgb(${fill})`);
    }
    function paint({x:cx,w,h:heightPt,lift}) {
      const left=Math.floor((cx-w*.5)*scale)-1,top=Math.floor((cy-heightPt*.5)*scale)-1;
      const width=Math.ceil(w*scale)+3,rows=Math.ceil(heightPt*scale)+3;
      if(!buffer || width>tile.width || rows>tile.height) {
        tile.width=Math.max(width+16,tile.width);tile.height=Math.max(rows+12,tile.height);
        buffer=lens.createImageData(tile.width,tile.height);
      }
      const dst=buffer.data, r=Math.min(w,heightPt)*.5, wall=Math.max(.65,1/scale);
      for(let j=0;j<rows;j++) {
        const y=(top+j+.5)/scale-cy, dy=Math.sign(y)*Math.max(0,Math.abs(y)-heightPt*.5+r);
        for(let i=0;i<width;i++) {
          const x=(left+i+.5)/scale-cx, dx=Math.sign(x)*Math.max(0,Math.abs(x)-w*.5+r);
          const at=(j*tile.width+i)*4;
          const length=Math.sqrt(dx*dx+dy*dy),d=length-r;
          const aa=cap(.5-d*scale);
          if(!aa){dst[at+3]=0;continue}
          const nx=dx/Math.max(length,.0001),ny=dy/Math.max(length,.0001);
          const depth=Math.max(0,-d),t=cap(1-depth/(r*.7)),rim=t*t*(3-2*t);
          const bend=rim*(4.8+lift*2.7),zoom=.15+.09*lift;
          const px=cx+x-(nx*bend+x*zoom)*s.refraction,py=y-(ny*bend+y*zoom)*s.refraction;
          const u=Math.max(0,Math.min(crop.width-1,Math.floor((margin+px)*scale)));
          const v=Math.max(0,Math.min(crop.height-1,Math.floor((margin+cy+py)*scale)));
          const offset=(v*crop.width+u)*4;
          const active=px>=lo&&px<=hi;
          let stripeColor=active?fill:ink;
          let stripe=cap(.5+(h*.5-Math.abs(py))*scale)*(active?1:railAlpha);
          if(ticks){
            const k=Math.round((px-start)/(end-start)*ticks);
            const major=k%5===0;
            const local=Math.abs(px-(start+k/ticks*(end-start)));
            stripe=cap(.5+((major?1.05:.68)-local)*scale)*(major?.84:.54);
            if(k<0||k>ticks||Math.abs(py+2)>(major?10:6))stripe=0;
            stripeColor=ink;
          } else if(px<Math.min(start,end)||px>Math.max(start,end))stripe=0;
          const milk=cap(.43+.48*s.tint-.25*lift);
          const light=Math.abs(nx*.48+ny*.88)**3;
          const edge=cap(.5+(d+wall)*scale);
          const shine=cap(edge*(.22+.55*light));
          const phase=(x*.06711056+y*.00583715)*scale,wave=52.9829189*(phase-Math.floor(phase));
          const noise=wave-Math.floor(wave)-.5;
          const needle=ticks&&Math.abs(x)<1&&Math.abs(y)<heightPt*.27;
          for(let c=0;c<3;c++) {
            const n=c*4;
            const raw=cap((pixels[offset]*grade[n]+pixels[offset+1]*grade[n+1]+pixels[offset+2]*grade[n+2])/255+grade[n+3])*255;
            const base=raw+(stripeColor[c]-raw)*stripe*.72;
            const body=base+(face[c]-base)*milk;
            let color=body+(255-body)*shine+noise;
            if(opaque)color=(depth>1.5)!==dark?255:30;
            dst[at+c]=needle?ink[c]:color;
          }
          dst[at+3]=255*aa;
        }
      }
      lens.putImageData(buffer,0,0,0,0,width,rows);
      output.save();
      output.shadowColor=`rgba(0,12,30,${.32+.13*lift})`;
      output.shadowBlur=scale*4;output.shadowOffsetY=scale*(1.5+lift*2);
      output.drawImage(tile,0,0,width,rows,left/scale,top/scale,width/scale,rows/scale);
      output.restore();
    }
    paint(a);if(f.range)paint(b);
  };
}
