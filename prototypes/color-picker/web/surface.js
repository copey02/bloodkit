Object.assign(icons,{
  photoAdd:icons.photo,
  duplicate:'<rect x="8" y="8" width="13" height="13" rx="3"/><path d="M15.7 5.5V5A2.5 2.5 0 0 0 13.2 2.5H5A2.5 2.5 0 0 0 2.5 5v8.2A2.5 2.5 0 0 0 5 15.7h.5"/>',
  cycle:'<path d="m6 9 6-6 6 6M6 15l6 6 6-6" stroke-width="2.4"/>',
  recent:'<path d="M2.7 10A9.4 9.4 0 1 1 4 17M2 5v5.5h5.5M12 7v5l3 2.3"/>',
  swatches:'<rect x="3" y="3" width="7" height="7" rx="2"/><rect x="14" y="3" width="7" height="7" rx="2"/><rect x="3" y="14" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="7" rx="2"/>'
});

function irisSurface(stage,card,model,host) {
  const meter=photoMeter(), cpu=canvasGlass(), buttons=new Map();
  const px=n=>n+"px";
  const hex=n=>"#"+n.toString(16).padStart(8,"0");
  const node=(cls,text="",kind="span")=>{
    const el=document.createElement(kind);el.className=cls;el.textContent=text;return el;
  };
  const layers=[false,true].map(gpu=>{
    const panel=node("optics","","canvas"),spectrum=node("spectrum","","canvas");
    for (const el of [panel,spectrum]) {
      el.hidden=true;el.setAttribute("aria-hidden","true");el.dataset.engine=gpu?"gpu":"cpu";
      stage.insertBefore(el,card);
    }
    return {panel,spectrum};
  });
  let previous="",lastImage,lastDevice;
  function range(axis,label) {
    const el=node("axis","","input");
    el.type="range";el.min="0";el.max=axis==="hue"?"360":"100";el.step="1";
    el.setAttribute("aria-label",label);el.dataset.axis=axis;
    if (axis==="value") el.setAttribute("aria-orientation","vertical");
    return el;
  }
  function make(id) {
    const slider=["field","hue","opacity"].includes(id);
    const el=node(id.startsWith("swatch-")?"swatch":id,"",slider?"div":"button");
    el.dataset.id=id;
    if (!slider) el.type="button";
    switch (id) {
      case "field": el.append(range("saturation","Saturation"),range("value","Brightness"));break;
      case "hue": case "opacity": el.append(range(id,id==="hue"?"Hue":"Opacity"),node("number"));break;
      case "copy": el.append(node("spot"),node("code"),symbol("duplicate",16));break;
      case "format": {
        const pill=node("pill");pill.append(node("format-name"),symbol("cycle",12));el.append(pill);break;
      }
      case "fit": el.append(node("letter","Aa"),node("score"),node("fit-action"));break;
      case "white": case "black": {
        const paper=node("paper","Aa"),desc=node("comparison");
        desc.append(node("ratio"),node("grade"));el.append(paper,desc);break;
      }
      case "tray": break;
      default: el.append(node("spot"));
    }
    return el;
  }
  function content(f) {
    const l=f.layout, selection=hex(f.rgba);
    card.style.setProperty("--corner",px(l.corner));
    card.style.setProperty("--type",l.scale);
    card.toggleAttribute("data-compact",l.header.w<300);
    card.toggleAttribute("data-tight",l.header.w<235);
    card.toggleAttribute("data-short-field",l.field.h<130);
    card.toggleAttribute("data-mini-field",l.field.h<96);
    const ids=new Set(f.targets.map(t=>t.id));
    let transfer=false;
    for (const [key,el] of buttons) {
      if (!ids.has(key)) {
        if (el.contains(document.activeElement)) transfer=true;
        el.remove();buttons.delete(key);
      }
    }
    let sibling=card.firstElementChild;
    for (const t of f.targets) {
      const {id,box:b}=t;
      let el=buttons.get(id);
      if (!el) { el=make(id);buttons.set(id,el) }
      if (sibling!==el) card.insertBefore(el,sibling);
      sibling=el.nextElementSibling;
      Object.assign(el.style,{insetInlineStart:px(b.x),top:px(b.y),width:px(b.w),height:px(b.h)});
      if (el.tagName==="BUTTON") {
        el.setAttribute("aria-label",t.label);
        el.title=t.label;
        if (el.className==="swatch" || id==="white" || id==="black") el.setAttribute("aria-pressed",String(t.selected));
      }
      const text=(cls,value)=>{const dest=el.querySelector("."+cls);if (dest.textContent!==value) dest.textContent=value};
      if (id==="copy") {
        el.style.setProperty("--color",selection);
        const read=f.readout;
        const multiline=read.value.length>Math.floor((b.w-66)/8.6);
        const value=multiline?read.value.replace(/^(\S+ \S+) /,"$1\n"):read.value;
        text("code",value);
        el.toggleAttribute("data-long",read.value.length>10);el.toggleAttribute("data-lines",multiline);
      } else if (id==="format") text("format-name",f.readout.name);
      else if (id==="white" || id==="black") {
        text("ratio",f[id].text);text("grade",f[id].grade);
      } else if (id==="fit") {
        const black=f.mode===2,c=black?f.black:f.white;
        el.toggleAttribute("data-black",black);
        el.style.setProperty("--color",hex(c.ink));
        const grade=c.grade==="Low"?"Below AA":c.grade==="Large"?"AA large":c.grade;
        text("score",c.text+" · "+grade);text("fit-action",f.fit);
        el.setAttribute("aria-label","On "+(black?"black":"white")+", "+c.text+", "+grade+". "+f.fit);
      } else if (id==="tray") {
        const name=f.more?"more":f.history?"swatches":"recent";
        if (el.dataset.icon!==name) { el.replaceChildren(symbol(name,20));el.dataset.icon=name }
      } else if (el.className==="swatch") el.style.setProperty("--color",hex(t.color));
      else {
        if (id!=="field") text("number",id==="hue"?f.hue_label:f.alpha_label);
        for (const input of el.querySelectorAll("input")) {
          const a=input.dataset.axis,v=a==="opacity"?f.sample.alpha:f.sample[a];
          const n=Math.round(v*(a==="hue"?1:100));
          input.value=n;input.setAttribute("aria-valuetext",n+(a==="hue"?" degrees":"%"));
        }
      }
    }
    if (transfer) (buttons.get("fit")||buttons.get("field")?.firstChild||buttons.get("copy"))?.focus({preventScroll:true});
  }
  function hide() {
    card.hidden=true;
    for (const {panel,spectrum} of layers) panel.hidden=spectrum.hidden=true;
    previous="";
  }
  function draw(f,{view,dx,dy,rtl,opaque,width}) {
    const b=f.layout.body;
    const empty=stage.querySelector(".no-room");
    if (empty) empty.hidden=!!b.w;
    if (!b.w) { hide();return }
    const x=rtl?width-b.x-b.w:b.x;
    const p={x:dx+x+b.w/2,y:dy+b.y+b.h/2,w:b.w,h:b.h,radius:f.layout.radius,
      side:0,offset:0,arrow:0,tension:0,opacity:1};
    const g=model.glass(meter(view,p),host.dark?.(),opaque);
    card.hidden=false;
    card.toggleAttribute("data-dark-ink",!!g.uniforms[3]);
    card.toggleAttribute("data-opaque",opaque);
    Object.assign(card.style,{left:px(x),top:px(b.y),width:px(b.w),height:px(b.h),borderRadius:px(p.radius)});
    content(f);
    const gpu=host.renderer?.(),scale=Math.min(2.5,devicePixelRatio||1),pad=24;
    const {panel,spectrum}=layers[+!!gpu],other=layers[+!gpu];
    try {
      const key=JSON.stringify([p,view.width,view.height,g.uniforms,scale,opaque,dx,dy]);
      if (lastDevice!==gpu || key!==previous || lastImage!==view.image.src) {
        (gpu||cpu).draw(panel,p,view,g.uniforms,scale,opaque);
        panel.style.left=px(p.x-dx);panel.style.top=px(p.y-dy);
        previous=key;lastImage=view.image.src;lastDevice=gpu;
      }
      const w=Math.ceil((b.w+2*pad)*scale),h=Math.ceil((b.h+2*pad)*scale);
      if (spectrum.width!==w || spectrum.height!==h) {
        spectrum.width=w;spectrum.height=h;
        spectrum.style.width=px(w/scale);spectrum.style.height=px(h/scale);
      }
      Object.assign(spectrum.style,{left:px(x-pad+(rtl?b.w+2*pad-w/scale:0)),top:px(b.y-pad),transform:rtl?"scaleX(-1)":""});
      (gpu?.spectrum||canvasSpectrum)(spectrum,f,scale,pad);
    } catch(error) {
      if (!gpu || !host.fallback) throw error;
      previous="";host.fallback(error);return;
    }
    panel.hidden=spectrum.hidden=false;other.panel.hidden=other.spectrum.hidden=true;
  }
  return {draw,close(){
    hide();card.replaceChildren();
    for (const {panel,spectrum} of layers) { panel.remove();spectrum.remove() }
  }};
}
