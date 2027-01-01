      if(item.kind==="photo"){
        const tile=item.weight-1;
        g.beginPath();g.roundRect(b.x,b.y,b.w,b.h,item.size);g.clip();
        if(atlas?.naturalWidth){
          const w=atlas.naturalWidth/4,h=atlas.naturalHeight/4;
          g.drawImage(atlas,(tile%4)*w+3,Math.floor(tile/4)*h+3,w-6,h-6,b.x,b.y,b.w,b.h);
        }else{
          g.fillStyle="#ffffff24";g.fillRect(b.x,b.y,b.w,b.h);
        }
      }else if(item.kind==="stroke"){
        g.beginPath();g.roundRect(b.x,b.y,b.w,b.h,item.size);
        g.lineWidth=1.3;g.stroke();
      }else
