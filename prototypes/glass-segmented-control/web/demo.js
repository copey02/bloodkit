const el=id=>document.getElementById(id);
const work=el("work"),image=el("coast"),host=el("host"),pane=el("pane");
work.classList.toggle("inline",embedded);
el("thumb").src=image.src;
const gpu=new URLSearchParams(location.search).get("renderer")!=="canvas";
const names=["Grid","List","Map","Days","Saved"];
const paths=[
  "M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",
  "M3 5h1M8 5h13M3 12h1M8 12h13M3 19h1M8 19h13",
  "M2 6l7-3 6 3 7-3v15l-7 3-6-3-7 3zM9 3v15M15 6v15",
  "M3 5h18v16H3zM3 10h18M8 3v4M16 3v4",
  "M12 21 3 12C-2 5 7 0 12 7 17 0 26 5 21 12Z"
].map(d=>new Path2D(d));
const scopes=createPrism(),filters=[];
let mask=0,dark=matchMedia("(prefers-color-scheme:dark)").matches,preview=0;
const mode=()=>el("format").selectedIndex;
const size=()=>el("size").selectedIndex;
function style(){
  const i=el("clarity").selectedIndex;
  return {blur:[.5,6,18][i],tint:[.02,.32,.95][i],padding:[2,5,9][size()],response:275,elasticity:.88,refraction:1};
}
function entries(){
  return names.slice(0,+el("number").value).map((label,i)=>({
    label,symbol:label,disabled:i===1&&el("lock").checked,count:i===4?5:0
  }));
}
function summary(){
  el("meta").textContent=scopes.total(mask)+" photos · "+names[preview]+" view";
}
function backend(root){
  return name=>root.dataset.backend=name;
}
const rail=mountPrism(el("rail"),{
  label:"Library view",mode:mode(),items:entries(),style:style(),gpu,dark,shortcuts:true,
  onBackend:backend(el("rail")),onPreview(i){preview=i??0;summary()},
  drawIcon(g,name){
    g.lineCap=g.lineJoin="round";g.lineWidth=2;g.stroke(paths[names.indexOf(name)]);return true;
  }
});
for(const [i,id] of ["raw","jpeg","heif"].entries()){
  const root=el(id);
  filters.push(mountPrism(root,{
    label:id.toUpperCase(),items:[{label:id.toUpperCase(),count:[18,9,5][i]}],
    mode:1,gpu,dark,style:{...style(),padding:3},onBackend:backend(root),
    onToggle(){
      mask=scopes.toggle(mask,i);
      filters[i].update({pressed:!!(mask&(1<<i))});
      summary();
    }
  }));
}
// Arrows move along the filters. Tab reaches each one too.
el("formats").onkeydown=e=>{
  const all=[...el("formats").querySelectorAll("button")],i=all.indexOf(document.activeElement);
  const step={ArrowLeft:-1,ArrowRight:1}[e.key]*(getComputedStyle(el("formats")).direction==="rtl"?-1:1);
  const next=e.key==="Home"?0:e.key==="End"?all.length-1:(i+step+all.length)%all.length;
  if(i<0||!all[next]||e.metaKey||e.ctrlKey||e.altKey)return;
  e.preventDefault();all[next].focus();
};
function layout(){
  const r=work.getBoundingClientRect();
  const segments=window.viewport?.segments||window.visualViewport?.segments;
  const areas=Array.from(segments||[],s=>{
    const x=Math.max(0,s.left-r.left),y=Math.max(0,s.top-r.top);
    return {x,y,w:Math.min(r.width,s.right-r.left)-x,h:Math.min(r.height,s.bottom-r.top)-y};
  }).filter(b=>b.w>=248&&b.h>=185).sort((a,b)=>a.y-b.y||a.x-b.x);
  const a=areas[0]||{x:0,y:0,w:r.width,h:r.height},b=areas[1]||a;
  host.style.setProperty("--room",b.w+"px");
  host.style.left=b.x+b.w/2+"px";
  const top=b.y+(a===b?b.h-host.offsetHeight-14:(b.h-host.offsetHeight)/2);
  host.style.top=top+"px";
  const h=a===b?top-8:a.h;
  Object.assign(pane.style,{left:a.x+"px",width:a.w+"px",top:a.y+"px",height:h+"px"});
  const tight=h<235;
  el("formats").hidden=h<173;
  el("rail").style.bottom=(tight?70:40)+"px";
  el("formats").style.top=tight?"auto":"calc(53% + 35px)";
  el("formats").style.bottom=tight?"0":"auto";
  rail.update();
  for(const f of filters)f.update();
}
function update(){
  work.classList.toggle("dark",dark);
  el("theme").setAttribute("aria-pressed",String(dark));
  el("theme").replaceChildren(symbol(dark?"sun":"moon",20));
  rail.update({items:entries(),mode:mode(),scale:[.9,1,1.3][size()],style:style(),dark});
  for(const f of filters)f.update({dark,style:{...style(),padding:3}});
  layout();
}
host.onchange=update;
el("theme").onclick=()=>{dark=!dark;update()};
window.addEventListener("resize",layout);
const observer=new ResizeObserver(layout);
observer.observe(host);
update();
image.decode().then(()=>{for(const f of [rail,...filters])f.update({image})});
window.addEventListener("pagehide",event=>{
  if(event.persisted)return;
  observer.disconnect();scopes.close();
  for(const f of [rail,...filters])f.close();
});

const headlands=image.src;
let dawn=false;
el("scene").onclick=async()=>{
  dawn=!dawn;
  image.src=dawn?"data:image/jpeg;base64,DAYBREAK":headlands;
  image.alt=dawn?"Sunrise over the Earth":"A rocky headland at sunset";
  el("title").textContent=dawn?"Daybreak":"Headlands";
  el("thumb").src=image.src;
  await image.decode();
  for(const f of [rail,...filters])f.update({image});
};
