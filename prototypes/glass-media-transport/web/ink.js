function miniInk(canvas){
  const {g,mid,cy,white,black,label,pill,skip,sound,play}=transportInk(canvas);
  function coverArt(image,b,t,accent){
    const r=b.w*(.5-.28*t);
    g.save();
    g.beginPath();g.roundRect(b.x,b.y,b.w,b.h,r);g.clip();
    if(image?.naturalWidth){
      const w=image.naturalWidth,h=image.naturalHeight,s=Math.min(w,h);
      g.drawImage(image,(w-s)/2,(h-s)/2,s,s,b.x,b.y,b.w,b.h);
    }else{
      g.fillStyle="#1f2432";g.fillRect(b.x,b.y,b.w,b.h);
      for(let i=0;i<5;i++){
        const h=[7,15,23,10,6][i];
        pill(mid(b)-12+i*5,cy(b)-h/2,3,h,accent);
      }
    }
    g.lineWidth=1.6;g.strokeStyle="#ffffff54";g.stroke();g.restore();
  }
  function chapter(b,next){
    g.save();g.translate(mid(b),cy(b));if(!next)g.scale(-1,1);
    g.fillStyle=g.strokeStyle="#ffffffdc";g.lineJoin=g.lineCap="round";g.lineWidth=2;
    g.beginPath();g.moveTo(-6.3,-6.2);g.lineTo(3.7,0);g.lineTo(-6.3,6.2);g.closePath();g.fill();g.stroke();
    pill(5.7,-7.7,2.8,15.4,"#ffffffdc");g.restore();
  }
  function wave(f,b,mini,accent,rtl){
    const sign=rtl?-1:1;
    const x=a=>mid(b)+sign*(a-.5)*b.w;
    const axis=cy(b),pitch=b.w/f.heights.length;
    const w=Math.min(2.55,pitch*.66);
    for(let i=0;i<f.heights.length;i++){
      const a=(i+.5)/f.heights.length,h=f.heights[i];
      pill(x(a)-w/2,axis-h/2,w,h,a<f.fraction?accent:"#ffffff84");
    }
    if(mini)return;
    for(const at of f.markers){
      pill(x(at)-1.8,axis-18.2*f.layout.wave_opacity-1.8,3.6,3.6,at<f.fraction?accent:white);
    }
    const h=(37+8*f.lift)*f.layout.wave_opacity;
    g.save();g.shadowBlur=6;g.shadowColor="#0904099a";
    pill(x(f.fraction)-1.65,axis-h/2,3.3,h,white);g.restore();
    g.globalAlpha=f.layout.time_opacity;
    const line=f.layout.readout,width=Math.min(line.w*.31,Math.max(47,f.duration.length*9.6));
    const size=Math.min(12.5*f.layout.scale,width/(f.duration.length*.62+.1));
    const y=cy(line);
    label(rtl?f.duration:f.elapsed,line.x,y,size,570,rtl?"#ffffffbe":white,width,"left");
    label(rtl?f.elapsed:f.duration,line.x+line.w,y,size,570,rtl?white:"#ffffffbe",width,"right");
    label(f.chapter,mid(line),y,Math.min(14,12.5*f.layout.scale),600,
      f.scrubbing?accent:"#ffffffcb",line.w-2*width-10);
  }
  return function paint(f,design,view,pressed,focus,cover){
    const {style,finish}=design,ink=finish.button.dark_ink?black:white;
    const l=f.layout,{bar,info,gain,sources}=l;
    const {width,height,rtl}=view;
    const scale=Math.max(2,Math.min(3,window.devicePixelRatio||1));
    // A fixed maximum height avoids resizing the ink texture on every
    // animation frame while keeping large artwork out of the hot path.
    const top=Math.max(0,Math.floor(bar.y+bar.h-296));
    const h=Math.min(height-top,312),w=Math.ceil(width*scale);
    if(canvas.width!==w||canvas.height!==Math.ceil(h*scale)){
      canvas.width=w;canvas.height=Math.ceil(h*scale);
      canvas.style.width=width+"px";canvas.style.height=h+"px";
    }
    canvas.style.top=top+"px";
    g.setTransform(scale,0,0,scale,0,-top*scale);g.clearRect(0,top,width,h);
    if(!bar.w)return;
    const accent="#"+style.accent.toString(16).padStart(6,"0"),s=l.scale,t=l.progress;
    const x=rtl?info.x+info.w:info.x,align=rtl?"right":"left";
    coverArt(cover,l.cover,t,accent);
    g.save();g.shadowColor="#000a";g.shadowBlur=7;g.shadowOffsetY=1;
    label(f.title,x,cy(info)-(f.artist?9.5*s:0),Math.min(21,(16+2*t)*s),650,white,info.w,align);
    label(f.artist,x,cy(info)+10.5*s,Math.min(16,(13+t)*s),490,"#ffffffcb",info.w,align);
    g.restore();
    if(l.mini_wave.w){
      g.save();g.globalAlpha=Math.max(0,1-t/.36);
      wave(f,l.mini_wave,true,accent,rtl);g.restore();
    }
    if(l.available){
      g.save();g.translate(mid(l.expand),cy(l.expand));
      g.lineWidth=2.4;g.strokeStyle="#ffffffec";g.lineCap=g.lineJoin="round";
      const rise=3.5*(1-2*t);
      g.beginPath();g.moveTo(-7,rise);g.lineTo(0,-rise);g.lineTo(7,rise);g.stroke();g.restore();
    }
    if(l.header_opacity>0){
      g.save();g.globalAlpha=l.header_opacity;
      if(sources.w===44){
        label(f.alternate?"B ⇄":"A ⇄",mid(sources),cy(sources),12,650,white,40);
      }else if(sources.w){
        for(const b of [false,true]){
          const x=sources.x+((b!==rtl)?66:22);
          label(b?"B":"A",x,cy(sources),14,650,b===f.alternate?ink:"#ffffffce",30);
        }
      }
      g.globalAlpha=l.wave_opacity;
      if(l.wave_opacity)wave(f,l.wave,false,accent,rtl);
      g.globalAlpha=l.detail;
      skip(l.back,rtl);skip(l.forward,!rtl);
      if(l.previous.w){chapter(l.previous,rtl);chapter(l.next,!rtl)}
      g.globalAlpha=l.footer_opacity;
      if(f.choosing){
        for(const item of f.rates||[]){
          label(item.id,mid(item.box),cy(item.box),13,620,item.selected?ink:white,item.box.w-2);
        }
      }else{
        sound(l.mute,f.volume);
        const x=gain.x,y=cy(gain),w=gain.w;
        const thumb=x+(rtl?1-f.volume:f.volume)*w;
        pill(x,y-2.4,thumb-x-8,4.8,rtl?"#ffffff52":white);
        pill(thumb+8,y-2.4,x+w-thumb-8,4.8,rtl?white:"#ffffff52");
        pill(thumb-8,y-8,16,16,"#ffffff42");
        label(f.rate,mid(l.speed),cy(l.speed),14,650,white,l.speed.w-5);
      }
      g.restore();
    }
    play(l.play,f.morph,ink);
    for(const item of f.targets){
      const b=item.box;
      if(item.id===pressed&&!["time","gain","handle"].includes(item.id))pill(b.x+3,b.y+3,b.w-6,b.h-6,"#ffffff28");
      if(item.id===focus){
        g.beginPath();g.roundRect(b.x+1,b.y+1,b.w-2,b.h-2,Math.min(b.h,b.w)*.45);
        g.strokeStyle=white;g.lineWidth=2;g.stroke();
      }
    }
  };
}

// Cadence caches each optical surface by geometry and material. Only the
// playhead and ink advance with time. Controls with new geometry resample.
function miniLenses(f,lens,plate,button){
  const l=f.layout,{bar,play,sources,choices,gain,speed,footer_opacity:detail}=l;
  lens("bar",bar,l.radius,plate,.27*4*l.progress*(1-l.progress));
  const press=4*f.morph*(1-f.morph);
  const inset=2+1.7*press,d=play.w-2*inset;
  lens("action",{x:play.x+inset,y:play.y+inset,w:d,h:d},d/2,button,.27+.45*press);
  if(sources.w&&l.header_opacity){
    lens("sources",{...sources,y:sources.y+5,h:34},17,plate,0,l.header_opacity);
    if(sources.w>44)lens("mix",{x:sources.x+3+41*f.slide,y:sources.y+8,w:41,h:28},14,button,.2,l.header_opacity);
  }
  if(!detail)return;
  if(f.choosing){
    lens("rates",{...choices,y:choices.y+3,h:38},19,plate,0,detail);
    const box=f.rates.find(t=>t.selected).box;
    if(box)lens("selected",{x:box.x+2,y:box.y+6,w:box.w-4,h:32},16,button,.2,detail);
  }else{
    lens("rate",{...speed,y:speed.y+5,h:34},17,plate,.2,detail);
    const rtl=gain.x>speed.x;
    const x=gain.x+(rtl?1-f.volume:f.volume)*gain.w;
    lens("knob",{x:x-10,y:gain.y+12,w:20,h:20},10,button,.32,detail);
  }
}
