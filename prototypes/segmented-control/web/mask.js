const prismFont=(size,weight=590)=>weight+" "+size+"px system-ui, sans-serif";
function prismIcon(ctx,symbol) {
  // Paths in a 24 pt square. A host can supply its own path painter.
  const ring=(x,y,r)=>{ctx.beginPath();ctx.arc(x,y,r,0,Math.PI*2);ctx.stroke()};
  ctx.lineWidth=2;ctx.lineJoin="round";ctx.lineCap="round";
  if(symbol==="photo") {
    ctx.beginPath();ctx.roundRect(2,2.7,20,18.6,3.8);ctx.stroke();
    ctx.stroke(new Path2D("M2.3 16l5.4-5.4q1.2-1.2 2.5.1l8.5 8.6M15 15.4l2.1-2.1q1.1-1 2.1 0l2.8 2.8"));
    ctx.beginPath();ctx.arc(16.5,8,1.9,0,Math.PI*2);ctx.fill();
  } else if(symbol==="slider.horizontal.3") {
    ctx.stroke(new Path2D("M2 5h4m5 0h11M2 12h11m5 0h4M2 19h5m5 0h10"));
    ring(8.5,5,2.45);ring(15.5,12,2.45);ring(9.5,19,2.45);
  } else if(symbol==="circle.lefthalf.filled") {
    ring(12,12,10);ctx.beginPath();ctx.arc(12,12,10,Math.PI/2,Math.PI*1.5);ctx.fill();
  } else return false;
  return true;
}

function prismMask(model,layout,items,displayScale,rtl,drawIcon) {
  // The ray interpolates between source texels. Keep two per point even
  // at 1× so small counters and stems survive the second sample.
  const scale=Math.max(2,displayScale);
  const {rail:r,font}=layout;
  const canvas=document.createElement("canvas");
  canvas.width=Math.ceil(r.width*scale);canvas.height=Math.ceil(r.height*scale);
  const g=canvas.getContext("2d");
  g.scale(scale,scale);g.fillStyle=g.strokeStyle="#fff";
  g.font=prismFont(font);g.textBaseline="alphabetic";g.direction=rtl?"rtl":"ltr";
  const anchor=(x,w=0)=>rtl?r.width-x-w:x;
  function label(value,x,y,max) {
    let text=value;
    if(g.measureText(text).width>max+.01) {
      const parts=typeof Intl.Segmenter==="function"?
        [...new Intl.Segmenter().segment(value)].map(x=>x.segment):Array.from(value);
      let lo=0,hi=parts.length;
      while(lo<hi) {
        const mid=Math.ceil((lo+hi)/2);
        if(g.measureText(parts.slice(0,mid).join("")+"…").width<=max) lo=mid;
        else hi=mid-1;
      }
      text=parts.slice(0,lo).join("")+"…";
    }
    const m=g.measureText("H");
    const baseline=y+(m.actualBoundingBoxAscent-m.actualBoundingBoxDescent)/2;
    g.textAlign="center";
    g.fillText(text,anchor(x+max/2),baseline,max);
  }
  const cells=items.map((item,i)=>{
    const cell=model.cell(i,g.measureText(item.label).width);
    const k=cell.ink,b=k.badge;
    g.save();g.globalAlpha=item.disabled ? .46 : 1;
    if(r.icon) {
      g.save();g.translate(anchor(k.icon_x),k.icon_y);
      g.scale(r.icon/24,r.icon/24);g.translate(-12,-12);
      if(!drawIcon?.(g,item.symbol) && !prismIcon(g,item.symbol)) {
        g.font=prismFont(19);g.textAlign="center";g.fillText(Array.from(item.label)[0]||"?",12,19,21);
      }
      g.restore();
    }
    if(r.label) label(item.label,k.text_x,k.text_y,k.text_width);
    if(b.w) {
      g.beginPath();g.roundRect(anchor(b.x,b.w),b.y,b.w,b.h,b.h/2);g.fill();
      g.globalAlpha=1;g.globalCompositeOperation="destination-out";
      g.font=prismFont(cell.badge.length>2?10.5:11.5,700);
      label(cell.badge,b.x+1.5,b.y+b.h/2,b.w-3);
    }
    g.restore();
    return cell;
  });
  return {canvas,cells,scale};
}
