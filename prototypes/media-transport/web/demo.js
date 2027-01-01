// Both stems begin on the same AudioContext sample. Switching sources
// ramps the gains for 18 ms without replacing a buffer or resetting time.
function soundtrack(mixes,onError){
  let context,loading,buffers,head=0,started=0,running=false,current,epoch=0,watchdog,silent=false;
  const players=[];
  function now(){return running?head+Math.max(0,context.currentTime-started):head}
  function stop(){
    clearTimeout(watchdog);
    head=now();running=false;
    for(const p of players){p.node.stop();p.node.disconnect();p.gain.disconnect()}
    players.length=0;
  }
  function release(){
    if(context)context.close().catch(()=>{});
    context=null;loading=null;
  }
  function failed(ticket){
    if(ticket!==epoch)return;
    epoch++;stop();release();onError(!silent);
  }
  function level(i){return current.source_b===!!i?current.volume:0}
  function gain(){
    players.forEach((p,i)=>{
      const g=p.gain.gain,t=context.currentTime;
      g.cancelScheduledValues(t);g.setValueAtTime(g.value,t);g.linearRampToValueAtTime(level(i),t+.018);
    });
  }
  async function start(ticket){
    try{
      if(!context){
        silent=current.volume===0;
        context=silent?new AudioContext({sinkId:{type:"none"}}):new AudioContext();
      }
      // Some output devices leave the context open but never advance
      // its clock. Offer the same explicit muted retry as the Apple demo.
      watchdog=setTimeout(()=>{
        if(ticket===epoch&&(!running||context.currentTime<=started))failed(ticket);
      },5000);
      const resumed=context.resume();
      if(!loading)loading=Promise.all(mixes.map(encoded=>context.decodeAudioData(Uint8Array.from(atob(encoded),c=>c.charCodeAt(0)).buffer)));
      [buffers]=await Promise.all([loading,resumed]);
      if(ticket!==epoch||!current.playing)return;
      head=current.time;
      started=context.currentTime+.012;
      buffers.forEach((buffer,i)=>{
        const node=context.createBufferSource(),gain=context.createGain();
        node.buffer=buffer;
        gain.gain.setValueAtTime(level(i),started);
        node.connect(gain).connect(context.destination);
        players.push({node,gain});
        node.start(started,head);
      });
      running=true;
    }catch{failed(ticket)}
  }
  return {
    command(next){
      const change=current&&next.seek!==current.seek;
      const switched=current&&next.source_b!==current.source_b;
      current=next;
      if(!next.playing){epoch++;stop();head=next.time;return}
      if(silent&&next.volume>0){stop();release()}
      if(running&&(!change||switched&&Math.abs(now()-next.time)<.08)){gain();return}
      stop();head=next.time;start(++epoch);
    },
    clock(){
      if(!running)return null;
      const t=now();
      return {seek:current.seek,time:t,finished:t>=Math.min(album.duration,buffers[0].duration)};
    },
    close(){epoch++;stop();release()}
  };
}
const byId=id=>document.getElementById(id);
const root=byId("player"),panel=byId("panel"),tune=byId("tune"),statusBox=byId("status");
const marks=byId("marks"),chapters=byId("chapters");
if(embedded)root.classList.add("inline");
const art=byId("art"),wideArt=art.src,tallArt="data:image/jpeg;base64,PORTRAIT";
function fitArt(){
  const next=root.clientWidth<root.clientHeight*.83?tallArt:wideArt;
  if(art.src!==next)art.src=next;
}
fitArt();
new ResizeObserver(fitArt).observe(root);
const deck=soundtrack(mixes,canMute=>{
  player.send("suspend");
  byId("message").textContent=canMute?"Audio unavailable":"Couldn’t start playback";
  byId("retry").hidden=!canMute;
  statusBox.hidden=false;
});
const defaults={tint:.075,blur:1.3,refraction:.97,width:742,accent:0xff8751};
const settings={...defaults};
const jump=album.chapters.map(mark=>{
  const choice=document.createElement("button"),stamp=document.createElement("span");
  stamp.textContent=Math.floor(mark.at/60)+":"+String(Math.floor(mark.at%60)).padStart(2,"0");
  choice.append(stamp,document.createTextNode(mark.title));
  choice.onclick=()=>{
    player.send("set","time",mark.at);
    show(null);marks.focus({preventScroll:true});
  };
  chapters.append(choice);
  return choice;
});
const player=mountTransport(byId("stage"),{
  track:album,start:32,image:byId("art"),style:settings,globalKeys:true,blocked:()=>!panel.hidden||!chapters.hidden,
  webgpu:new URLSearchParams(location.search).get("renderer")!=="canvas",
  onRenderer:name=>{byId("renderer").textContent=name;root.dataset.renderer=name},
  onChapter:name=>jump.forEach((el,i)=>el.setAttribute("aria-current",String(album.chapters[i].title===name))),
  onStyle:value=>byId("code").value=value,
  onCommand:p=>{if(p.playing)statusBox.hidden=true;deck.command(p)},clock:deck.clock
});
byId("retry").onclick=()=>{
  player.send("set","gain",0);player.send("press","play");
  root.querySelector('[data-action="play"]').focus({preventScroll:true});
};
function show(menu){
  panel.hidden=menu!==panel;tune.setAttribute("aria-expanded",String(!panel.hidden));
  chapters.hidden=menu!==chapters;marks.setAttribute("aria-expanded",String(!chapters.hidden));
  if(panel.hidden)byId("code").hidden=true;
}
tune.onclick=()=>show(panel.hidden?panel:null);
marks.onclick=e=>{
  show(chapters.hidden?chapters:null);
  if(e.detail===0&&!chapters.hidden)chapters.querySelector('[aria-current=true]')?.focus();
};
chapters.addEventListener("keydown",e=>{
  if(!["ArrowDown","ArrowUp","Home","End"].includes(e.key))return;
  e.preventDefault();
  const next=jump.indexOf(e.target)+(e.key==="ArrowUp"?-1:1);
  jump[e.key==="Home"?0:e.key==="End"?jump.length-1:(next+jump.length)%jump.length].focus();
});
document.addEventListener("pointerdown",e=>{
  if(!panel.contains(e.target)&&!chapters.contains(e.target)&&!byId("tools").contains(e.target))show(null);
});
document.addEventListener("keydown",e=>{
  if(e.key==="Escape"&&(!panel.hidden||!chapters.hidden)){
    const trigger=panel.hidden?marks:tune;
    show(null);trigger.focus({preventScroll:true});e.preventDefault();
  }
});
const fields=[];
for(const [id,name,min,max,step] of [["refraction","Refraction",0,1,.01],["tint","Tint",0,.6,.005],["blur","Blur",0,20,.1],["width","Width",280,960,1]]){
  const field=document.createElement("label"),label=document.createElement("span");
  const input=document.createElement("input"),out=document.createElement("output");
  label.textContent=name;
  Object.assign(input,{id,type:"range",min,max,step,value:defaults[id]});
  field.append(label,input,out);byId("sliders").append(field);
  const write=()=>{input.value=settings[id];out.value=max<=1?Math.round(settings[id]*100)+"%":settings[id]};
  fields.push(write);write();
  input.oninput=()=>{settings[id]=+input.value;write();player.update({style:settings})};
}
byId("accent").oninput=e=>{settings.accent=parseInt(e.target.value.slice(1),16);player.update({style:settings})};
byId("reset").onclick=()=>{
  Object.assign(settings,defaults);for(const write of fields)write();
  byId("accent").value="#ff8751";player.update({style:settings});
};
byId("copy").onclick=async()=>{
  try{
    await navigator.clipboard.writeText(player.literal);
    byId("copy").textContent="Copied";setTimeout(()=>byId("copy").textContent="Copy style",1200);
  }catch{byId("code").hidden=false;byId("code").select()}
};
window.addEventListener("pagehide",e=>{if(!e.persisted){player.close();deck.close()}});
