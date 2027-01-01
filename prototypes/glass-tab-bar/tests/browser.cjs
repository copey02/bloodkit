// Run after build.py web, with Playwright and Google Chrome installed.
const assert=require("node:assert/strict");
const {chromium}=require("playwright");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/glass-tab-bar");
const url=file=>pathToFileURL(resolve(out,file)).href;

async function exercise(browser,renderer,phone){
  const width=phone?390:820,height=phone?710:610,file=phone?"Inline.html":"Harbor.html";
  const page=await browser.newPage({offline:true,viewport:{width,height},hasTouch:phone,
    colorScheme:phone?"dark":"light",reducedMotion:phone?"reduce":"no-preference"});
  const errors=[];
  page.setDefaultTimeout(8000);
  page.on("pageerror",e=>errors.push(e.message));
  page.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await page.addInitScript(()=>Object.defineProperty(navigator,"clipboard",{value:{
    writeText:async text=>{window.copied=text}
  }}));
  await page.goto(url(file)+(renderer==="Canvas"?"?renderer=canvas":""));
  await page.waitForSelector('.harbor[data-renderer="'+renderer+'"] .glint-photo');
  const target=id=>page.locator('[data-id="'+id+'"]');
  const snapshot=()=>page.evaluate(()=>app.snapshot());
  const focus=()=>page.evaluate(()=>document.activeElement.dataset.id);
  const settle=async()=>{
    await page.evaluate(()=>new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok()))));
    await page.waitForFunction(()=>!app.state.frame.panel.moving);
  };
  const press=async id=>{
    const el=target(id);
    if(phone)await el.tap();else await el.click();
    await settle();
  };
  const key=async k=>{await page.keyboard.press(k);await settle()};
  const center=async id=>{
    const b=await target(id).boundingBox();assert(b,id);
    return [b.x+b.width/2,b.y+b.height/2];
  };
  await settle();
  assert.equal((await snapshot()).active,"Tide");
  assert.equal(await page.getByRole("tab",{selected:true}).getAttribute("aria-label"),"Shore");
  assert.equal(await page.locator('[role=tab][tabindex="0"]').count(),1);
  const original=await page.locator(".glint-photo").getAttribute("src");
  await press("tab:Stillwater");
  assert.equal((await snapshot()).active,"Stillwater");
  await page.waitForFunction(first=>document.querySelector(".glint-photo").src!==first,original);
  await key("ArrowLeft");assert.equal((await snapshot()).active,"Summit");
  await key("Meta+9");assert.equal((await snapshot()).active,"River");
  await key("Meta+3");assert.equal((await snapshot()).active,"Tide");
  const before=await snapshot();
  await key("Control+Tab");assert.equal((await snapshot()).active,"BlueHour");
  await key("Control+Shift+Tab");assert.equal((await snapshot()).active,"Tide");
  await key("Shift+ArrowRight");
  assert.equal((await snapshot()).tabs[3].id,"Tide");
  assert.equal((await snapshot()).active,"Tide");
  await key("Shift+ArrowLeft");assert.deepEqual(await snapshot(),before);
  const n=(await snapshot()).tabs.length;
  // Window commands and reopen-closed-tab belong to the browser.
  assert.deepEqual(await page.evaluate(()=>["t","w"].map(key=>document.activeElement.dispatchEvent(
    new KeyboardEvent("keydown",{bubbles:true,cancelable:true,metaKey:true,shiftKey:true,key})))),[true,true]);
  assert.equal((await snapshot()).active,"Tide");
  await key("Meta+t");assert.equal((await snapshot()).tabs.length,n+1);
  await key("Meta+w");assert.equal((await snapshot()).tabs.length,n);
  await press(":new");assert.equal((await snapshot()).active,"new-2");
  await press("close:new-2");assert.equal((await snapshot()).tabs.length,n);
  await key("Meta+3");
  await press("tool:favorite");assert((await snapshot()).tabs[2].dirty);
  await press("close:Tide");assert.equal(await focus(),":keep");
  assert.equal(await page.getByRole("alertdialog").count(),1);
  assert.equal(await target(":keep").getAttribute("aria-label"),"Keep open. Shore has unsaved changes");
  await key("Tab");assert.equal(await focus(),":discard");
  await key("Escape");assert.equal((await snapshot()).active,"Tide");
  await press("tool:save");assert(!(await snapshot()).tabs[2].dirty);
  assert.equal(await focus(),"tool:favorite");
  await press(":menu");assert.equal(await focus(),"pick:Tide");
  await press("pin:BlueHour");assert((await snapshot()).tabs.find(t=>t.id==="BlueHour").pinned);
  await press("pin:BlueHour");assert(!(await snapshot()).tabs.find(t=>t.id==="BlueHour").pinned);
  await press("pick:BlueHour");
  await press(":menu");await press("audio:BlueHour");
  assert((await snapshot()).tabs.find(t=>t.id==="BlueHour").muted);
  await key("End");assert.equal(await focus(),"pick:River");
  await key("Enter");assert.equal((await snapshot()).active,"River");
  await press(":menu");await page.mouse.click(90,14);await settle();
  assert.equal(await focus(),":menu");
  await key("Meta+3");
  if(!phone){
    const id=(await snapshot()).active;
    const from=await center("tab:"+id),to=await center("tab:Tide");
    await page.mouse.move(...from);await page.mouse.down();
    await page.mouse.move(...to,{steps:12});
    await page.waitForFunction(()=>app.state.frame.panel.dragging);
    await page.keyboard.press("Escape");await page.mouse.up();await settle();
    assert.equal((await snapshot()).tabs[2].id,id);
    await page.mouse.move(...from);await page.mouse.down();
    await page.mouse.move(...to,{steps:9});await page.mouse.up();await settle();
    assert.equal((await snapshot()).tabs[3].id,id);
    await target("tab:Coast").click({button:"middle"});await settle();
    assert.equal(await focus(),":keep");
    await press(":discard");assert.equal((await snapshot()).tabs.length,n-1);
    assert.equal((await snapshot()).active,id);
  }else{
    const cdp=await page.context().newCDPSession(page);
    const touch=(type,x,y)=>cdp.send("Input.dispatchTouchEvent",{type,touchPoints:x?[{x,y}]:[]});
    const from=await center("tab:Summit"),to=await center("tab:Stillwater");
    await touch("touchStart",...from);await touch("touchMove",...to);await touch("touchEnd");
    await settle();assert.equal((await snapshot()).tabs[1].id,"Summit");
    const [x,y]=await center("tab:BlueHour");
    await touch("touchStart",x,y);await touch("touchMove",x+92,y);
    await page.waitForFunction(()=>app.state.frame.edge_hint==="After Shore");
    await touch("touchEnd");await settle();
    assert.equal((await snapshot()).tabs[3].id,"BlueHour");
    assert.equal((await snapshot()).active,"BlueHour");
  }
  await press("tool:style");
  assert(await page.locator("#glass").isVisible());
  await page.locator("#accent").evaluate(el=>{el.value="#ef633a";el.dispatchEvent(new Event("input",{bubbles:true}))});
  await settle();
  assert.equal(await page.evaluate(()=>app.state.frame.accent),0xef633a);
  await page.locator("#copy").click();
  await page.waitForFunction(()=>window.copied?.startsWith("harborkit.Style {"));
  await page.evaluate(()=>app.update({rtl:true,opaque:true}));await settle();
  await press("tab:Stillwater");assert.equal((await snapshot()).active,"Stillwater");
  assert(await page.evaluate(()=>app.state.finish.plate.opaque));
  assert.equal(await page.locator(".harbor").getAttribute("data-renderer"),renderer);
  assert.deepEqual(errors,[]);
  console.log(file,renderer,width,"passed");
  await page.close();
}

async function embedded(browser){
  const page=await browser.newPage({offline:true});
  await page.goto(url("Inline.html")+"?renderer=canvas");
  const result=await page.evaluate(async()=>{
    const changes=[];
    const add=()=>{
      const host=document.createElement("div");
      host.style.cssText="width:546px;height:277px;position:relative";
      document.body.append(host);
      return mountHarbor(host,{renderer:"canvas",model:{tabs:[{id:"a",title:"Photo A"},{id:"b",title:"Photo B"}]},
        onChange:m=>changes.push(m.active)});
    };
    const a=add(),b=add();
    const next=()=>new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok())));
    await next();
    a.root.querySelector('[data-id="tab:b"]').click();await next();
    const ids=[a.snapshot().active,b.snapshot().active];
    a.replace({tabs:[]});await next();
    const empty=!a.snapshot().tabs.length;
    a.close();b.close();a.close();
    return {changes,ids,empty};
  });
  assert.deepEqual(result,{changes:["b"],ids:["b","a"],empty:true});
  await page.close();
  console.log("Independent mounts, document callbacks and disposal passed");
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const renderer of ["Canvas","WebGPU"])for(const phone of [false,true])await exercise(browser,renderer,phone);
    await embedded(browser);
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
