// Test the two self-contained files with Playwright and local Chrome. No server.
const {chromium}=require("playwright");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/glass-command-menu");
const node=(p,id)=>p.locator('[data-id="'+id+'"]');
const state=p=>p.evaluate(()=>app.snapshot());
const desktop={width:940,height:650}, phone={width:375,height:780};

async function settle(p){
  await p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
  await p.waitForFunction(()=>app.state&&!app.state.frame.moving);
}
async function hit(p,id,touch=false){
  if(touch)await node(p,id).tap();else await node(p,id).click();
  await settle(p);
}
async function key(p,combo){
  await p.keyboard.press(combo);
  await settle(p);
}
async function middle(p,id){
  const b=await node(p,id).boundingBox();
  assert(b,id);
  return [b.x+b.width/2,b.y+b.height/2];
}
const focus=p=>p.evaluate(()=>document.activeElement.dataset.id);

async function search(p){
  const field=p.getByRole("combobox");
  assert.equal(await field.getAttribute("aria-label"),"Search commands");
  assert.equal(await focus(p),":search");
  assert.equal(await p.getByRole("listbox").count(),1);
  assert.equal(await node(p,"print0").getAttribute("aria-checked"),"true");
  assert.equal(await node(p,"pin").getAttribute("aria-keyshortcuts"),"Shift+Meta+P");
  await key(p,"ArrowDown");
  assert.equal((await state(p)).active,"pin");
  assert.equal(await field.getAttribute("aria-activedescendant"),await node(p,"pin").getAttribute("id"));
  await key(p,"Tab");
  assert.equal((await state(p)).active,"print0");
  await key(p,"Shift+Tab");
  assert.equal((await state(p)).active,"favorite");
  await field.fill("not a command");await settle(p);
  assert.equal((await state(p)).count,0);
  assert(await node(p,":run").isDisabled());
  assert.equal(await p.getByRole("status").first().textContent(),"No commands found");
  await key(p,"Enter");
  assert.equal((await state(p)).revision,0);
  await hit(p,":clear");assert.equal(await field.inputValue(),"");
  // An IME owns both the candidate text and its Return.
  await field.evaluate(el=>{
    el.dispatchEvent(new CompositionEvent("compositionstart",{bubbles:true}));
    el.value="水";
    el.dispatchEvent(new InputEvent("input",{bubbles:true,isComposing:true}));
    el.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,isComposing:true}));
  });
  await settle(p);
  assert.equal((await state(p)).query,"");
  assert.equal(await field.inputValue(),"水");
  await field.evaluate(el=>{
    el.value="wll";
    el.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true,data:"wll"}));
  });
  await settle(p);
  assert.equal((await state(p)).active,"print1");
  await key(p,"Enter");
  assert.equal((await state(p)).file,"Pond");
  assert.equal(await focus(p),":palette");
  assert.deepEqual(await p.evaluate(()=>window.actions),["print1"]);
  await key(p,"Meta+z");assert.equal((await state(p)).file,"Lift");
  await key(p,"Meta+Shift+z");assert.equal((await state(p)).file,"Pond");
  await hit(p,":undo");assert.equal((await state(p)).file,"Lift");
  await key(p,"Meta+k");
  assert.equal(await focus(p),":search");
  assert.equal(await node(p,"print1").getAttribute("aria-label"),"Water Lilies, Recent");
  await key(p,"Meta+Shift+p");assert.equal((await state(p)).collection.pins,1);
  await key(p,"Control+2");assert.equal((await state(p)).file,"Pond");
  await key(p,"Meta+1");assert.equal((await state(p)).file,"Lift");
  await key(p,"Control+k");await key(p,"Escape");
  assert.deepEqual((await state(p)).recent,["print0","print1","pin"]);
  await p.reload();await p.waitForFunction(()=>app.state?.snapshot.mode==="palette");
  assert.deepEqual((await state(p)).recent,["print0","print1","pin"]);
  assert.equal((await state(p)).collection.pins,0);
  assert.equal((await state(p)).undo,false);
  await p.mouse.move(...await middle(p,"print0"));
  await p.mouse.wheel(0,140);await p.waitForFunction(()=>app.snapshot().active!=="print0");
  await key(p,"Escape");
}

async function popup(p){
  await p.mouse.click(125,128,{button:"right"});await settle(p);
  assert.equal((await state(p)).mode,"context");
  assert.equal((await state(p)).revision,0);
  assert.equal(await p.getByRole("menu").count(),1);
  await node(p,"looks").hover();
  await p.waitForFunction(()=>app.state.snapshot.depth===2);await settle(p);
  assert.equal(await node(p,"looks").getAttribute("aria-expanded"),"true");
  assert.equal(await p.getByRole("menu").count(),2);
  assert.equal(await node(p,"look0").getAttribute("aria-checked"),"true");
  await p.mouse.move(...await middle(p,"look2"),{steps:7});
  await hit(p,"look2");
  assert.equal((await state(p)).notice,"Nocturne applied");
  await hit(p,":undo");
  assert.equal((await state(p)).collection.looks,0);
  await key(p,"Shift+F10");
  assert.equal(await focus(p),":palette");
  await key(p,"c");await key(p,"ArrowRight");
  assert.equal(await focus(p),"look0");
  await key(p,"ArrowDown");await key(p,"Enter");
  assert.equal((await state(p)).notice,"Amber applied");
  await key(p,"Meta+k");
  assert.equal(await node(p,"look1").getAttribute("aria-label"),"Amber, Recent");
  await hit(p,":context");await hit(p,"favorite");
  assert.equal((await state(p)).collection.favorites,1);
  await hit(p,":context");assert.equal(await node(p,"favorite").getAttribute("aria-checked"),"true");
  await hit(p,"trash");assert.equal((await state(p)).file,"Pond");
  await key(p,"Meta+1");assert.equal((await state(p)).file,"Pond");
  await hit(p,":undo");assert.equal((await state(p)).file,"Lift");
  // A second right click may drag directly to a row and release on it.
  await p.mouse.move(82,81);await p.mouse.down({button:"right"});await settle(p);
  await p.mouse.move(...await middle(p,"pin"),{steps:4});await p.mouse.up({button:"right"});await settle(p);
  assert.equal((await state(p)).collection.pins,1);
  assert.deepEqual(await p.evaluate(()=>window.actions),["look2","look1","favorite","trash","pin"]);
  await hit(p,":palette");await settle(p);
  const box=await node(p,":run").boundingBox();
  await p.mouse.click(box.x+box.width+3,box.y+20);await settle(p);
  assert.equal((await state(p)).mode,"palette");
  await p.mouse.click(8,8);await settle(p);
  assert.equal((await state(p)).mode,"idle");
}

async function touchFlow(p){
  const touch=id=>hit(p,id,true);
  assert.notEqual(await focus(p),":search");
  await touch(":context");await touch("prints");
  assert.equal((await state(p)).depth,2);
  assert.equal(await p.getByRole("menu").count(),1);
  await p.getByRole("menuitem",{name:"Back from Switch print"}).tap();await settle(p);
  await touch("looks");await touch("look3");
  assert.equal((await state(p)).notice,"Silver applied");
  await touch(":undo");
  const cdp=await p.context().newCDPSession(p);
  const finger=(type,x,y)=>cdp.send("Input.dispatchTouchEvent",{type,touchPoints:x?[{x,y}]:[]});
  await finger("touchStart",220,121);
  await p.waitForFunction(()=>app.state.snapshot.mode==="context");
  await finger("touchEnd");await settle(p);
  assert.equal((await state(p)).revision,1);
  await touch("favorite");
  await touch(":palette");
  assert.equal(await focus(p),":search");
  const center=await middle(p,"print0");
  await finger("touchStart",...center);
  for (let i=1;i<=5;i++)await finger("touchMove",center[0],center[1]-i*36);
  await finger("touchEnd");await settle(p);
  assert.equal((await state(p)).mode,"palette");
  assert.equal((await state(p)).revision,2);
  assert(await node(p,"trash").isVisible());
  await node(p,":search").fill("sIl");await settle(p);
  await p.setViewportSize({width:774,height:380});
  await settle(p);
  assert.equal((await state(p)).query,"sIl");
  await touch(":run");
  assert.deepEqual(await p.evaluate(()=>window.actions),["look3","favorite","look3"]);
  await touch(":palette");
  // A viewport-only resize leaves the underlying photograph at its original height.
  await p.setViewportSize(phone);
  await p.evaluate(()=>{
    Object.defineProperty(visualViewport,"height",{configurable:true,value:298});
    visualViewport.dispatchEvent(new Event("resize"));
  });
  await settle(p);
  assert(await p.evaluate(()=>app.state.frame.targets.every(t=>t.box.y+t.box.h<=298)));
  await p.evaluate(()=>{delete visualViewport.height;visualViewport.dispatchEvent(new Event("resize"))});
  await settle(p);
  await touch(":clear");
}

async function settings(p){
  await hit(p,":style");
  const dialog=p.locator("#glass");
  assert(await dialog.isVisible());
  const original=await p.evaluate(()=>app.state.style);
  await p.locator("#blur").focus();
  await key(p,"End");
  assert.equal(await p.evaluate(()=>app.state.style.blur),24);
  await key(p,"Escape");
  assert.deepEqual(await p.evaluate(()=>app.state.style),original);
  await hit(p,":style");
  await p.locator("#radius").focus();await key(p,"Home");
  await p.locator("#copy").click();
  await p.waitForFunction(()=>window.copied?.includes("radius: 12.000"));
  assert.match(await p.evaluate(()=>window.copied),/^chordkit\.Style/);
  await hit(p,":style");
  await p.locator("#reset").click();await settle(p);
  await p.evaluate(()=>window.deny=true);
  await p.locator("#copy").click();
  await p.locator("#manual").waitFor();
  assert.equal(await p.locator("#manual textarea").inputValue(),await p.evaluate(()=>app.state.literal));
  await p.locator("#manual button").click();
  await settle(p);
  assert.deepEqual(await p.evaluate(()=>app.state.style),original);
}

async function adapt(p){
  await p.emulateMedia({reducedMotion:"reduce",contrast:"more"});
  await p.evaluate(()=>{
    app.update({touch:false,scale:1.4,rtl:true,hinge:{x:461,y:0,w:18,h:650}});
    app.show();
  });
  await settle(p);
  assert(await p.evaluate(()=>app.state.finish.plate.opaque&&!app.state.frame.moving));
  assert((await middle(p,":search"))[0]>479);
  await hit(p,":context");await hit(p,"looks");
  assert.equal((await state(p)).depth,2);
  await key(p,"ArrowRight");assert.equal((await state(p)).depth,1);
  await key(p,"ArrowLeft");assert.equal((await state(p)).depth,2);
  await key(p,"Escape");await key(p,"Escape");
  assert.equal((await state(p)).mode,"idle");
  await p.evaluate(()=>app.update({rtl:false,hinge:{},scale:1}));
  await p.emulateMedia({reducedMotion:"no-preference",contrast:"no-preference"});
  await settle(p);
}

async function run(browser,renderer,page){
  const touch=page==="Inline.html";
  const p=await browser.newPage({offline:true,viewport:touch?phone:desktop,isMobile:touch,hasTouch:touch});
  p.setDefaultTimeout(9500);
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  try{
    await p.addInitScript(denyStorage=>{
      window.actions=[];
      document.addEventListener("command",e=>window.actions.push(e.detail));
      Object.defineProperty(navigator,"clipboard",{value:{async writeText(value){
        if(window.deny)throw Error("denied");
        window.copied=value;
      }}});
      if(denyStorage)Object.defineProperty(window,"localStorage",{get(){throw Error("blocked")}});
    },touch);
    await p.goto(pathToFileURL(resolve(out,page)).href+(renderer==="Canvas"?"?renderer=canvas":""));
    const ready=()=>p.waitForFunction(r=>document.querySelector(".chord")?.dataset.renderer===r&&
      app.state&&!app.state.finish.plate.opaque,renderer);
    await ready();await settle(p);
    if(touch)await touchFlow(p);
    else{await search(p);await ready();await popup(p);await adapt(p)}
    await settings(p);
    assert.equal(await p.locator(".chord").getAttribute("data-renderer"),renderer);
    assert.deepEqual(errors,[]);
    console.log(page,renderer,"passed offline",touch?"touch, long press and blocked storage":"keyboard, IME, flyouts and recents");
  }catch(e){
    console.error(page,renderer,errors,await state(p).catch(()=>null));
    throw e;
  }finally{await p.close()}
}

async function embeds(browser){
  const p=await browser.newPage({offline:true,viewport:desktop});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  try{
    await p.setContent('<button id="open">Start</button><section></section><section></section>'+
      '<style>section{position:relative;display:inline-block;width:407px;height:592px}</style>');
    await p.addStyleTag({path:resolve(out,"Chord.css")});
    await p.evaluate(async src=>{
      const url=URL.createObjectURL(new Blob([src],{type:"text/javascript"}));
      const api=await import(url);URL.revokeObjectURL(url);
      const [a,b]=document.querySelectorAll("section");
      window.actions=[];
      const catalog={items:[{id:"red",label:"Rouge",aliases:"red",keys:"⌘6"},{id:"more",label:"More"},
        {id:"blue",label:"Bleu",parent:"more",keys:"⌘7"}]};
      window.first=api.mountChord(a,{catalog,onCommand(id){actions.push(id);first.feedback("Saved",true)},
        onUndo(){actions.push("undo")}});
      window.second=api.mountChord(b,{catalog});
      document.querySelector("#open").onclick=()=>first.show("red");
    },readFileSync(resolve(out,"Chord.mjs"),"utf8"));
    await p.waitForFunction(()=>first.state&&second.state);
    assert(await p.evaluate(()=>first.state.finish.plate.opaque));
    await p.locator("#open").click();
    await p.getByRole("combobox").waitFor();
    await p.keyboard.press("Enter");
    await p.locator('[data-id=":undo"]').waitFor();
    assert.equal(await p.evaluate(()=>document.activeElement.id),"open");
    await p.locator('[data-id=":undo"]').click();
    await p.evaluate(()=>first.context(12,15));
    await p.getByRole("menuitem",{name:"More, submenu"}).click();
    await p.getByRole("menuitem",{name:"Bleu"}).click();
    assert.deepEqual(await p.evaluate(()=>window.actions),["red","undo","blue"]);
    assert.deepEqual(await p.evaluate(()=>first.snapshot().recent),["blue","red"]);
    assert.deepEqual(await p.evaluate(()=>second.snapshot().recent),[]);
    await p.evaluate(()=>first.replace({items:[{id:"next",label:"Continue",keys:"⌘8"}]}));
    await p.evaluate(()=>first.show());
    await p.getByRole("option",{name:"Continue"}).waitFor();
    await p.keyboard.press("Control+8");
    assert.deepEqual(await p.evaluate(()=>window.actions),["red","undo","blue","next"]);
    // A hidden tab cannot keep the press or claim the host's shortcuts.
    await p.evaluate(()=>first.update({globalKeys:true}));
    const button=p.locator('section').first().locator('[data-id=":palette"]');
    await button.hover();
    await p.mouse.down();
    await p.evaluate(()=>{first.root.parentElement.style.display="none";first.update({})});
    await p.mouse.up();
    await p.keyboard.press("Control+8");
    await p.evaluate(()=>{first.root.parentElement.style.display="";first.update({})});
    await button.click();
    await p.getByRole("option",{name:"Continue"}).waitFor({timeout:2500});
    assert.deepEqual(await p.evaluate(()=>window.actions),["red","undo","blue","next"]);
    await p.evaluate(()=>{first.close();first.close();second.close()});
    assert.equal(await p.locator(".chord").count(),0);
    assert.deepEqual(errors,[]);
    console.log("Two independent mounts, custom catalogs, host callbacks, focus return and disposal passed");
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const renderer of ["WebGPU","Canvas"])for(const page of ["Chord.html","Inline.html"])await run(browser,renderer,page);
    await embeds(browser);
  }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
