"use strict";
const $ = id => document.getElementById(id);
const demo = $("demo"), area = $("draft-area"), editor = $("text"), form = $("composer");
const chat = $("chat"), art = $("art"), menu = $("menu"), tuner = $("tuner");
const picker = document.querySelector(".proto-picker");
const highlight = picker.querySelector(".proto-picker-highlight");
const items = [...picker.querySelectorAll(".proto-picker-item:not(.proto-picker-replay)")];
const reduce = matchMedia("(prefers-reduced-motion: reduce)");
const opaque = matchMedia("(prefers-reduced-transparency: reduce)");
const contrast = matchMedia("(prefers-contrast: more)");
const coarse = matchMedia("(pointer: coarse)");
const engine = createComposer(wasmBytes);
const style = {...engine.defaults};
const models = ["Opus 5.6", "Sonnet 5.6", "GPT-6.3", "Auto"];
const efforts = ["Low", "Medium", "High", "Extra high"];
const files = new Map(), sentKeys = new Set();
const draft = {agent:models[0],effort:"High",text:""};
let state = engine.act("", draft);
let dark = matchMedia("(prefers-color-scheme: dark)").matches;
let mode = 0, gpu, frame, owner, replayTimer, raf, last, serial = 0;
let rehearsing = false;
// What the last input was. A change made with a key lands at once.
let keys = false;
const input=byKey=>{keys=byKey;demo.toggleAttribute("data-keys",byKey)};
addEventListener("keydown",()=>input(true),true);
addEventListener("pointerdown",()=>input(false),true);
let shouldMeasure = true, lines = 1, previewURL, lastTiles, follow = true;
const paths = {
  plus:"M12 4v16M4 12h16", close:"M6 6l12 12M6 18 18 6",
  down:"M5 9l7 7 7-7", check:"m5 12 4 4 10-10", arrow:"M12 20V4m-7 7 7-7 7 7",
  sendNow:"M5 19 19 5M6 5h13v13", next:"m9 6 6 6-6 6",
  chat:"M19 17c2-2 2-4 2-6a9 8 0 0 0-18 0 8 8 0 0 0 2.3 5.5L4 21l5-2.3c3.8 1 7.5.3 10-1.7Z",
  image:"M4 3.5h16a1 1 0 0 1 1 1v15a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-15a1 1 0 0 1 1-1ZM3 17l6-6 5 5 3-3 4 4M15 8a1 1 0 1 0 2 0 1 1 0 0 0-2 0",
  sun:"M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0ZM12 2v2m0 16v2M2 12h2m16 0h2M5 5l1 1m12 12 1 1M5 19l1-1M18 6l1-1",
  moon:"M20 14A8.6 8.6 0 0 1 10 4a8.5 8.5 0 1 0 10 10Z",
  tune:"M3 7h4m5 0h9M3 17h9m5 0h4M7 7a2.5 2.5 0 1 0 5 0 2.5 2.5 0 0 0-5 0Zm5 10a2.5 2.5 0 1 0 5 0 2.5 2.5 0 0 0-5 0Z",
  paperclip:"m20 11-8.5 8.5a6 6 0 0 1-8.5-8.5l9-9a4.2 4.2 0 0 1 6 6l-9 9a2.1 2.1 0 0 1-3-3L14 6",
  clock:"M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM12 7v5l3 2",
  clockPlus:"M12 21a9 9 0 1 1 9-9M12 7v5l3 1.5m3.5 2V22m-3.25-3.25h6.5",
  agent:"M12 2v20M7 3.4l10 17.2M3.4 7l17.2 10M2 12h20M3.4 17 20.6 7M7 20.6 17 3.4",
  level:"M5 18v-4m7 4V9m7 9V4",
  doc:"M6 2h8l5 5v15H5V2zM14 2v6h5M8 12h8m-8 4h6",
  edit:"m14 5 4 4M3 21l5-1 13-13-4-4L4 16Z",
};
function icon(name, size=18, stroke=1.8) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  const path = document.createElementNS(svg.namespaceURI, "path");
  for (const [key, value] of Object.entries({width:size,height:size,viewBox:"0 0 24 24",fill:"none",
    stroke:"currentColor","stroke-width":stroke,"stroke-linecap":"round","stroke-linejoin":"round","aria-hidden":true})) {
    svg.setAttribute(key,value);
  }
  path.setAttribute("d",paths[name]);
  svg.append(path);
  return svg;
}
function node(name, text, className) {
  const el = document.createElement(name);
  if (text !== undefined) el.textContent = text;
  if (className) el.className = className;
  return el;
}
function label(el, value) {
  el.setAttribute("aria-label",value);
}
function button(title, action, className) {
  const el = node("button", undefined, className);
  el.type = "button";
  label(el, title);
  el.addEventListener("click", action);
  return el;
}
for (const el of document.querySelectorAll("[data-icon]")) {
  const id=el.dataset.icon;
  el.replaceChildren(icon(id,id==="plus" ? 21 : 18,id==="arrow" ? 2.6 : 1.8));
}
// Keep a stable File identity when multiple controls refer to the bundled print.
let sampleFile;
const sample = () => {
  if (!sampleFile) {
    const bin = atob(art.src.split(",")[1]);
    sampleFile=new File([Uint8Array.from(bin,c=>c.charCodeAt(0))],"Headlands.jpg",{type:"image/jpeg"});
  }
  return sampleFile;
};
const print = new Image();
print.src=art.src; print.alt="Headlands, coastal print";
$("print").append(print);
$("print").onclick=()=>preview(sample());
function announce(text) {
  $("notice").textContent=text;
}
function box(el, r, dx=0, dy=0) {
  el.hidden = !(r.w > 0 && r.h > 0);
  if (el.hidden) return;
  const rtl=getComputedStyle(form).direction==="rtl";
  Object.assign(el.style,{left:rtl?"auto":(r.x-dx)+"px",right:rtl?(r.x-dx)+"px":"auto",top:(r.y-dy)+"px",width:r.w+"px",height:r.h+"px"});
}
const meter=document.createElement("canvas").getContext("2d");
function measurements() {
  const touch = coarse.matches || demo.clientWidth <= 560;
  const line = touch ? 22 : 21;
  demo.style.setProperty("--line-h", line+"px");
  demo.style.setProperty("--editor", (touch?17:16)+"px");
  meter.font='500 13.5px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif';
  const agent = Math.ceil(meter.measureText(draft.agent).width) + 60;
  const effort = Math.ceil(meter.measureText(draft.effort).width) + 39;
  const styleForHost={...style,duration:Math.min(600,style.duration)};
  const value=rehearsing ? $("rehearsal").textContent : editor.value;
  const width=engine.measure(area.getBoundingClientRect().width,demo.clientHeight-32,touch,line,mode,
    !!value || !!state.draft.files.length,agent,$("effortSlot").checked?effort:0,$("queueSlot").checked,styleForHost);
  const measure=$("measure");
  measure.style.width=width+"px";
  measure.textContent=value+"\u200B";
  lines=Math.max(1,Math.round(measure.scrollHeight/line));
  shouldMeasure=false;
}
function paint(t) {
  raf=0;
  if (shouldMeasure) measurements();
  const still = reduce.matches || !last;
  // The first frame after a rest must not spend the time asleep.
  const dt = last ? Math.min(frame.moving?40:16.7,Math.max(t-last,0)) : 0;
  frame=engine.frame(lines,dt*Number($("speed").value),still);
  last=t;
  const f=frame;
  form.style.height=f.surface.h+"px";
  form.style.setProperty("--curve", f.radius+"px");
  const solid = opaque.matches || contrast.matches;
  const alpha = solid ? 1 : engine.density(style.tint,!dark);
  form.style.setProperty("--alpha",alpha);
  form.style.setProperty("--blur",style.blur+"px");
  form.style.setProperty("--sat",style.saturation);
  box(editor,f.editor);
  const padding = Math.max(0, (f.editor.h - f.visible_lines*parseInt(demo.style.getPropertyValue("--line-h"),10))/2);
  editor.style.paddingBlock=padding+"px";
  if (rehearsing) {
    box($("rehearsal"),f.editor);
    $("rehearsal").style.paddingBlock=padding+"px";
  }
  for (const id of ["add","agent","effort","queue","voice","send"]) {
    box($(id),f[id]);
    if (id!=="voice" && id!=="add" && id!=="send") {
      $(id).style.opacity=f.opacity;
      $(id).inert=f.opacity<.85;
    }
  }
  if (state.count && f.top.h>0) {
    box($("top"),f.top);
    for (const id of ["next","edit","now","remove"]) box($(id),f[id]);
    $("top").inert=f.top.h < f.edit.h;
  } else $("top").hidden=true;
  const on = !state.assist.streaming && !editor.value.trim() && !state.draft.files.length;
  $("send").disabled=on;
  const accent=style.accent;
  const rgb=accent && !on ? [accent>>16,(accent>>8)&255,accent&255] : dark?[250,250,252]:[24,25,29];
  const a=on ? .35:1;
  const face=$("send").firstElementChild;
  box(face,f.face,f.send.x,f.send.y);
  form.style.setProperty("--send","rgb("+rgb.join(" ")+" / "+a+")");
  form.style.setProperty("--arrow",dark && (!accent || on)?"#151518":"white");
  form.style.setProperty("--face",f.face_radius+"px");
  layoutAttachments(f);
  const compact = !!state.draft.files.length && f.visible===0;
  if (compact !== $("add").hasAttribute("data-files")) {
    $("add").toggleAttribute("data-files",compact);
    $("add").replaceChildren(icon(compact?"paperclip":"plus",21));
    label($("add"),compact ? "View attachments or add files" : "Add files or insert an example");
  }
  const tail=f.surface.h+parseFloat(getComputedStyle(area).bottom)+16;
  demo.style.setProperty("--tail",tail+"px");
  if (!chat.hidden && follow) chat.scrollTop=chat.scrollHeight;
  if(chat.hidden)paintGlass(f,solid);
  if (!menu.hidden) positionMenu();
  if (f.moving) requestPaint(false);
}
function requestPaint(measure=true, snap=false) {
  shouldMeasure ||= measure;
  if (snap) last=0;
  if (!raf) raf=requestAnimationFrame(paint);
}
function status() { $("renderer").textContent="Blood · Wasm · "+(gpu?"WebGPU":"Canvas"); }
function fallback() {
  gpu=null;
  demo.removeAttribute("data-gpu");
  status();requestPaint();
}
function theme() {
  demo.toggleAttribute("data-dark",dark);
  $("night").replaceChildren(icon(dark?"sun":"moon"));
  $("night").setAttribute("aria-pressed",String(dark));
  label($("night"),dark?"Light glass":"Dark glass");
  requestPaint(false);
}
function showChat(on) {
  chat.hidden=!on;
  demo.toggleAttribute("data-chat",on);
  $("scene").replaceChildren(icon(on?"image":"chat"));
  $("scene").setAttribute("aria-pressed",String(on));
  label($("scene"),on?"Show artwork":"Show conversation");
  follow=true;
  requestPaint(false);
}
function renderSelectors() {
  for (const [id,kind] of [["agent","agent"],["effort","level"]]) {
    const el=$(id), chevron=icon("down",11,2.4);
    chevron.classList.add("chevron");
    el.replaceChildren(...(id==="agent"?[icon(kind,16,2.2)]:[]),node("span",draft[id]),chevron);
    label(el,(id==="agent"?"Model":"Effort")+" · "+draft[id]);
  }
  if (state.count) {
    const title=state.summary;
    $("edit").firstElementChild.textContent=title;
    label($("edit"),"Edit queued message · "+title);
    $("next").replaceChildren(icon("clock",16));
    $("next").disabled=state.count===1;
    if (state.count>1) $("next").append(String(state.count));
    label($("next"),state.count===1?"Queued message":state.count+" queued · Show next");
  }
}
function action(kind="", added=[], removed="") {
  stopReplay();
  draft.text=editor.value;
  state=engine.act(kind,draft,added,removed);
  draft.agent=state.draft.agent;draft.effort=state.draft.effort;
  if (editor.value!==state.draft.text) editor.value=state.draft.text;
  if (state.sent) {
    const message=state.sent, bubble=node("div",message.text,"mine");
    for (const file of message.files) {
      sentKeys.add(file.key);
      const open=button("Preview "+file.name,()=>preview(files.get(file.key)),"file");
      open.append(icon(file.image?"image":"doc"),file.name);
      bubble.append(open);
    }
    $("messages").append(bubble,node("div",message.agent+" · "+message.effort+" · Local preview","meta"));
    document.dispatchEvent(new CustomEvent("quill-send",{detail:{...message,files:message.files.map(f=>files.get(f.key))}}));
    showChat(true);
    if(kind==="send")reply();
  }
  const keep=new Set([...state.retained,...state.draft.files.map(f=>f.key)]);
  for (const key of files.keys()) if (!keep.has(key) && !sentKeys.has(key)) files.delete(key);
  if (kind==="edit") editor.focus({preventScroll:true});
  assist();renderSelectors();requestPaint(true,keys && kind!=="" && kind!=="input");
}

function readableSize(file) {
  if (file.size<1024) return file.size+" B";
  if (file.size<1048576) return Math.round(file.size/1024)+" KB";
  return (file.size/1048576).toFixed(1)+" MB";
}
function attach(list) {
  const added=[];
  for (const file of list) {
    if (!file.name) continue;
    const key="file"+(++serial);
    files.set(key,file);
    added.push({key,name:file.name,image:file.type.startsWith("image/")});
  }
  if (added.length) {
    action("",added);
    announce(added.length===1 ? "Attached "+added[0].name : "Attached "+added.length+" files");
  }
}
function previewClean() {
  $("viewer").replaceChildren();
  if (previewURL) URL.revokeObjectURL(previewURL);
  previewURL=null;
}
function openDialog(name) {
  previewClean();
  $("filename").textContent=name;
  $("preview").toggleAttribute("data-still",keys);
  demo.style.setProperty("--viewer", Math.max(120,demo.clientHeight*.78-68)+"px");
  if (!$("preview").open) $("preview").showModal();
}
function preview(file) {
  if (!file) return;
  openDialog(file.name);
  const view=$("viewer");
  const info=()=>view.replaceChildren(icon("doc",38),node("p",(file.type||"File")+" · "+readableSize(file)));
  if (/^(image|audio|video)\//.test(file.type)) {
    const el=node(file.type.startsWith("image/")?"img":file.type.split("/")[0]);
    el.alt=file.name; el.controls=true;
    el.onerror=()=>{ if (el.isConnected) info(); };
    previewURL=URL.createObjectURL(file);
    el.src=previewURL;
    view.append(el);
  } else if (file.type.startsWith("text/") || /\.(md|json|js|csv|txt|blood|py|yaml|log)$/i.test(file.name)) {
    const text=node("pre","Loading…");view.append(text);
    file.slice(0,65536).text().then(t=>{
      text.textContent=t+(file.size>65536?"\n…":"");
    }).catch(()=>{text.textContent="This file could not be read."});
  } else if (file.type==="application/pdf") {
    const doc=node("iframe");
    doc.title=file.name;
    previewURL=URL.createObjectURL(file);
    doc.src=previewURL;
    doc.style.cssText="width:100%;height:var(--viewer);border:0";
    view.append(doc);
  } else info();
}
function showAll() {
  if (!state.draft.files.length) { $("preview").close(); return; }
  openDialog("Attachments");
  for (const f of state.draft.files) {
    const row=node("div",undefined,"entry");
    const show=button("Preview "+f.name,()=>preview(files.get(f.key)));
    show.append(icon(f.image?"image":"doc"),f.name);
    const detach=button("Remove "+f.name,()=>{ action("",[],f.key); showAll(); });
    detach.append(icon("close",16));
    row.append(show,detach);
    $("viewer").append(row);
  }
}
function layoutAttachments(f) {
  const list=$("attachments");
  box(list,f.files);
  const keys=state.draft.files.map(file=>file.key).join(",")+"-"+f.visible;
  if (lastTiles!==keys) {
    lastTiles=keys;
    list.replaceChildren();
    for (const item of state.draft.files.slice(0,f.visible)) {
      const file=files.get(item.key);
      const chip=node("div",undefined,"chip");
      const open=button("Preview "+item.name,()=>preview(file),"file");
      const img=node(item.image?"img":"span",undefined,"thumb");
      if (item.image) {
        const url=URL.createObjectURL(file);
        img.alt="";
        img.onload=()=>URL.revokeObjectURL(url);
        img.onerror=()=>{ URL.revokeObjectURL(url); img.replaceWith(icon("image")); };
        img.src=url;
      } else img.append(icon("doc"));
      const details=node("div",undefined,"details");
      details.append(node("strong",item.name),node("small",readableSize(file)));
      open.append(img,details);
      const detach=button("Remove "+item.name,()=>action("",[],item.key),"detach");
      detach.append(icon("close",15,2.1));
      chip.append(open,detach); list.append(chip);
    }
    if (state.draft.files.length>f.visible && f.visible) {
      const more=button("All attachments",showAll);more.id="more";
      more.textContent="+"+(state.draft.files.length-f.visible);list.append(more);
    }
  }
  list.inert=f.files.h<f.tile.h;
  const side=f.add.w;
  [...list.querySelectorAll(".chip")].forEach((el,i)=>{
    box(el,{...f.tile,x:f.tile.x+(f.tile.w+8)*i},0,f.files.y);
    el.firstChild.style.width=f.tile.w-side+"px";
    el.lastChild.style.width=side+"px";
  });
  if ($("more")) box($("more"),f.more,0,f.files.y);
}
function hideMenu(focus=false) {
  menu.toggleAttribute("data-still",keys);
  menu.hidden=true;
  owner?.setAttribute("aria-expanded","false");
  if (focus) owner?.focus({preventScroll:true});
  owner=null;
}
function positionMenu() {
  if (!owner) return;
  const host=area.getBoundingClientRect(), r=owner.getBoundingClientRect();
  const y=Math.max(r.top-host.top,0);
  const x=Math.max(0,Math.min(r.left-host.left,host.width-menu.offsetWidth));
  Object.assign(menu.style,{left:x+"px",bottom:host.height-y+4+"px",maxHeight:Math.max(100,r.top-demo.getBoundingClientRect().top-16)+"px"});
  menu.style.setProperty("--pivot",r.left-host.left-x+r.width/2+"px");
}
function openMenu(id,build) {
  const el=$(id),same=owner===el;
  hideMenu();hideTuner();
  if (same) return;
  owner=el;el.setAttribute("aria-expanded","true");
  typed="";
  menu.replaceChildren();
  function option(title,symbol,fn,check) {
    const entry=button(title,()=>{hideMenu(true);fn()});
    entry.tabIndex=-1;
    entry.setAttribute("role",check===undefined?"menuitem":"menuitemradio");
    if (check!==undefined) entry.setAttribute("aria-checked",String(check));
    entry.append(icon(symbol,16),node("span",title));
    if (check) entry.append(icon("check",15,2.3));
    menu.append(entry);
  }
  build(option);
  menu.hidden=false;positionMenu();
  // A pointer highlights what it is over. A key starts at the current choice.
  (keys && (menu.querySelector("[aria-checked=true]") || menu.querySelector("button")) || menu).focus({preventScroll:true});
}
// With a mouse a menu opens on press, so press, drag and release picks in one motion. Touch and keys open it on click.
let held=null, typed="";
function opens(id,open) {
  const el=$(id);
  el.setAttribute("aria-haspopup","menu");
  el.addEventListener("pointerdown",e=>{
    if (e.pointerType!=="mouse" || e.button || e.ctrlKey) return;
    held={x:e.clientX,y:e.clientY,at:e.timeStamp};
    open();
  });
  el.addEventListener("mousedown",e=>e.preventDefault());
  el.addEventListener("click",()=>{if (!held) open()});
}
document.addEventListener("pointerup",e=>{
  if (!held || e.pointerType!=="mouse") return;
  const meant=Math.hypot(e.clientX-held.x,e.clientY-held.y)>6 || e.timeStamp-held.at>300;
  setTimeout(()=>{held=null});
  if (!meant || menu.hidden || owner?.contains(e.target)) return;
  const entry=menu.contains(e.target) && e.target.closest("button");
  if (entry) entry.click(); else if (!menu.contains(e.target)) hideMenu();
});
addEventListener("pointercancel",()=>{held=null});
menu.addEventListener("pointermove",e=>{
  const entry=e.pointerType==="mouse" && e.target.closest("button");
  if (entry && entry!==document.activeElement) entry.focus({preventScroll:true});
});
menu.addEventListener("pointerleave",()=>{if (!menu.hidden) menu.focus({preventScroll:true})});
// Letters typed together find an item. The same letter again moves to the next one that starts with it.
let typedAt=0;
function menuKey(e) {
  const options=[...menu.querySelectorAll("button")], at=options.indexOf(document.activeElement), n=options.length;
  let to=-1;
  if (e.key==="ArrowDown") to=(at+1)%n;
  else if (e.key==="ArrowUp") to=at<0 ? n-1 : (at+n-1)%n;
  else if (e.key==="Home") to=0;
  else if (e.key==="End") to=n-1;
  else if (e.key==="Tab") { e.preventDefault();hideMenu(true);return; }
  else if (e.key.length===1 && e.key!==" " && !e.metaKey && !e.ctrlKey && !e.altKey) {
    const key=e.key.toLowerCase();
    typed=e.timeStamp-typedAt<1000 ? typed+key : key;
    typedAt=e.timeStamp;
    const same=[...typed].every(c=>c===key), find=same?key:typed;
    for (let k=same?1:0;k<=n && to<0;k++) {
      const i=(Math.max(at,same?-1:0)+k)%n;
      if (options[i].textContent.toLowerCase().startsWith(find)) to=i;
    }
  } else return;
  e.preventDefault();
  options[to]?.focus({preventScroll:true});
  options[to]?.scrollIntoView({block:"nearest"});
}
function choose(id,choices) {
  openMenu(id==="agent"||id==="effort" ? ($(id).hidden?"add":id):id, option=>{
    for (const value of choices) option(value,id==="agent"?"agent":"level",()=>{draft[id]=value;action()},draft[id]===value);
  });
}
const example="Make the sun a little warmer and keep the lighthouse in focus.\nLeave enough sky for a title.";
const queueExample="Try a square crop for the album cover.";
function addExample() {
  const before=editor.value;
  editor.value=queueExample;action("enqueue");editor.value=before;requestPaint();
}
function enqueue() {
  if (!editor.value.trim() && !state.draft.files.length) {
    openMenu("queue", opt=>opt("Queue an example","clock",addExample));
  } else action("enqueue");
}
function openAdd() {
  openMenu("add",option=>{
    option("Attach files…","paperclip",()=>$("files").click());
    option("Attach this print","image",()=>attach([sample()]));
    if (state.draft.files.length) option("All attachments","doc",showAll);
    menu.append(node("hr"));
    if (editor.value.trim() || state.draft.files.length) option("Queue draft","clockPlus",()=>action("enqueue"));
    if (!editor.value.trim()) option("Try a longer draft","edit",()=>{editor.value=example;editor.focus({preventScroll:true});requestPaint()});
    if (!state.draft.files.length) option("Queue an example","clock",addExample);
    if (state.count && $("now").hidden && !$("top").hidden) option("Send queued message","sendNow",()=>action("now"));
    if (state.count && $("top").hidden) {
      option("Edit queued message","edit",()=>action("edit"));
      option("Send queued message","sendNow",()=>action("now"));
      if (state.count>1) option("Next queued message","next",()=>action("next"));
      option("Remove queued message","close",()=>action("remove"));
    }
    if ($("agent").hidden || $("effort").hidden) menu.append(node("hr"));
    if ($("agent").hidden) option(draft.agent,"agent",()=>choose("agent",models));
    if ($("effort").hidden && $("effortSlot").checked) option(draft.effort+" effort","level",()=>choose("effort",efforts));
  });
}
$("files").onchange=e=>{attach(e.target.files);e.target.value=""};
opens("add",openAdd);
opens("agent",()=>choose("agent",models));
opens("effort",()=>choose("effort",efforts));
$("queue").onclick=enqueue;
for (const id of ["next","edit","now","remove"]) $(id).onclick=()=>action(id);
$("close").onclick=()=>$("preview").close();
// The contents stay while the card fades.
$("preview").onclose=()=>setTimeout(()=>{if (!$("preview").open) previewClean()},140);
$("preview").onclick=e=>{if (e.target===$("preview")) $("preview").close()};
function isFile(e) {return e.dataTransfer?.types.includes("Files")}
demo.addEventListener("dragover",e=>{
  if (!isFile(e)) return;
  e.preventDefault(); e.dataTransfer.dropEffect="copy";demo.setAttribute("data-drop","");
});
demo.addEventListener("dragleave",e=>{if (!demo.contains(e.relatedTarget)) demo.removeAttribute("data-drop")});
demo.addEventListener("drop",e=>{
  demo.removeAttribute("data-drop");
  if (!isFile(e)) return;
  e.preventDefault();hideMenu();attach(e.dataTransfer.files);
});
document.addEventListener("paste",e=>{
  if (e.clipboardData?.files.length && !$("preview").open) { e.preventDefault();attach(e.clipboardData.files); }
});
form.onsubmit=e=>{e.preventDefault();if(!composing)state.assist.streaming?stopReply():action("send")};
form.addEventListener("focusin",()=>requestPaint(false));
form.addEventListener("focusout",()=>requestPaint(false));
form.addEventListener("click",e=>{if(e.target===form) editor.focus()});
// Only committed text crosses the Wasm boundary. The platform owns composition.
let composing=false, timer=0;
const popup=$("choices"), voice=$("voice"), cpu=canvasGlass();
const stopReply=()=>{clearInterval(timer);timer=0;action("stop")};
function reply(){
  if(timer)clearInterval(timer);
  state=engine.act("stream",{...draft,text:editor.value});
  const bubble=node("div","","reply");
  $("messages").append(bubble);
  const words="The lighthouse anchors the left side of the print. Keep the warm sky and a little more room above the ridge.".split(" ");
  timer=setInterval(()=>{
    bubble.textContent+=words.shift()+" ";
    if(follow)chat.scrollTop=chat.scrollHeight;
    if(!words.length)stopReply();
  },280);
}
function assist(){
  const a=state.assist;
  voice.setAttribute("aria-pressed",String(a.listening));
  label(voice,a.listening?"End simulated dictation":"Preview dictation");
  $("send").toggleAttribute("data-stop",a.streaming);
  label($("send"),a.streaming?"Stop response":"Send message");
  $("counter").textContent=a.listening?"Voice preview":a.characters+(a.characters===1?" character":" characters")+" · ~"+a.tokens+(a.tokens===1?" token":" tokens");
  $("counter").hidden=!a.listening&&!a.characters;
  popup.hidden=composing||!a.choices.length||editor.selectionEnd!==editor.value.length;
  editor.setAttribute("aria-expanded",String(!popup.hidden));
  editor.removeAttribute("aria-activedescendant");
  if(popup.hidden){popup.replaceChildren();return}
  // Keep the rows while the list is the same, so a press can end on the one it started on.
  if(a.choices.join()!==[...popup.children].map(el=>el.textContent).join()){
    popup.replaceChildren(...a.choices.map((choice,i)=>{
      const item=button(choice,()=>{pick(i);action("accept");editor.focus()},"suggestion");
      item.textContent=choice;item.id="choice"+i;item.tabIndex=-1;item.setAttribute("role","option");
      item.onmousedown=e=>e.preventDefault();
      item.onpointermove=e=>{if(e.pointerType==="mouse"&&state.assist.index!==i){pick(i);assist()}};
      return item;
    }));
  }
  [...popup.children].forEach((el,i)=>el.setAttribute("aria-selected",String(i===a.index)));
  popup.children[a.index].scrollIntoView({block:"nearest"});
  editor.setAttribute("aria-activedescendant","choice"+a.index);
}
// The pointer and the arrow keys move one selection.
function pick(i){
  for(let n=0;n<state.assist.choices.length&&state.assist.index!==i;n++)state=engine.act("down",draft);
}
voice.onclick=()=>{
  if(state.assist.listening)editor.setRangeText("Keep the warm light.",editor.selectionStart,editor.selectionEnd,"end");
  action("voice");editor.focus();
};
editor.addEventListener("compositionstart",()=>{composing=true;popup.hidden=true});
editor.addEventListener("compositionend",()=>{composing=false;action("input")});
editor.oninput=()=>{if(composing)requestPaint();else action("input")};
editor.onselect=()=>{if(editor.selectionStart!==editor.value.length)popup.hidden=true};
editor.addEventListener("keydown",e=>{
  stopReplay();
  if(composing||e.isComposing||e.keyCode===229){if(!e.isComposing&&e.key==="Enter")e.preventDefault();e.stopPropagation();return}
  if(e.shiftKey)return;
  const key={ArrowUp:"up",ArrowDown:"down",Escape:"escape",Enter:"accept",Tab:"accept"}[e.key];
  if(key&&(!popup.hidden||key==="escape"&&state.assist.listening)){
    e.preventDefault();e.stopPropagation();action(key);return;
  }
  if(e.key==="Enter"){
    e.preventDefault();
    if(!state.assist.streaming)action(e.altKey?"enqueue":"send");
  }
});
function paintGlass(f,solid){
  if(!art.naturalWidth)return;
  const rect=form.getBoundingClientRect(),b=art.getBoundingClientRect();
  const p={x:rect.left-b.left+rect.width/2,y:rect.top-b.top+rect.height/2,w:rect.width,h:rect.height,
    radius:f.radius,tension:0,br:0,bx:0,by:0,opacity:1};
  const glass=[.9,style.saturation,style.blur,+!dark,...(dark?[.08,.09,.12]:[1,1,1]),solid?1:engine.density(style.tint,!dark)];
  const canvas=gpu?$("metal"):$("software");
  try{(gpu||cpu).draw(canvas,p,{width:b.width,height:b.height,image:art},glass,devicePixelRatio,solid)}
  catch(error){if(!gpu)throw error;fallback()}
}

chat.addEventListener("scroll",()=>{follow=chat.scrollHeight-chat.clientHeight-chat.scrollTop<4},{passive:true});
$("night").onclick=()=>{dark=!dark;theme()};
$("scene").onclick=()=>showChat(chat.hidden);

const controls=[
  ["blur","Blur",0.5,24,.5," pt"],["tint","Tint",0,1,.01,""],
  ["saturation","Saturation",0,3,.1,"×"],["radius","Corner radius",6,32,1," pt"],
  ["duration","Growth",0,480,10," ms"],["max_lines","Line limit",1,12,1,""]
];
function hideTuner() {
  tuner.toggleAttribute("data-still",keys);
  tuner.hidden=true;
  $("settings").setAttribute("aria-expanded","false");
}
$("settings").onclick=()=>{
  hideMenu();
  tuner.toggleAttribute("data-still",keys);
  tuner.hidden=!tuner.hidden;
  $("settings").setAttribute("aria-expanded",String(!tuner.hidden));
};
for (const [key,title,min,max,step,unit] of controls) {
  const row=node("label",title);
  const result=node("output"), slider=node("input");
  Object.assign(slider,{type:"range",id:key,min,max,step,value:style[key]});
  row.htmlFor=key;
  result.value=style[key]+unit;
  row.append(result);
  slider.oninput=()=>{
    style[key]=slider.valueAsNumber;
    result.value=style[key]+unit;
    $("source").hidden=true;
    requestPaint();
  };
  $("sliders").append(row,slider);
}
$("accent").onchange=e=>{style.accent=Number(e.target.value);$("source").hidden=true;requestPaint()};
$("queueSlot").onchange=$("effortSlot").onchange=()=>requestPaint();
$("reset").onclick=()=>{
  Object.assign(style,engine.defaults);
  for(const [key] of controls) {$(key).value=style[key];$(key).oninput()}
  $("effortSlot").checked=$("queueSlot").checked=true;
  $("speed").value=1;$("accent").value=style.accent;$("clarity").selectedIndex=1;
  requestPaint();
};
$("copy").onclick=async()=>{
  const code="quillkit.Style {\n"+Object.entries(style).map(([k,v])=>{
    const val=["accent","max_lines"].includes(k)?v+"u32":Number.isInteger(v)?v+".0":String(v);
    return "    "+k+": "+val+",";
  }).join("\n")+"\n}";
  try {
    await navigator.clipboard.writeText(code);
    $("copy").textContent="Copied";
    setTimeout(()=>$("copy").textContent="Copy Blood initializer",1500);
  } catch {
    $("source").hidden=false; $("source").value=code; $("source").select();
  }
};
function moveHighlight(still=true) {
  picker.toggleAttribute("data-still",still);
  const el=items[mode];
  highlight.style.width=el.offsetWidth+"px";
  highlight.style.transform="translateX("+el.offsetLeft+"px)";
}
function setActive(i) {
  stopReplay();
  if (i<0 || i>=items.length) i=0;
  hideMenu();hideTuner();
  mode=i;
  items.forEach((el,j)=>{
    el.toggleAttribute("data-active",j===i);
    if (i===j) el.setAttribute("aria-current","true"); else el.removeAttribute("aria-current");
  });
  moveHighlight(keys);
  try {
    const url=new URL(location);
    url.searchParams.set("v",i+1);
    history.replaceState(null,"",url);
  } catch { /* An embedded frame may disallow URL changes. */ }
  requestPaint(true,keys);
}
// Rehearse with inert text. A replay never modifies a draft, its selection or its undo history.
function stopReplay() {
  if (!rehearsing) return;
  clearTimeout(replayTimer);
  rehearsing=false;
  $("rehearsal").hidden=true;
  editor.style.opacity="";
  requestPaint();
}
function replay() {
  hideMenu(); hideTuner(); stopReplay();
  rehearsing=true;
  $("rehearsal").textContent=lines>1 ? "Give the sky more room." : example;
  editor.style.opacity="0";
  requestPaint();
  replayTimer=setTimeout(stopReplay,Math.min(4200,1100/Number($("speed").value)));
}
items.forEach((el,i)=>el.addEventListener("click",()=>setActive(i)));
picker.querySelector(".proto-picker-replay").onclick=replay;
document.addEventListener("pointerdown",e=>{
  stopReplay();
  if (!menu.contains(e.target) && !owner?.contains(e.target)) hideMenu();
  if (!tuner.contains(e.target) && !$("settings").contains(e.target)) hideTuner();
});
document.addEventListener("keydown",e=>{
  if ($("preview").open) return;
  if (e.key==="Escape") {
    stopReplay();
    if (!menu.hidden) hideMenu(true);
    else if (!tuner.hidden) {hideTuner();$("settings").focus()}
    else editor.blur();
    return;
  }
  if (!menu.hidden) { menuKey(e); return; }
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase()==="u") {
    e.preventDefault(); $("files").click(); return;
  }
  if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable) return;
  if (e.metaKey || e.ctrlKey || e.altKey || !tuner.hidden) return;
  const n=parseInt(e.key,10);
  if (n>=1 && n<=items.length) setActive(n-1);
  else if (e.key==="ArrowRight") setActive((mode+1)%items.length);
  else if (e.key==="ArrowLeft") setActive((mode+items.length-1)%items.length);
  else if (e.key.toLowerCase()==="r") replay();
});
document.addEventListener("focusin",e=>{
  if (e.target===editor) stopReplay();
  if (owner && !menu.contains(e.target) && !owner.contains(e.target)) hideMenu();
});
// Controls without a caption show their name. The first waits 500 ms, its neighbors follow at once for 300 ms,
// and a key shows it at once. A press takes it away.
const tip=$("tip");
let tipOwner=null, tipTimer, tipEnd=-1e9;
function caption(el) {
  if (!el || el.closest("#menu,#choices,dialog") || el.getAttribute("aria-expanded")==="true") return "";
  const text=el.textContent.trim(), cut=[...el.querySelectorAll("span,strong")].some(s=>s.scrollWidth>s.clientWidth+1);
  return !text || /^[\d+↻]+$/.test(text) || cut ? el.getAttribute("aria-label")||"" : "";
}
function hideTip() {
  clearTimeout(tipTimer);
  if (!tip.hidden) tipEnd=performance.now();
  tip.hidden=true;
}
function showTip(still) {
  const text=caption(tipOwner), host=demo.getBoundingClientRect(), r=tipOwner?.getBoundingClientRect();
  if (!text || !r.width) return;
  tip.textContent=text;
  tip.toggleAttribute("data-still",still);
  tip.hidden=false;
  const x=Math.max(8,Math.min(r.left-host.left+(r.width-tip.offsetWidth)/2,host.width-tip.offsetWidth-8));
  const above=r.top-host.top-tip.offsetHeight-6;
  tip.toggleAttribute("data-below",above<8);
  tip.style.left=x+"px";
  tip.style.top=(above<8 ? r.bottom-host.top+6 : above)+"px";
}
function aimTip(el,still) {
  if (el===tipOwner) return;
  hideTip();
  tipOwner=el;
  if (!caption(el)) return;
  if (still || performance.now()-tipEnd<300) showTip(true);
  else tipTimer=setTimeout(()=>showTip(false),500);
}
demo.addEventListener("pointermove",e=>{if (e.pointerType==="mouse" && !e.buttons) aimTip(e.target.closest("button"),false)});
demo.addEventListener("pointerleave",()=>aimTip(null,false));
demo.addEventListener("focusin",e=>{if (keys) aimTip(e.target.closest("button"),true)});
demo.addEventListener("focusout",()=>{if (keys) aimTip(null,true)});
addEventListener("pointerdown",hideTip,true);
addEventListener("keydown",e=>{if (e.key==="Escape" || e.key==="Enter" || e.key===" ") hideTip()},true);
function resize() {
  hideTip();
  if (!embedded) {
    demo.setAttribute("data-full","");
    demo.style.height=Math.floor(window.visualViewport?.height || innerHeight)+"px";
  }
  const panes=window.viewport?.segments||window.visualViewport?.segments;
  if(panes?.length===2){
    const b=[...panes].sort((a,b)=>b.y-a.y||a.x-b.x)[0];
    area.style.left=b.x+b.width/2+"px";area.style.width=Math.min(676,b.width-24)+"px";
  }else{area.style.left="";area.style.width=""}
  moveHighlight();requestPaint(true,true);
}
$("clarity").onchange=()=>{
  const i=$("clarity").selectedIndex;
  $("tint").value=[0,.47,1][i];$("blur").value=[1,6,12][i];
  $("tint").oninput();$("blur").oninput();
};
renderSelectors();assist();theme();
setActive((parseInt(new URLSearchParams(location.search).get("v"),10)||2)-1);
resize();
window.addEventListener("resize",resize);
window.visualViewport?.addEventListener("resize",resize);
new ResizeObserver(()=>requestPaint()).observe(area.parentElement);
for (const preference of [coarse,reduce,opaque,contrast]) preference.addEventListener("change",resize);
requestAnimationFrame(()=>requestAnimationFrame(()=>picker.setAttribute("data-ready","")));
status();
art.decode().then(async()=>{
  requestPaint();
  if(location.search.includes("canvas"))return;
  const renderer=await webGPU(fallback);
  if(!renderer)return;
  await renderer.upload(art);
  gpu=renderer;demo.setAttribute("data-gpu","");status();requestPaint(false);
}).catch(fallback);
window.addEventListener("pagehide",e=>{
  if (!e.persisted) { clearInterval(timer); gpu?.close();engine.close();previewClean(); }
});
