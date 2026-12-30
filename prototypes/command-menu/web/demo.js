// This adapter is the only place the demo knows the composer's DOM or draft format.
(() => {
  const bytes=Uint8Array.from(atob("MENUBYTES"),c=>c.charCodeAt(0));
  const api=mountCommands(bytes);
  const panel=$("cmd-panel"), veil=$("cmd-veil"), controls=$("cmd-tuner"), tune=$("settings");
  const pickerModes=["models","palette","context"];
  const left=demo.querySelector(".tools.left");
  const apple=/Mac|iPhone|iPad/.test(navigator.platform);
  const command=button("Commands ("+(apple?"⌘K":"Ctrl+K")+")",()=>{},"round");
  command.id="palette-key"; command.append(menuIcon("command"),"K");
  command.setAttribute("aria-keyshortcuts","Meta+K Control+K");
  const context=button("Image actions",()=>{},"round");
  context.id="context-key";context.append(menuIcon("more",19));
  left.prepend(command,context);
  const triggers={models:$("agent"),palette:command,context,effort:$("effort")};
  const sampleKey=()=>state.draft.files.find(item=>files.get(item.key)===artwork)?.key;
  const artwork=sample();
  const options=()=>({model:draft.agent,effort:draft.effort,chat:!chat.hidden,draft:!!editor.value.trim()||!!state.draft.files.length,
    image:!!sampleKey(),waiting:state.count>0});
  // The composer and its menus share a catalog, including when a queued message is restored.
  const marks=new Map(api.present("models").view.rows.map(r=>[r.label,r.symbol]));
  const updateTools=renderSelectors;
  renderSelectors=()=>{
    updateTools();
    const name=marks.get(draft.agent);
    if(name)triggers.models.firstElementChild.replaceWith(menuIcon(name,16));
  };
  renderSelectors();
  let feedbackTimer;
  function feedback(text) {
    const el=$("cmd-feedback");
    clearTimeout(feedbackTimer);
    el.textContent=text;el.hidden=false;
    feedbackTimer=setTimeout(()=>el.hidden=true,1700);
  }
  async function copy(text,onDone) {
    try {await navigator.clipboard.writeText(text);onDone()}
    catch {
      openDialog("Copy text");
      const out=node("textarea");out.value=text;out.readOnly=true;out.setAttribute("aria-label","Text to copy");
      $("viewer").append(out);out.focus();out.select();
    }
  }
  function invoke({picked,model,prompt}) {
    const {id,label}=picked;
    if(model || id.startsWith("level")) {
      draft[model?"agent":"effort"]=label;
      action();
      announce((model?"Model":"Reasoning effort")+" set to "+label);
    } else if(prompt) {
      if(!sampleKey())attach([artwork]);
      const add=editor.value.trim()?"\n"+prompt:prompt;
      editor.setRangeText(add,editor.value.length,editor.value.length,"end");
      action();editor.focus({preventScroll:true});
    } else if(id==="files")$("files").click();
    else if(id==="queue")options().draft?action("enqueue"):addExample();
    else if(id==="edit")action("edit");
    else if(id==="preview")preview(artwork);
    else if(id==="attach")sampleKey()?action("",[],sampleKey()):attach([artwork]);
    else if(id==="scene")showChat(chat.hidden);
    else if(id==="copy")copy(artwork.name,()=>feedback("File name copied"));
    else if(id==="tune")openTuner(true);
  }
  const popup=commandPanel(api,{apple,options,invoke,tuner:controls});
  const remember=setActive;
  function launch(id,source="pointer",at=null) {
    const el=triggers[id];
    hideMenu();hideTuner();stopReplay();
    const i=pickerModes.indexOf(id);
    if(i>=0&&mode!==i)remember(i);
    popup.present(id,el.hidden?$("add"):el,source,at);
  }
  setActive=i=>{
    remember(i);
    openTuner(false);
    launch(pickerModes[mode],"switch");
  };
  replay=()=>launch(pickerModes[mode]);
  picker.querySelector(".proto-picker-replay").onclick=replay;
  choose=id=>launch(id==="agent"?"models":"effort");
  function toggle(id,el,source) {
    if(popup.showing&&popup.trigger===el)popup.send("dismiss","",source);
    else launch(id,source);
  }
  let opening=null;
  for(const [id,el] of Object.entries(triggers)){
    el.setAttribute("aria-controls",panel.id);
    el.setAttribute("aria-haspopup","dialog");
    el.setAttribute("aria-expanded","false");
    let mousePress=false;
    el.onpointerdown=e=>{
      mousePress=e.pointerType==="mouse"&&e.button===0&&!e.ctrlKey;
      if(!mousePress)return;
      e.preventDefault();toggle(id,el,"pointer");
      if(popup.showing)opening={x:e.clientX,y:e.clientY,el};
    };
    el.onclick=e=>{
      // Some Safari versions deliver MouseEvent here with no pointerType.
      if(e.detail===0||!mousePress)toggle(id,el,e.detail===0?"keyboard":"touch");
      mousePress=false;
    };
    el.onkeydown=e=>{
      if(e.key!=="ArrowDown"&&e.key!=="ArrowUp")return;
      e.preventDefault();e.stopPropagation();launch(id,"keyboard");
      if(e.key==="ArrowUp")popup.send("end");
    };
  }
  const local=e=>{
    const r=demo.getBoundingClientRect();
    return {x:(e.clientX-r.left)/r.width,y:(e.clientY-r.top)/r.height};
  };
  const overArt=e=>e.target===demo || e.target.closest("#print");
  demo.addEventListener("contextmenu",e=>{
    if(!overArt(e) && e.target!==veil)return;
    e.preventDefault();
    launch("context","pointer",local(e));
    opening={x:e.clientX,y:e.clientY,context:true,time:performance.now()};
  });
  let hold=null;
  function cancelHold(){if(hold)clearTimeout(hold.timer);hold=null}
  demo.addEventListener("pointerdown",e=>{
    if(e.pointerType==="mouse"||!overArt(e)||popup.showing)return;
    cancelHold();
    hold={x:e.clientX,y:e.clientY,timer:setTimeout(()=>{
      launch("context","touch",local(e)); cancelHold();
    },500)};
  });
  document.addEventListener("pointermove",e=>{
    if(hold&&Math.hypot(hold.x-e.clientX,hold.y-e.clientY)>10)cancelHold();
  });
  document.addEventListener("pointercancel",()=>{cancelHold();opening=null});
  document.addEventListener("pointerup",e=>{
    cancelHold();
    const start=opening;opening=null;
    if(!start||!popup.showing||e.pointerType!=="mouse")return;
    const travelled=Math.hypot(start.x-e.clientX,start.y-e.clientY)>10;
    const row=e.target.closest(".cm-option:not(:disabled)");
    if(row && (travelled||start.context)) popup.send("pick",row.dataset.id,"pointer");
    else if(!panel.contains(e.target)&&!start.el?.contains(e.target) &&
          (start.context ? performance.now()-start.time>500 : travelled)) popup.send("dismiss","","outside");
  },true);
  function inside(target) {
    return panel.contains(target)||controls.contains(target)||picker.contains(target)||
      Object.values(triggers).some(el=>el.contains(target))||tune.contains(target)||$("night").contains(target);
  }
  document.addEventListener("pointerdown",e=>{
    if(!controls.hidden&&!controls.contains(e.target)&&!tune.contains(e.target)&&!picker.contains(e.target))openTuner(false);
    if(popup.showing&&!inside(e.target))popup.send("dismiss","","outside");
  },true);
  document.addEventListener("focusin",e=>{
    if(popup.showing&&!inside(e.target)&&!panel.inert)popup.send("dismiss","","outside");
  });
  document.addEventListener("keydown",e=>{
    if($("preview").open||e.isComposing||e.keyCode===229)return;
    const key=e.key, modifier=e.metaKey||e.ctrlKey;
    const use=()=>{e.preventDefault();e.stopImmediatePropagation()};
    if(modifier&&key.toLowerCase()==="k"){
      use();toggle("palette",command,"keyboard");return;
    }
    if(key==="ContextMenu"||e.shiftKey&&key==="F10"){
      use();launch("context","keyboard");return;
    }
    if(modifier&&key.toLowerCase()==="u"){
      if(popup.showing)popup.send("dismiss","","keyboard");return;
    }
    if(key==="Escape"&&!controls.hidden){use();openTuner(false);tune.focus({preventScroll:true});return}
    if(!popup.showing||panel.contains(e.target)||!controls.hidden)return;
    if(key==="Escape"){use();popup.send("escape")}
    else if(key==="ArrowDown"||key==="ArrowUp"||key==="Enter"){
      use();popup.send(key==="Enter"?"accept":key==="ArrowDown"?"down":"up");
    } else if(!modifier&&key.length===1&&popup.view.placeholder&&!/^[123rR]$/.test(key)){
      use();$("cmd-input").focus({preventScroll:true});popup.send("query",popup.view.query+key);
    }
  },true);
  for(const event of ["drop","paste"])demo.addEventListener(event,e=>{
    if(popup.showing && (e.clipboardData||e.dataTransfer)?.files.length)popup.send("dismiss","","outside");
  },true);

  // The panel is a live control for just the menu material. Nothing is written to local storage.
  const parameters=[
    ["blur","Blur",.5,32,.5," pt"],["tint","Tint",0,1,.01,""],["saturation","Saturation",0,3,.1,"×"],
    ["radius","Corner radius",8,30,1," pt"],["row","Row height",30,56,1," pt"],["duration","Open",0,450,5," ms"]
  ];
  function openTuner(open) {
    controls.hidden=!open;tune.setAttribute("aria-expanded",String(open));
    if(open&&!popup.showing)launch(pickerModes[mode],"switch");
    popup.layout();
  }
  tune.setAttribute("aria-controls",controls.id);label(tune,"Customize menu");
  tune.onclick=()=>openTuner(controls.hidden);
  for(const [key,name,min,max,step,suffix] of parameters) {
    const row=node("label",name), output=node("output"), range=node("input");
    Object.assign(range,{type:"range",id:"cmd-"+key,min,max,step,value:popup.style[key]});
    row.htmlFor=range.id;row.append(output);$("cmd-sliders").append(row,range);
    range.oninput=()=>{popup.style[key]=range.valueAsNumber;output.value=range.value+suffix;popup.layout()};
    range.oninput();
  }
  $("cmd-reset").onclick=()=>{
    for(const [key] of parameters){const el=$("cmd-"+key);el.value=api.defaults[key];el.oninput()}
    $("cmd-speed").value=1;
  };
  $("cmd-copy").onclick=()=>{
    const text="commands.Style {\n"+Object.entries(popup.style).map(([key,v])=>
      "    "+key+": "+(Number.isInteger(v)?v+".0":String(v))+",").join("\n")+"\n}";
    copy(text,()=>feedback("Blood style copied"));
  };
  function refresh() {
    popup.layout();
    $("cmd-path").textContent="Blood · Wasm · "+(gpu?"WebGPU":"browser glass");
  }
  window.addEventListener("resize",refresh);
  window.visualViewport?.addEventListener("resize",refresh);
  new ResizeObserver(refresh).observe(demo);
  new ResizeObserver(refresh).observe(form);
  new MutationObserver(refresh).observe(demo,{attributes:true,attributeFilter:["data-gpu","data-chat","data-dark"]});
  for(const preference of [coarse,contrast,opaque])preference.addEventListener("change",refresh);
  window.addEventListener("pagehide",e=>{if(!e.persisted)api.close()});
  requestAnimationFrame(()=>{launch(pickerModes[mode],"switch");refresh()});
})();
