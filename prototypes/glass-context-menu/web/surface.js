// Keep the optical plate separate from the accessibility tree. Moving the
// selection does not re-filter the photograph or replace the focused nodes.
function menuSurface(stage,card,model,host,childId) {
  const meter=photoMeter(),cpu=canvasGlass();
  const layers=[0,1].map(()=>{
    const el=document.createElement("canvas");
    el.className="optics"; el.hidden=true;
    el.setAttribute("aria-hidden","true");
    stage.insertBefore(el,card);
    return el;
  });
  const pill=document.createElement("div");
  pill.className="highlight"; pill.setAttribute("aria-hidden","true");
  let previous="",signature="",buttons=[],lastImage,device;
  const px=n=>n+"px";
  function content(f,style,sub,opens,held) {
    const key=JSON.stringify([f.page,f.title,f.heading,f.quick,f.rows,f.flipped,style.icons,f.scale,host.touch()]);
    if (key!==signature) {
      signature=key;
      card.replaceChildren(pill);
      card.setAttribute("aria-label",f.title||"Actions");
      card.style.setProperty("--type",f.scale);
      if(f.heading){
        const heading=document.createElement("div");
        heading.className="section";heading.textContent=f.heading;
        heading.style.top=px(f.heading_y);card.append(heading);
      }
      for(const {index,box} of f.quick){
        const {item}=f.rows[index],b=document.createElement("button");
        b.type="button";b.tabIndex=-1;b.className="quick";
        b.dataset.index=index;b.dataset.panel=sub?"sub":"main";b.dataset.quick=item.id;
        b.setAttribute("aria-label",item.label);
        b.setAttribute("role","menuitem");b.disabled=item.disabled;
        if(item.destructive)b.setAttribute("data-danger","");
        Object.assign(b.style,{insetInlineStart:px(box.x),top:px(box.y),width:px(box.w),height:px(box.h)});
        if(Object.hasOwn(icons,item.symbol))b.append(symbol(item.symbol,19));
        else b.textContent=item.label.slice(0,1);
        card.append(b);
      }
      buttons=f.rows.map(({index,item,y,h},i)=>{
        if (item.separate) {
          const sep=document.createElement("div"); sep.className="separator";
          const last=f.rows[i-1];
          sep.style.top=px(last?(last.y+last.h+y)/2:y-3);
          sep.setAttribute("role","separator"); card.append(sep);
        }
        const b=document.createElement("button");
        b.id=card.id+"-row-"+i; b.type="button"; b.tabIndex=-1;
        b.dataset.index=index; b.dataset.id=item.id; b.dataset.panel=sub?"sub":"main";
        b.style.top=px(y); b.style.height=px(h);
        b.setAttribute("role",item.checkable?"menuitemcheckbox":"menuitem");
        if (item.checkable) b.setAttribute("aria-checked",String(item.checked));
        if (item.disabled) b.setAttribute("aria-disabled","true");
        if (item.destructive) b.setAttribute("data-danger","");
        if (index===-2) b.setAttribute("data-back","");
        if (item.child) b.setAttribute("aria-haspopup","menu");
        if (item.keys) b.setAttribute("aria-keyshortcuts",item.keys.replace("⇧","Shift+").replace("⌥","Alt+").replace("⌘","Meta+"));
        if ((style.icons||index<0||item.swatch) && (item.symbol||item.swatch)) {
          const name=item.swatch?"circle.fill":item.symbol;
          const icon=Object.hasOwn(icons,name)?symbol(name,18*f.scale):document.createElement("span");
          if (item.swatch) {
            icon.classList.add("swatch");
            icon.style.color="#"+(item.swatch&0xffffff).toString(16).padStart(6,"0");
          }
          if (index===-2) icon.classList.add("arrow");
          b.append(icon);
        }
        const label=document.createElement("span"); label.textContent=item.label; b.append(label);
        let tail;
        if (item.child) {
          tail=symbol(f.flipped?"prev":"next",13*f.scale);
          tail.classList.add("arrow");
        } else if (item.checked) tail=symbol("checkmark",16*f.scale);
        else if (item.keys && !host.touch()) {
          tail=document.createElement("kbd"); tail.textContent=item.keys; tail.setAttribute("aria-hidden","true");
        }
        if (tail) { tail.classList.add("tail"); b.append(tail) }
        card.append(b); return b;
      });
    }
    const active=f.rows.findIndex(r=>r.index===f.active);
    if (active<0) card.removeAttribute("aria-activedescendant");
    else card.setAttribute("aria-activedescendant",buttons[active].id);
    const branch=!sub && opens;
    const strength=f.highlight;
    const size=f.rows[0]?.h||0;
    const y=Math.max(0,Math.min(f.pill,f.body.h-size));
    const lit=f.rows.findIndex(r=>Math.abs(r.y-y)<r.h*.48);
    pill.hidden=strength<.01;
    pill.toggleAttribute("data-danger",!!f.rows[lit]?.item.destructive);
    pill.toggleAttribute("data-branch",branch);
    pill.toggleAttribute("data-pressed",held);
    Object.assign(pill.style,{height:px(size),opacity:strength,
      borderRadius:px(Math.max(0,f.radius-6)),
      transform:"translate3d(0,"+px(y)+",0) scale("+(held ? .98 : 1)+")"});
    buttons.forEach((b,i)=>{
      b.toggleAttribute("data-lit",!branch && i===lit && strength>.57);
      b.toggleAttribute("data-active",i===active);
      if (f.rows[i].item.child) {
        b.setAttribute("aria-expanded",String(branch && i===active));
        if (branch && i===active) b.setAttribute("aria-controls",childId);
        else b.removeAttribute("aria-controls");
      }
    });
  }
  function hide() {
    card.hidden=true;
    for (const c of layers) c.hidden=true;
    previous="";
  }
  function draw(f,flags) {
    const {sub,branch,held,opened,progress,view,dx,dy,rtl,opaque,width}=flags;
    if (!f.body.w || !f.body.h || progress<=0 && !opened) { hide(); return }
    const style=host.style(),r=f.body;
    const x=rtl?width-r.x-r.w:r.x;
    const ox=rtl?r.w-f.origin.x:f.origin.x,oy=f.origin.y;
    const t=Math.max(0,progress)*f.progress;
    const alpha=Math.min(1,Math.max(0,t*1.6));
    const zoom=1-(1-t)*(.05+.05*style.liquid);
    const tx=x+ox*(1-zoom),ty=r.y+oy*(1-zoom);
    const p={x:dx+tx+r.w*zoom/2,y:dy+ty+r.h*zoom/2,w:r.w*zoom,h:r.h*zoom,
      radius:f.radius*zoom,side:0,offset:0,arrow:0,tension:Math.min(1,Math.abs(1-t))*style.liquid,opacity:alpha};
    const luma=meter(view,{...p,x:dx+x+r.w/2,y:dy+r.h/2,w:r.w,h:r.h});
    const g=model.glass(luma,host.dark(),opaque);
    card.hidden=false; card.inert=!opened;
    card.toggleAttribute("data-dark-ink",!!g.uniforms[3]);
    card.toggleAttribute("data-dark-accent",g.darkAccentInk);
    card.toggleAttribute("data-stained",style.material===2&&!opaque);
    card.toggleAttribute("data-opaque",opaque);
    Object.assign(card.style,{width:px(r.w),height:px(r.h),borderRadius:px(f.radius),
      transformOrigin:px(ox)+" "+px(oy),opacity:alpha,transform:"translate3d("+px(x)+","+px(r.y)+",0) scale("+zoom+")"});
    content(f,style,sub,branch,held);
    const gpu=host.renderer(),ratio=Math.min(2,devicePixelRatio||1);
    const scale=gpu||t===1?ratio:Math.min(1,ratio);
    const key=JSON.stringify([p,view.width,view.height,g.uniforms,scale,opaque]);
    if (device===gpu && key===previous && lastImage===view.image.src) return;
    device=gpu;
    const canvas=layers[+!!gpu];
    try { (gpu||cpu).draw(canvas,p,view,g.uniforms,scale,opaque) }
    catch(error) {
      if (!gpu) throw error;
      host.fallback(error); previous=""; return;
    }
    canvas.style.left=px(p.x-dx);canvas.style.top=px(p.y-dy);
    canvas.hidden=false; layers[+!gpu].hidden=true;
    previous=key; lastImage=view.image.src;
  }
  return {draw,hide,close(){hide();card.replaceChildren();for(const el of layers) el.remove()}};
}
