/**
 * The host supplies artwork, track metadata and an audio sink. Read the
 * decoder's clock before input as well as while playing. This keeps a second
 * mount, a suspended tab and a switch mid-note independent of frame rate.
 */
function mountMini(host,options){
  const mount=document.createElement("div");
  mount.className="cadence";mount.setAttribute("role","group");
  const recording=[options.track.title,options.track.artist].filter(Boolean).join(" by ");
  mount.setAttribute("aria-label",options.label||recording||"Playback controls");
  // A host can let presses pass through outside the player. Intercept
  // the gaps between controls too, up to the actual rounded glass edge.
  const shield=document.createElement("div");
  shield.className="cadence-shield";shield.setAttribute("aria-hidden","true");mount.append(shield);
  const ink=document.createElement("canvas");
  ink.className="cadence-ink";ink.setAttribute("aria-hidden","true");mount.append(ink);
  const model=createMini(options.track,options.start);
  if(options.expanded)model.send("key","expand");
  const paint=miniInk(ink),inputs=new Map(),events=new AbortController();
  const reduce=matchMedia("(prefers-reduced-motion: reduce)");
  const contrast=matchMedia("(prefers-contrast: more)");
  const opaque=matchMedia("(prefers-reduced-transparency: reduce)");
  let last=0,raf=0,closed=false,drag=null,pressed="",focus="",view,frame,playback,design;
  let image=options.image,loading,style={...options.style};
  const fallback={naturalWidth:1,naturalHeight:1};
  const surface=transportSurface(mount,request,options.onRenderer,options.webgpu!==false);
  function on(target,event,fn){target.addEventListener(event,fn,{signal:events.signal})}
  function request(){if(!closed&&!raf)raf=requestAnimationFrame(draw)}
  function apply(next){
    const changed=!playback||next.seek!==playback.seek||next.playing!==playback.playing||
      next.rate!==playback.rate||next.volume!==playback.volume||next.source_b!==playback.source_b;
    playback=next;
    if(changed)options.onCommand?.({...next});
  }
  function sync(){
    if(!playback?.playing||!options.clock)return;
    const t=options.clock();
    if(t)apply(model.report(t.seek,t.time,!!t.finished));
  }
  function send(kind,key,value){
    if(closed)return;
    // Idle time predates the interaction. Start a new spring here while
    // retaining velocity if this is an interruption of a moving control.
    if(!frame?.moving&&!(playback?.playing&&options.clock))last=performance.now();
    sync();
    apply(kind==="pull"?model.pull(key,value,performance.now()/1000):model.send(kind,key,value));
    draw(performance.now());
  }
  function cancel(){
    const old=drag;drag=null;pressed="";
    if(old&&old.el.hasPointerCapture(old.pointer))old.el.releasePointerCapture(old.pointer);
    if(old)send("cancel");
    request();
  }
  function stop(){cancel();send("suspend")}
  function buildTarget(t){
    const id=t.id,slider=id==="time"||id==="gain",handle=id==="handle";
    const el=document.createElement(slider?"input":"button");
    el.dataset.action=id;
    if(slider){
      el.type="range";el.min="0";el.max="1";el.step="any";
      on(el,"input",()=>{if(!drag)send("set",id,Number(el.value)*(id==="time"?options.track.duration:1))});
    }else{
      el.type="button";
      // A physical header tap is the end of a pull. Keyboard and assistive
      // clicks use the same expand action, without faking a pointer.
      on(el,"click",e=>{if(!handle||e.detail===0)send("press",id)});
    }
    on(el,"focus",()=>{if(el.matches(":focus-visible"))focus=id;request()});
    on(el,"blur",()=>{focus="";request()});
    on(el,"pointerdown",e=>{
      if(e.button!==0||!e.isPrimary||drag||el.hidden)return;
      focus="";pressed=id;
      if(slider||handle){
        e.preventDefault();
        el.setPointerCapture(e.pointerId);
        const b=el.getBoundingClientRect();
        const at=handle?ev=>ev.clientY-b.top:ev=>view.rtl?1-(ev.clientX-b.left)/b.width:(ev.clientX-b.left)/b.width;
        drag={pointer:e.pointerId,el,id,at};
        if(handle)send("pull",0,at(e));else send("down",id,at(e));
      }
      request();
    });
    if(slider||handle){
      on(el,"pointermove",e=>{
        if(drag?.pointer!==e.pointerId||drag.el!==el)return;
        if(handle)send("pull",1,drag.at(e));else send("move",id,drag.at(e));
      });
      on(el,"pointerup",e=>{
        if(drag?.pointer!==e.pointerId||drag.el!==el)return;
        const value=drag.at(e);
        drag=null;pressed="";
        if(handle)send("pull",2,value);else send("up",id,value);
      });
      on(el,"lostpointercapture",e=>{if(drag?.pointer===e.pointerId)cancel()});
    }
    mount.append(el);inputs.set(id,el);
    return el;
  }
  function place(el,b,radius=0){
    const placement=[b.x,b.y,b.w,b.h,radius].join(",");
    if(el.dataset.box===placement)return;
    el.dataset.box=placement;
    Object.assign(el.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
    if(radius)el.style.borderRadius=radius+"px";
  }
  function controls(f){
    place(shield,f.layout.bar,f.layout.radius);
    const visible=new Set();
    const active=mount.contains(document.activeElement)?document.activeElement.dataset.action:"";
    for(const t of f.targets){
      const el=inputs.get(t.id)||buildTarget(t),b=t.box;
      visible.add(t.id);
      el.hidden=false;
      place(el,b);
      if(el.ariaLabel!==t.label)el.setAttribute("aria-label",t.label);
      if(t.id==="a"||t.id==="b"||t.id.endsWith("×"))el.setAttribute("aria-pressed",String(t.selected));
      if(t.id==="expand"||t.id==="handle")el.setAttribute("aria-expanded",String(f.expanded));
      if(t.id==="time"||t.id==="gain"){
        el.value=t.value;
        if(el.getAttribute("aria-valuetext")!==t.text)el.setAttribute("aria-valuetext",t.text);
      }
    }
    if(active&&!visible.has(active)){
      const next=f.choosing?f.rate:active.endsWith("×")?"speed":"expand";
      inputs.get(visible.has(next)?next:"play")?.focus({preventScroll:true});
    }
    for(const [id,el] of inputs)if(!visible.has(id))el.hidden=true;
  }
  function mirror(f){
    const {lane}=f.layout;
    const flip=b=>({...b,x:2*lane.x+lane.w-b.x-b.w});
    const layout={...f.layout};
    for(const [key,b] of Object.entries(layout))if(typeof b==="object")layout[key]=flip(b);
    return {...f,layout,slide:1-f.slide,targets:f.targets.map(t=>({...t,box:flip(t.box)}))};
  }
  function draw(now){
    if(raf)cancelAnimationFrame(raf);
    raf=0;
    if(closed||!view)return;
    sync();
    const playing=playback.playing;
    const previous=frame?.chapter;
    const scene=model.frame(last?Math.max(0,now-last):0,reduce.matches||!!options.reduced);
    frame=view.rtl?mirror(scene):scene;
    // The speed row fades with the bottom of the glass. Its hit targets
    // disappear as soon as a closing drag takes the row out of position.
    if(frame.choosing&&frame.layout.footer_opacity){
      const box=frame.layout.choices,n=design.rates.length,w=box.w/n;
      frame.rates=design.rates.map((id,i)=>({id,selected:id===frame.rate,
        box:{...box,x:box.x+(view.rtl?n-1-i:i)*w,w}}));
    }
    last=now;
    controls(frame);
    const ratio=Math.max(1,Math.min(2,devicePixelRatio||1));
    surface.draw(frame,view,design.finish,ratio);
    paint(frame,design,view,pressed,focus,options.cover);
    if(previous!==frame.chapter)options.onChapter?.(frame.chapter);
    if(frame.moving||playing&&options.clock)request();
  }
  function configure(){
    design=model.configure(style,opaque.matches||contrast.matches||!image?.naturalWidth||!!options.solid);
    options.onStyle?.(design.literal);
  }
  function resize(){
    if(closed)return;
    const next={width:mount.clientWidth,height:mount.clientHeight,touch:matchMedia("(pointer:coarse)").matches,
      scale:options.scale||1,rtl:getComputedStyle(mount).direction==="rtl",hinge:options.hinge||{},image:image?.naturalWidth?image:fallback};
    if(view&&(next.width!==view.width||next.height!==view.height||next.rtl!==view.rtl))cancel();
    if(image?.naturalWidth&&image.isConnected){
      const scene=image.getBoundingClientRect(),box=mount.getBoundingClientRect();
      if(scene.width&&scene.height)next.crop={width:scene.width,height:scene.height,left:box.left-scene.left,top:box.top-scene.top};
    }
    view=next;apply(model.view(view));configure();draw(performance.now());
  }
  function load(){
    if(closed)return;
    surface.image(image);resize();
  }
  function artwork(next){
    loading?.removeEventListener("load",load);
    loading=image=next;image?.addEventListener("load",load);
    load();
  }
  function key(e){
    const target=e.target;
    if(e.defaultPrevented||e.ctrlKey||e.metaKey||e.altKey||options.blocked?.())return;
    if(!mount.contains(target)&&(!options.globalKeys||target.closest?.("input,textarea,select,[contenteditable=true],button")))return;
    const axis=target.dataset?.action;
    // The full-screen player reserves Space for transport. Embedded
    // controls keep the focused button's native Space activation.
    if(!options.globalKeys&&e.key===" "&&target.tagName==="BUTTON"&&axis&&axis!=="play")return;
    const codes={" ":"play",ArrowLeft:"left",ArrowRight:"right",ArrowUp:"up",ArrowDown:"down",
      Home:"home",End:"end",Escape:"escape",m:"mute",a:"a",b:"b",e:"expand",s:"speed",j:"previous",k:"next",",":"slower",".":"faster","0":"normal"};
    let name=codes[e.key.length===1?e.key.toLowerCase():e.key];
    if(!name)return;
    e.preventDefault();
    if(e.repeat&&!name.match(/^(left|right|up|down|slower|faster)$/))return;
    if(name==="escape"&&drag){cancel();return}
    if(drag)cancel();
    if(axis?.endsWith("×")&&["left","right","home","end"].includes(name)){
      const set=frame.targets.filter(t=>t.id.endsWith("×"));
      const i=set.findIndex(t=>t.id===axis),step=(name==="right")!==view.rtl?1:-1;
      const next=name==="home"?0:name==="end"?set.length-1:(i+step+set.length)%set.length;
      inputs.get(set[next].id).focus({preventScroll:true});return;
    }
    if(axis==="gain"){
      if(name==="home"||name==="end"){send("set","gain",name==="home"?0:1);return}
      if(name==="left"||name==="right")name=(name==="right")!==view.rtl?"up":"down";
    }
    if(axis==="time"&&(name==="up"||name==="down"))name=name==="up"?"right":"left";
    send("key",name);
    if(frame.choosing&&["speed","slower","faster","normal"].includes(name)){
      inputs.get(frame.rate)?.focus({preventScroll:true});
    }
  }
  host.append(mount);
  on(options.globalKeys?window:mount,"keydown",key);
  on(window,"pointerup",()=>{if(pressed){pressed="";request()}});
  on(window,"pointercancel",cancel);
  on(window,"blur",cancel);
  on(document,"visibilitychange",()=>{if(document.hidden)stop()});
  for(const query of [reduce,contrast,opaque])on(query,"change",resize);
  const observer=new ResizeObserver(resize);observer.observe(mount);
  if(options.cover)on(options.cover,"load",request);
  artwork(image);
  return {
    get frame(){return frame},get playback(){return {...playback}},get literal(){return design.literal},
    update(next={}){
      if(closed)return;
      cancel();
      if(next.style)style={...style,...next.style};
      if("cover" in next)options.cover?.removeEventListener("load",request);
      options={...options,...next};
      if(next.cover)on(next.cover,"load",request);
      if("image" in next)artwork(next.image);else resize();
    },
    send,report(seek,time,finished=false){if(!closed){apply(model.report(seek,time,finished));request()}},
    close(){
      if(closed)return;
      stop();closed=true;cancelAnimationFrame(raf);observer.disconnect();events.abort();
      loading?.removeEventListener("load",load);
      surface.close();model.close();mount.remove();
    }
  };
}
