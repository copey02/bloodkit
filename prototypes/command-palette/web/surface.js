// The shell owns the editor. Redrawing the optical surface or the results
// never replaces the editor, its IME session or its selection.
function paletteSurface(stage,card,model,host) {
  const meter=photoMeter(),cpu=canvasGlass();
  const layers=[0,1].map(()=>{
    const el=document.createElement("canvas");
    el.className="optics"; el.hidden=true;
    el.setAttribute("aria-hidden","true");
    stage.insertBefore(el,card);
    return el;
  });
  const input=card.querySelector("input"),clear=card.querySelector("#clear");
  const list=card.querySelector('[role="listbox"]'),pill=card.querySelector("#pill");
  const footer=card.querySelector("footer"),empty=card.querySelector("#empty");
  const px=n=>n+"px";
  let previous="",signature="",buttons=[],lastImage,device;
  function tag(name,text,cls) {
    const el=document.createElement(name);
    el.textContent=text;
    if (cls) el.className=cls;
    return el;
  }
  function content(f,style) {
    const key=JSON.stringify([f.rows,f.count,style.icons,f.scale,f.row,host.thumbnailKey?.()]);
    if (key!==signature) {
      signature=key;
      list.replaceChildren();
      let group=list;
      buttons=f.rows.map(({item,index,y,heading,runs},i)=>{
        if (heading) {
          group=tag("div","");
          group.setAttribute("role","group");
          group.setAttribute("aria-label",item.group);
          const name=tag("span",item.group,"heading");
          name.setAttribute("aria-hidden","true");
          Object.assign(name.style,{top:px(y-heading),height:px(heading)});
          group.append(name);
          list.append(group);
        } else if (!item.group) group=list;
        const b=tag("div","","result");
        b.id=list.id+"-item-"+index;
        b.dataset.id=item.id;
        b.setAttribute("role","option");
        b.setAttribute("aria-posinset",index+1);
        b.setAttribute("aria-setsize",f.count);
        if (item.disabled) b.setAttribute("aria-disabled","true");
        if (item.checked) b.setAttribute("aria-current","true");
        Object.assign(b.style,{top:px(y),height:px(f.row)});
        const thumbnail=style.icons && host.thumbnail?.(item);
        if (thumbnail) {
          const img=document.createElement("img");
          img.alt=""; img.draggable=false; img.src=thumbnail; img.className="glyph";
          b.append(img);
        } else if (style.icons && item.symbol) {
          const icon=Object.hasOwn(icons,item.symbol)?symbol(item.symbol,18*f.scale):tag("span","");
          icon.classList.add("glyph"); b.append(icon);
        }
        const label=tag("span","","label");
        for (const run of runs) label.append(tag(run.matched?"mark":"span",run.text));
        b.append(label);
        if (item.detail) b.append(tag("span",item.detail,"detail"));
        const tail=tag("span","","tail");
        tail.setAttribute("aria-hidden","true");
        if (item.checked) tail.append(symbol("checkmark",16));
        else if (item.keys) {
          for (const key of item.keys) tail.append(tag("kbd",key));
        }
        b.append(tail);
        group.append(b); return b;
      });
    }
    if (input.value!==f.query && !host.composing()) input.value=f.query;
    const action=f.query?"Clear search":"Close palette";
    if (clear.getAttribute("aria-label")!==action || !clear.dataset.ready) {
      clear.setAttribute("aria-label",action); clear.dataset.ready="true";
      clear.replaceChildren(f.query?symbol("close",23):tag("kbd","esc"));
    }
    const active=f.rows.findIndex(r=>r.index===f.active);
    if (active<0) input.removeAttribute("aria-activedescendant");
    else input.setAttribute("aria-activedescendant",buttons[active].id);
    const lit=f.rows.findIndex(r=>Math.abs(r.y-f.pill)<f.row*.5);
    pill.hidden=f.pill<0;
    Object.assign(pill.style,{height:px(f.row),borderRadius:px(Math.max(0,f.radius-8)),
      transform:"translate3d(0,"+px(f.pill)+",0) scale("+(f.pressed ? .985 : 1)+")"});
    buttons.forEach((b,i)=>{
      b.toggleAttribute("data-lit",i===lit);
      if (b.getAttribute("aria-selected")!==String(i===active)) b.setAttribute("aria-selected",String(i===active));
    });
    empty.hidden=!!f.count || f.body.h<f.header+f.footer+36;
    footer.hidden=!f.footer;
    footer.querySelector("#run").disabled=active<0;
    const groupButton=footer.querySelector("#group");
    const more=f.count>f.rows.length && f.rows.length>0;
    groupButton.querySelector("span").textContent=more
      ?(f.rows[0].index+1)+"–"+(f.rows.at(-1).index+1)+" of "+f.count:"Group";
    groupButton.toggleAttribute("data-range",more);
    card.toggleAttribute("data-narrow",f.body.w<402);
    card.toggleAttribute("data-tight",f.body.w<280);
    input.placeholder=f.body.w<342?"Search…":"Search commands and files…";
    card.style.setProperty("--header",px(f.header));
    card.style.setProperty("--footer",px(f.footer));
    card.style.setProperty("--type",f.scale);
  }
  function hide() {
    card.hidden=true;
    for (const c of layers) c.hidden=true;
    previous="";
  }
  function draw(f,{view,dx,dy,rtl,opaque,width}) {
    const r=f.body;
    if (!r.w || !r.h || (!f.opened && f.progress<=0)) { hide(); return }
    const style=host.style(),x=rtl?width-r.x-r.w:r.x;
    const t=Math.max(0,f.progress),alpha=Math.min(1,t*1.65);
    const zoom=1-(1-t)*(.05+.065*style.liquid);
    const p={x:dx+x+r.w/2,y:dy+r.y+r.h*(.18+.32*zoom),w:r.w*zoom,h:r.h*zoom,
      radius:f.radius*zoom,side:0,offset:0,arrow:0,tension:Math.min(1,Math.abs(1-t))*style.liquid,opacity:alpha};
    const luma=meter(view,{...p,y:dy+r.y+f.meter_h/2,w:r.w,h:f.meter_h});
    const g=model.glass(luma,host.dark(),opaque);
    card.hidden=false; card.inert=!f.opened;
    card.toggleAttribute("data-dark-ink",!!g.uniforms[3]);
    card.toggleAttribute("data-dark-accent",g.darkAccentInk);
    card.toggleAttribute("data-opaque",opaque);
    Object.assign(card.style,{width:px(r.w),height:px(r.h),borderRadius:px(f.radius),
      opacity:alpha,transform:"translate3d("+px(x)+","+px(r.y)+",0) scale("+zoom+")"});
    content(f,style);
    const gpu=host.renderer(),ratio=Math.min(2,devicePixelRatio||1);
    const scale=gpu||t===1?ratio:Math.min(.8,ratio);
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
  return {draw,close(){hide();for (const el of layers) el.remove()}};
}
