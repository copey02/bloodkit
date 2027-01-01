// Paths use a 24 point grid. A host can supply extra symbol paths keyed
// by the same names it gives the native renderer.
function sidebarInk(canvas,symbols){
  const g=canvas.getContext("2d");
  const family='-apple-system,BlinkMacSystemFont,"Helvetica Neue",Arial,sans-serif';
  const letters=typeof Intl.Segmenter==="function"?new Intl.Segmenter(undefined,{granularity:"grapheme"}):null;
  const paths={
    "sidebar.left":"M5 3.8H19Q22 3.8 22 7V17Q22 20.2 19 20.2H5Q2 20.2 2 17V7Q2 3.8 5 3.8ZM9 4V20M5 8H6M5 11H6",
    "chevron.backward":"M15.5 4L7.5 12L15.5 20",
    "chevron.forward":"M8.5 4L16.5 12L8.5 20",
    "chevron.down":"M4 8L12 16L20 8",
    "xmark":"M5 5L19 19M19 5L5 19",
    "photo.on.rectangle":"M6.5 8Q6.5 5.4 9.2 5.4H20Q22.6 5.4 22.6 8V17Q22.6 19.5 20 19.5H9Q6.5 19.5 6.5 17ZM6.5 15L10 12L14 16L18.5 10.5L22.5 15M10.8 9h.4M16 2.1H4.5Q1.8 2.1 1.8 5V14",
    "mountain.2":"M1.5 19.5L9.7 4.5L18.5 19.5ZM13.2 10.5L16 6.4L23 19.5H18.4M6.6 10.3L9.4 12.4L12.4 9.8",
    "person.2":"M12 8A3.7 3.7 0 1 1 4.6 8A3.7 3.7 0 1 1 12 8M1 20Q1 14 8.2 14Q15.6 14 15.6 20ZM15.3 5.4A3.1 3.1 0 1 1 15.3 11.5M17 14Q23 14.5 23 20H19",
    "car":"M4 10L6 5.8Q6.5 4 8.3 4H15.7Q17.5 4 18.2 5.8L20 10M4 10H20Q22 10 22 12.3V17H2V12.3Q2 10 4 10ZM4 17V20H6.5V17M17.5 17V20H20V17M5 13.4H7M17 13.4H19M1 8L4 10M23 8L20 10",
    "water.waves":[7,12,17].map(y=>"M1 "+y+"q2.6 -3 5.5 0t5.5 0t5.5 0t5.5 0").join(""),
    "folder":"M2 6Q2 3.9 4.4 3.9H9L12 7H20Q22 7 22 9V18Q22 20 20 20H4Q2 20 2 18ZM2 10H22",
    "heart":"M12 21C8 17.7 1.8 13.1 1.8 8.7C1.8 3 8.2 1 12 6.4C15.8 1 22.2 3 22.2 8.7C22.2 13.1 16 17.7 12 21Z",
    "slider.horizontal.3":"M2 5H5M10 5H22M10 5A2.5 2.5 0 1 1 5 5A2.5 2.5 0 1 1 10 5M2 12H14M19 12H22M19 12A2.5 2.5 0 1 1 14 12A2.5 2.5 0 1 1 19 12M2 19H7M12 19H22M12 19A2.5 2.5 0 1 1 7 19A2.5 2.5 0 1 1 12 19",
    ...symbols
  };
  const icons=new Map(Object.entries(paths).map(([k,v])=>[k,new Path2D(v)]));
  function icon(name,b,rtl){
    const flip=rtl&&["chevron.backward","chevron.forward","sidebar.left"].includes(name);
    g.translate(b.x+(flip?b.w:0),b.y);
    g.scale((flip?-1:1)*b.w/24,b.h/24);
    g.lineJoin=g.lineCap="round";
    g.lineWidth=name.startsWith("chevron")?2.9:2;
    if(name==="info.circle"||name==="info.circle.fill"){
      g.beginPath();g.arc(12,12,10,0,Math.PI*2);
      if(name.endsWith(".fill")){g.fill();g.strokeStyle="#202329"}else g.stroke();
      g.beginPath();g.moveTo(12,7);g.lineTo(12,7.3);
      g.moveTo(11,11.1);g.lineTo(12,11.1);g.lineTo(12,17);g.lineTo(13,17);g.stroke();
    }else if(name==="heart.fill")g.fill(icons.get("heart"));
    else g.stroke(icons.get(name)||icons.get("folder"));
  }
  function label(item,b,rtl){
    const {size,weight,align}=item;
    let text=item.text;
    g.font=weight+" "+size+"px "+family;
    g.textBaseline="middle";
    g.textAlign=rtl&&align!=="center"?(align==="left"?"right":"left"):align;
    if(g.measureText(text).width>b.w){
      const chars=letters?Array.from(letters.segment(text),v=>v.segment):Array.from(text);
      let lo=0,hi=chars.length;
      while(lo<hi){
        const n=Math.ceil((hi+lo)/2);
        if(g.measureText(chars.slice(0,n).join("")+"…").width<=b.w)lo=n;else hi=n-1;
      }
      text=chars.slice(0,lo).join("")+"…";
    }
    const x=b.x+(g.textAlign==="center"?b.w/2:g.textAlign==="right"?b.w:0);
    g.fillText(text,x,b.y+b.h*.5+.4);
  }
  return (frame,view,scale)=>{
    const w=Math.round(view.width*scale),h=Math.round(view.height*scale);
    if(canvas.width!==w||canvas.height!==h){canvas.width=w;canvas.height=h}
    g.setTransform(scale,0,0,scale,0,0);
    g.clearRect(0,0,view.width,view.height);
    for(const item of frame.ink){
      const b=sidebarBox(item.box,view);
      g.save();
      g.globalAlpha=item.alpha;
      g.fillStyle=g.strokeStyle="#"+item.color.toString(16).padStart(6,"0");
      if(item.kind==="icon"||item.kind==="text"){
        if(item.color===0xffffff){g.shadowColor="rgba(4,9,17,.54)";g.shadowBlur=3.5*scale;g.shadowOffsetY=scale*.7}
        if(item.kind==="icon")icon(item.text,b,view.rtl);
        else label(item,b,view.rtl);
      }else{
        g.beginPath();g.roundRect(b.x,b.y,b.w,b.h,item.size);
        if(item.kind==="focus"){
          g.strokeStyle="rgba(3,23,51,.68)";g.lineWidth=4;g.stroke();
          g.strokeStyle="#96d5ff";g.lineWidth=2.4;g.stroke();
        }else g.fill();
      }
      g.restore();
    }
  };
}
