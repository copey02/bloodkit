// The transparent foreground holds the symbols, text and measured PCM
// envelope. The artwork is never copied to this layer.
function transportInk(canvas){
  const g=canvas.getContext("2d");
  const font='-apple-system,BlinkMacSystemFont,"Helvetica Neue",Arial,sans-serif';
  const mid=b=>b.x+b.w/2,cy=b=>b.y+b.h/2;
  const white="#fff",black="#101116";
  function label(value,x,y,size,weight,color,max,align="center"){
    g.font=weight+" "+size+"px "+font;g.textAlign=align;g.textBaseline="middle";
    g.fillStyle=color;
    if(g.measureText(value).width>max){
      const text=Array.from(value);
      let end=0,high=text.length;
      while(end<high){
        const n=Math.ceil((end+high)/2);
        if(g.measureText(text.slice(0,n).join("")+"…").width<=max)end=n;else high=n-1;
      }
      value=text.slice(0,end).join("")+"…";
    }
    g.fillText(value,x,y+.4);
  }
  function pill(x,y,w,h,color){
    if(w<=0||h<=0)return;
    g.fillStyle=color;g.beginPath();g.roundRect(x,y,w,h,Math.min(w,h)/2);g.fill();
  }
  function skip(b,forward){
    g.save();g.translate(mid(b),cy(b));
    g.strokeStyle=white;g.lineWidth=1.85;g.lineJoin="round";g.lineCap="round";
    g.save();if(!forward)g.scale(-1,1);
    g.beginPath();g.arc(0,1,10.1,-.28*Math.PI,1.5*Math.PI);g.lineTo(1.4,-9.1);
    g.moveTo(-1.5,-12);g.lineTo(1.5,-9.1);g.lineTo(-1.5,-6.25);g.stroke();g.restore();
    label("10",0,1,10,650,white,18);g.restore();
  }
  function sound(b,value){
    g.save();g.translate(mid(b)-.5,cy(b));
    g.fillStyle=g.strokeStyle=white;g.lineJoin="round";g.lineCap="round";g.lineWidth=1.9;
    g.beginPath();g.moveTo(-10,3);g.lineTo(-10,-3);g.lineTo(-6.5,-3);
    g.lineTo(-1.4,-7.6);g.lineTo(-1.4,7.6);g.lineTo(-6.5,3);g.closePath();g.fill();g.stroke();
    if(!value){
      g.beginPath();g.moveTo(3,-3.3);g.lineTo(9.6,3.3);g.moveTo(3,3.3);g.lineTo(9.6,-3.3);g.stroke();
    }else{
      for(let n=0;n<(value>.62?3:value>.23?2:1);n++){
        g.beginPath();g.arc(-1.5,0,5+3.65*n,-.68,.68);g.stroke();
      }
    }
    g.restore();
  }
  // Two rounded trapezoids share a seam at rest and separate into pause bars.
  function play(b,t,ink){
    g.save();g.translate(mid(b)+1.1*(1-t),cy(b));
    g.fillStyle=g.strokeStyle=ink;g.lineCap=g.lineJoin="round";g.lineWidth=2.8;
    const slice=(x,y,h,k)=>{
      g.beginPath();g.moveTo(x,-h);g.lineTo(y,-k);g.lineTo(y,k);g.lineTo(x,h);
      g.closePath();g.fill();g.stroke();
    };
    slice(-6.9+.95*t,1-3.9*t,9,4.75+4.25*t);
    slice(1+1.9*t,9.5-3.55*t,4.75+4.25*t,.06+8.94*t);g.restore();
  }
  return function paint(f,design,view,pressed,focus){
    const {style,finish}=design,ink=finish.button.dark_ink?black:white;
    const l=f.layout,{bar,wave,info,gain,sources}=l;
    const {width,height,rtl}=view;
    const scale=Math.max(2,Math.min(3,window.devicePixelRatio||1));
    const top=Math.max(0,Math.floor(Math.min(info.y,bar.y-84)-6));
    const h=Math.ceil(Math.min(height-top,bar.y+bar.h+18-top));
    const w=Math.ceil(width*scale);
    if(canvas.width!==w||canvas.height!==Math.ceil(h*scale)){
      canvas.width=w;canvas.height=Math.ceil(h*scale);
      canvas.style.width=width+"px";canvas.style.height=h+"px";
    }
    canvas.style.top=top+"px";
    g.setTransform(scale,0,0,scale,0,-top*scale);g.clearRect(0,top,width,h);
    if(!bar.w)return;
    const accent="#"+style.accent.toString(16).padStart(6,"0"),s=l.scale;
    g.save();
    if(f.scrubbing){
      label(f.elapsed,mid(f.tip),cy(f.tip)-9,18,680,white,f.tip.w-22);
      label(f.chapter||f.title,mid(f.tip),cy(f.tip)+11,12,550,"#ffffffce",f.tip.w-22);
    } else {
      g.shadowColor="#05060acd";g.shadowBlur=12;g.shadowOffsetY=2;
      const x=rtl?info.x+info.w:info.x,align=rtl?"right":"left";
      label(f.title,x,cy(info)-10*s,Math.min(26*s,info.h*.55),660,white,info.w,align);
      const byline=f.artist+(sources.w?"  ·  "+f.source:"");
      label(byline,x,cy(info)+14*s,Math.min(15*s,info.h*.34),490,"#ffffffca",info.w,align);
    }
    g.restore();
    for(const item of f.targets){
      const b=item.box;
      if(item.id===pressed&&item.id!=="time"&&item.id!=="gain")pill(b.x+3,b.y+3,b.w-6,b.h-6,"#ffffff24");
      if(item.id===focus){
        g.beginPath();g.roundRect(b.x+1,b.y+1,b.w-2,b.h-2,Math.min(b.h,b.w)*.45);
        g.strokeStyle=white;g.lineWidth=2;g.stroke();
      }
      if(item.id==="a"||item.id==="b")label(item.id.toUpperCase(),mid(b),cy(b),14,660,item.selected?ink:"#ffffffbd",b.w);
    }
    skip(l.back,rtl);play(l.play,f.morph,ink);skip(l.forward,!rtl);sound(l.volume,f.volume);
    const axis=cy(wave),at=wave.x+wave.w*(rtl?1-f.fraction:f.fraction),pitch=wave.w/f.heights.length;
    const labelWidth=l.time_width;
    const timeSize=Math.min(13*s,labelWidth/(f.duration.length*.62+.42));
    label(rtl?f.duration:f.elapsed,wave.x-labelWidth*.55,axis,timeSize,580,rtl?"#ffffffb7":white,labelWidth-2);
    label(rtl?f.elapsed:f.duration,wave.x+wave.w+labelWidth*.55,axis,timeSize,580,rtl?white:"#ffffffb7",labelWidth-2);
    for(let i=0;i<f.heights.length;i++){
      const a=(i+.5)/f.heights.length,x=wave.x+(rtl?1-a:a)*wave.w,h=f.heights[i];
      const w=Math.min(2.5,pitch*.61);
      pill(x-w/2,axis-h/2,w,h,a<f.fraction?white:"#ffffff65");
    }
    g.save();g.shadowBlur=7*scale;g.shadowColor=accent;
    pill(at-1.75,axis-17-4*f.lift,3.5,34+8*f.lift,accent);g.restore();
    if(gain.w>12){
      const x=gain.x+6,w=gain.w-12,pos=rtl?1-f.volume:f.volume;
      pill(x,cy(gain)-2,w,4,"#ffffff50");
      pill(x+(rtl?pos*w:0),cy(gain)-2,w*f.volume,4,white);
      pill(x+w*pos-6,cy(gain)-6,12,12,white);
    }
  };
}
