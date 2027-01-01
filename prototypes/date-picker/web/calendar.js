// Blood owns selection, bounds, hit testing, layout and timing. The DOM
// supplies localized strings, focusable controls and the platform events.
function dateLabels(locale) {
  const format=options=>new Intl.DateTimeFormat(locale,{calendar:"gregory",timeZone:"UTC",...options});
  const full=format({dateStyle:"full"}), title=format({month:"long",year:"numeric"}),
        year=format({year:"numeric"}), brief=format({month:"short"}), number=format({day:"numeric"}),
        weekday=format({weekday:"short"}), column=format({weekday:"long"}),
        readable=format({month:"short",day:"numeric",year:"numeric"});
  const ms=n=>n*86400000;
  return {
    page:p=>(p.months?year:title).format(ms(p.month)),
    cell:(months,date)=>(months?brief:number).format(ms(date)),
    label:(months,date)=>(months?title:full).format(ms(date)),
    column:(index,long)=>(long?column:weekday).format(ms(index+3)),
    value:({start,end},range)=>{
      if (start===noDate) return range?"Choose dates":"Choose a date";
      if (end===noDate || start===end) return readable.format(ms(start));
      if (readable.formatRange) return readable.formatRange(ms(start),ms(end));
      return readable.format(ms(start))+" – "+readable.format(ms(end));
    }
  };
}

function mountCalendar(stage,card,model,host) {
  const labels=dateLabels(host.locale);
  const node=id=>card.querySelector("#"+id);
  const trigger=node("trigger"),dialog=node("calendar"),grid=node("grid"),old=node("outgoing");
  const heading=node("heading"),prev=node("prev"),next=node("next");
  const today=node("today"),clear=node("clear"),apply=node("apply");
  const events=new AbortController();
  const listen=(target,name,fn)=>target.addEventListener(name,fn,{signal:events.signal});
  let view,rtl=false,pointer=null,focusAfter=false,commit=false,announcement="";
  function box(el,r,w) {
    Object.assign(el.style,{left:(rtl?w-r.x-r.w:r.x)+"px",top:r.y+"px",width:r.w+"px",height:r.h+"px"});
  }
  const text=(el,s)=>{ if (el.textContent!==s) el.textContent=s };
  function paintPage(layer,p,f,offset,alpha) {
    const cols=p.months?3:7, w=f.body.w;
    const key=[p.month,p.months,f.monday].join("-");
    if (layer.dataset.page!==key) {
      layer.dataset.page=key;
      layer.replaceChildren();
      const row=()=>{
        const line=document.createElement("div");
        line.setAttribute("role","row");
        layer.append(line);
        return line;
      };
      if (!p.months) {
        const line=row();
        line.className="weekdays";
        for(let i=0;i<7;i++) {
          const el=document.createElement("span"),index=i+Number(f.monday);
          el.setAttribute("role","columnheader");
          el.setAttribute("aria-label",labels.column(index,true));
          el.textContent=labels.column(index,false);
          line.append(el);
        }
      }
      let parent;
      for (const [i,c] of p.cells.entries()) {
        if (i%cols===0) parent=row();
        const el=document.createElement("button");
        el.type="button";
        el.setAttribute("role","gridcell");
        el.setAttribute("aria-label",labels.label(p.months,c.date));
        el.dataset.date=c.date;
        const value=document.createElement("span");
        value.textContent=labels.cell(p.months,c.date);
        el.append(value);
        parent.append(el);
      }
    }
    layer.setAttribute("aria-label",labels.page(p));
    layer.toggleAttribute("data-months",p.months);
    layer.style.transform="translateX("+offset+"px)";
    layer.style.opacity=alpha;
    if (!p.months) box(layer.firstElementChild,f.weekdays,w);
    const buttons=layer.querySelectorAll("button");
    for (const [i,c] of p.cells.entries()) {
      const el=buttons[i],b=c.flags;
      box(el,c.rect,w);
      el.tabIndex=layer===grid && (b&128)?0:-1;
      el.disabled=!(b&1);
      el.setAttribute("aria-selected",String(!!(b&8) && !(b&512)));
      if (b&4) el.setAttribute("aria-current","date"); else el.removeAttribute("aria-current");
      el.toggleAttribute("data-outside",!!(b&2));
      el.toggleAttribute("data-selected",!!(b&8));
      el.toggleAttribute("data-endpoint",!!(b&16));
      el.toggleAttribute("data-left",!!(b&(rtl?64:32)));
      el.toggleAttribute("data-right",!!(b&(rtl?32:64)));
      el.toggleAttribute("data-pressed",!!(b&256));
      el.toggleAttribute("data-preview",!!(b&512));
    }
  }
  function content(f) {
    const {opened,page,pending}=f;
    const refocus=focusAfter || grid.contains(document.activeElement);
    rtl=getComputedStyle(stage).direction==="rtl";
    card.dir=rtl?"rtl":"ltr";
    // The opening fade belongs to the lens. Keep glyphs and their fills solid.
    card.style.opacity="1";
    trigger.hidden=opened;
    trigger.setAttribute("aria-expanded",String(opened));
    dialog.hidden=!opened;
    card.toggleAttribute("data-wide",f.wide);
    card.toggleAttribute("data-held",f.held);
    const style=host.style();
    const width=f.body.w;
    const diameter=Math.max(12,Math.min(38*f.scale,f.grid.w/7-5,f.grid.h/6-4));
    card.style.setProperty("--accent","#"+style.accent.toString(16).padStart(6,"0"));
    card.style.setProperty("--type",f.scale);
    card.style.setProperty("--round",style.roundness);
    card.style.setProperty("--size",diameter+"px");
    const line=f.wide?f.grid.x-9:f.grid.x;
    card.style.setProperty("--line-x",(rtl && f.wide?width-line:line)+"px");
    card.style.setProperty("--line-w",f.grid.w+"px");
    card.style.setProperty("--line-y",((f.grid.y+f.grid.h+f.apply.y)/2)+"px");
    const value=labels.value(f.value,f.range);
    text(trigger.querySelector("span"),value);
    trigger.setAttribute("aria-label",(f.range?"Date range, ":"Date, ")+value);
    if (opened) {
      dialog.setAttribute("aria-label",f.range?"Choose date range":"Choose date");
      for(const [el,r] of [[heading,f.heading],[prev,f.prev],[next,f.next],[today,f.todayButton],
                            [clear,f.clear],[apply,f.apply]]) box(el,r,width);
      text(heading.firstElementChild,labels.page(page));
      heading.setAttribute("aria-expanded",String(page.months));
      heading.setAttribute("aria-label",labels.page(page)+(page.months?", show days":", choose month and year"));
      const unit=page.months?"year":"month";
      prev.setAttribute("aria-label","Previous "+unit);
      next.setAttribute("aria-label","Next "+unit);
      prev.disabled=!f.canPrev; next.disabled=!f.canNext;
      today.disabled=!f.canToday;
      clear.disabled=f.draft.start===noDate;
      apply.disabled=pending || page.months;
      text(apply.firstElementChild,pending?"Pick end":"Apply");
      grid.setAttribute("aria-multiselectable",String(f.range && !page.months));
      const distance=(rtl?-1:1)*f.direction*32;
      old.hidden=!f.previous;
      if (f.previous) paintPage(old,f.previous,f,-f.progress*distance,1-f.progress);
      paintPage(grid,page,f,(1-f.progress)*distance,f.previous?f.progress:1);
      if (refocus) grid.querySelector('[tabindex="0"]')?.focus({preventScroll:true});
    } else if (focusAfter) trigger.focus({preventScroll:true});
    focusAfter=false;
    const state=opened?labels.page(page)+", "+labels.value(f.draft,f.range)+(pending?", choose an end date":""):value;
    if (state!==announcement) { announcement=state; host.announce?.(state) }
    if (commit) { commit=false; host.change?.(f.value,f.range) }
  }
  const control=mountPanel(stage,card,{
    glass(...args) {
      const g=model.glass(...args);
      card.toggleAttribute("data-dark-accent-ink",g.darkAccentInk);
      return g.uniforms;
    },
    close:()=>model.close()
  },{
    ...host,handle:grid,compact:()=>false,content,
    measure(v,photo,dx,dy,elapsed) {
      v.scale=parseFloat(getComputedStyle(document.documentElement).fontSize)/16;
      view=v;
      const f=model.frame(v,elapsed);
      const opening=f.moving && !f.previous;
      return {...f,side:0,offset:0,arrow:0,tension:0,opacity:opening ? .5+.5*f.progress : 1};
    }
  });
  function act(name,arg=0,keyboard=false) {
    const changed=model.act(name,arg,keyboard);
    if (changed) {
      if (name==="apply") commit=true;
      if (name==="apply" || name==="open" || name==="cancel" || name==="months" ||
          name==="choose" || keyboard) focusAfter=true;
    }
    control.update();
    return changed;
  }
  for (const [el,name,arg] of [[trigger,"open"],[heading,"months"],[prev,"page",-1],[next,"page",1],
                               [today,"today"],[clear,"clear"],[apply,"apply"]]) {
    listen(el,"click",e=>act(name,arg,e.detail===0));
  }
  listen(grid,"click",e=>{
    const cell=e.target.closest("button");
    if (cell && !e.detail) act("choose",Number(cell.dataset.date),true);
  });
  function input(e,phase) {
    const r=card.getBoundingClientRect();
    const x=rtl?r.right-e.clientX:e.clientX-r.left;
    const changed=model.input(phase,view,x,e.clientY-r.top,e.pointerType!=="mouse");
    if (changed) focusAfter=true;
    control.update();
  }
  function release(e) {
    if (pointer===null || (e.pointerId!==undefined && pointer!==e.pointerId)) return;
    const id=pointer;
    pointer=null;
    input(e,e.type==="pointerup"?"up":"cancel");
    if (grid.hasPointerCapture(id)) grid.releasePointerCapture(id);
  }
  listen(grid,"pointerdown",e=>{
    if (pointer!==null || e.button!==0 || !e.isPrimary || !e.target.closest("button:enabled")) return;
    e.preventDefault();
    pointer=e.pointerId;
    grid.setPointerCapture(pointer);
    input(e,"down");
  });
  listen(grid,"pointermove",e=>{
    if (pointer===e.pointerId) input(e,"move");
    else if (pointer===null && e.pointerType==="mouse" && control.frame?.pending) input(e,"hover");
  });
  listen(grid,"pointerleave",e=>{
    if (pointer===null && e.pointerType==="mouse" && control.frame?.pending) {
      model.input("hover",view,-1,-1); control.update();
    }
  });
  for(const event of ["pointerup","pointercancel","lostpointercapture"]) listen(grid,event,release);
  listen(window,"blur",release);
  function cancel() {
    if (pointer!==null) { release({type:"cancel"}); return }
    if (control.frame?.opened) act("cancel",0,true);
  }
  listen(grid,"keydown",e=>{
    if (e.isComposing || e.metaKey || e.altKey || e.ctrlKey) return;
    const months=control.frame.page.months,cols=months?3:7;
    const step=(!months && e.shiftKey)?12:1;
    const action={
      ArrowLeft:["move",rtl?1:-1],ArrowRight:["move",rtl?-1:1],
      ArrowUp:["move",-cols],ArrowDown:["move",cols],Home:["edge",0],End:["edge",1],
      PageUp:["page",-step],PageDown:["page",step],Enter:["activate"]," ":["activate"]
    }[e.key];
    if (!Array.isArray(action)) return;
    e.preventDefault();
    if (!e.repeat || action[0]!=="activate") act(action[0],action[1],true);
  });
  return {
    update:control.update, get frame(){return control.frame}, act, cancel,
    release(){release({type:"cancel"})},
    close(){events.abort();control.close()}
  };
}
