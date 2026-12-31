// Optional integration tests. Build first, then run with Playwright and Chrome available.
const assert=require("node:assert/strict");
const {chromium}=require("playwright");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/segments");
const url=name=>pathToFileURL(resolve(out,name+".html")).href;

async function open(browser,gpu,options={}) {
  const context=await browser.newContext({offline:true,viewport:{width:728,height:548},...options});
  if(!gpu)await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const page=await context.newPage(),errors=[];
  page.setDefaultTimeout(5500);
  page.on("pageerror",error=>errors.push(error.message));
  page.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  page.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await page.goto(url(gpu?"Segments":"Inline"));
  await page.waitForFunction(()=>art.complete&&art.naturalWidth>0&&component.frame.width>0);
  if(gpu)await page.waitForSelector("[data-gpu] canvas");
  return {page,async close(){await context.close();assert.deepEqual(errors,[])}};
}
const status=page=>page.evaluate(()=>[choice,Number(art.dataset.grade),component.frame.held]);
const settled=page=>page.waitForFunction(()=>!component.frame.held&&!component.frame.moving);

async function desktop(browser,gpu) {
  const {page,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:gpu?2:1});
  const $=id=>page.locator("#"+id);
  const radio=name=>page.getByRole("radio",{name,exact:true});
  const group=page.getByRole("radiogroup",{name:"Photo treatment"});
  const variant=name=>page.getByRole("button",{name,exact:true}).click();
  const checked=async name=>{
    assert.equal(await radio(name).getAttribute("aria-checked"),"true");
    assert.equal(await radio(name).getAttribute("tabindex"),"0");
    assert.equal(await group.locator('[tabindex="0"]').count(),1);
  };
  const mouse=page.mouse,key=k=>page.keyboard.press(k);
  assert.equal(await group.getByRole("radio").count(),3);
  await checked("Original");
  const r=await group.boundingBox(), y=r.y+r.height/2;
  await mouse.move(r.x+57,y);
  await mouse.down();
  await mouse.move(r.x+161,y,{steps:4});
  assert.deepEqual(await status(page),[0,1,true]);
  await checked("Original");
  await mouse.move(r.x+265,y);
  assert.deepEqual(await status(page),[0,2,true]);
  await mouse.move(r.x+265,y-96);
  assert.deepEqual(await status(page),[0,0,true]);
  await mouse.move(r.x+265,y);
  await mouse.up();
  await settled(page);
  await checked("Mono");
  assert.deepEqual(await status(page),[2,2,false]);
  assert.equal(await page.evaluate(()=>document.activeElement.getAttribute("aria-label")),"Mono");

  for(const stop of ["escape","cancel","blur","resize","outside"]){
    await mouse.move(r.x+57,y);
    await mouse.down();
    assert.deepEqual(await status(page),[2,0,true]);
    if(stop==="escape")await key("Escape");
    if(stop==="cancel")await group.dispatchEvent("pointercancel",{pointerId:1,isPrimary:true,pointerType:"mouse"});
    if(stop==="blur")await page.evaluate(()=>dispatchEvent(new Event("blur")));
    if(stop==="resize")await page.evaluate(()=>dispatchEvent(new Event("resize")));
    if(stop==="outside")await mouse.move(r.x+57,y-100);
    await mouse.up();
    assert.deepEqual(await status(page),[2,2,false],stop);
  }
  await radio("Vivid").click();
  await checked("Vivid");
  await key("ArrowRight");await checked("Mono");
  await key("ArrowRight");await checked("Original");
  await key("End");await checked("Mono");
  await key("Home");await checked("Original");
  await page.evaluate(()=>{stage.dir="rtl";updateBounds()});
  await key("ArrowLeft");await checked("Vivid");
  await mouse.click(r.x+57,y);
  await checked("Mono");
  await page.evaluate(()=>{stage.dir="ltr";updateBounds()});
  await variant("Icons");
  await checked("Mono");
  assert.equal(await group.locator("svg").count(),3);
  assert.equal(await group.locator("b").count(),0);
  await variant("Both");
  assert.equal(await group.locator("b").count(),3);
  await checked("Mono");
  await key("r");
  await page.waitForFunction(()=>component.frame.preview===1&&component.frame.held);
  await settled(page);
  await checked("Mono");
  await key("r");
  await radio("Original").click();
  await settled(page);
  assert.deepEqual(await status(page),[0,0,false]);

  await $("dark").click();
  assert.equal(await $("dark").getAttribute("aria-pressed"),String(gpu));
  await $("tune").click();
  await $("panel").waitFor();
  assert.match(await $("backend").textContent(),gpu?/WebGPU/:/Canvas/);
  const before=await group.screenshot();
  await $("refraction").focus();await key("Home");
  const after=await group.screenshot();
  assert(!before.equals(after),"the refraction slider must change actual pixels");
  await $("response").focus();await key("End");
  await $("padding").focus();await key("End");
  await $("radius").focus();await key("Home");
  assert.equal(await page.evaluate(()=>component.frame.radius),4);
  await page.evaluate(()=>Object.defineProperty(navigator,"clipboard",{
    configurable:true,value:{writeText:text=>{window.copiedStyle=text}}
  }));
  await $("copy").click();
  assert.equal(await page.evaluate(()=>window.copiedStyle),await $("code").inputValue());
  // An embedded preview can deny clipboard access. Test the selectable text path.
  await page.evaluate(()=>Object.defineProperty(navigator,"clipboard",{value:undefined}));
  await $("copy").click();
  await $("code").waitFor();
  const literal=await $("code").inputValue();
  assert.match(literal,/refraction: 0\.0,/);
  assert.match(literal,/response: 650\.0,/);
  await $("reset").click();
  assert.match(await $("code").inputValue(),/response: 255\.0,/);
  await key("Escape");
  assert(await $("panel").isHidden());

  const photo=resolve(__dirname,"../../composer/Headlands.jpg");
  await $("file").setInputFiles(photo);
  await page.waitForFunction(()=>art.src.startsWith("blob:")&&!document.getElementById("restore").hidden);
  if(gpu)await page.waitForSelector("[data-gpu]");
  await $("restore").click();
  await page.waitForFunction(()=>art.src===initialPhoto);
  await page.evaluate(async()=>{
    const data=new DataTransfer();
    const blob=await (await fetch(initialPhoto)).blob();
    data.items.add(new File([blob],"drop.jpg",{type:"image/jpeg"}));
    demo.dispatchEvent(new DragEvent("drop",{dataTransfer:data}));
  });
  await page.waitForFunction(()=>art.alt==="drop.jpg");
  if(gpu)await page.waitForSelector("[data-gpu]");
  await $("restore").click();
  await page.waitForFunction(()=>art.src===initialPhoto);
  await $("file").setInputFiles({name:"bad.jpg",mimeType:"image/jpeg",buffer:Buffer.from("no photo")});
  await $("message").waitFor();
  assert.match(await $("message").textContent(),/couldn’t/);
  assert(await page.evaluate(()=>art.src===initialPhoto));

  // A second control can use the same module outside the photo demo and keep
  // its own selection and style through a hidden-to-visible layout change.
  const second=await page.evaluate(()=>{
    const host=document.createElement("div");
    host.style.width="0px";
    document.body.append(host);
    const changes=[];
    const local=mountSegments(make,host,{
      items:[{name:"Day"},{name:"Week"}],label:"Interval",
      style:{...style,radius:9},paint(){},onChange:value=>changes.push(value)
    });
    const hidden=host.firstChild.hidden;
    host.style.width="240px";local.resize();
    host.querySelectorAll("button")[1].click();
    const stats=[hidden,local.frame.choice,local.frame.radius,changes,component.frame.choice];
    local.close();host.remove();
    return stats;
  });
  assert.deepEqual(second,[true,1,9,[1],0]);
  await page.emulateMedia({reducedMotion:"reduce"});
  await radio("Vivid").click();
  assert(await page.evaluate(()=>!component.frame.moving&&component.frame.cx===component.frame.width/2));
  await page.setViewportSize({width:330,height:560});
  await page.waitForSelector("[data-stack]");
  assert(await page.evaluate(()=>stage.getBoundingClientRect().left>=16));
  await close();
  console.log((gpu?"WebGPU":"Canvas")+" passed · pixels, pointer capture, outside release, keyboard, RTL, replay, tuner, local photos and reduced motion");
}

async function touch(browser){
  const {page,close}=await open(browser,false,{hasTouch:true,isMobile:true,viewport:{width:360,height:660}});
  const client=await page.context().newCDPSession(page);
  const rail=page.getByRole("radiogroup");
  const r=await rail.boundingBox(),y=r.y+r.height/2;
  const event=(type,x)=>client.send("Input.dispatchTouchEvent",{type,touchPoints:x?[{x:r.x+x,y}]:[]});
  await event("touchStart",r.width/6);
  await event("touchMove",r.width/2);
  await page.waitForFunction(()=>component.frame.preview===1);
  assert.deepEqual(await status(page),[0,1,true]);
  await event("touchCancel");
  assert.deepEqual(await status(page),[0,0,false]);
  await event("touchStart",r.width/6);
  await event("touchMove",r.width*5/6);
  await event("touchEnd");
  await settled(page);
  assert.deepEqual(await status(page),[2,2,false]);
  await page.getByRole("button",{name:"Both",exact:true}).tap();
  await page.getByRole("radio",{name:"Original"}).tap();
  await settled(page);
  assert.deepEqual(await status(page),[0,0,false]);
  await close();
  console.log("Touch passed · preview, interrupted drag, release and tap");
}

(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try {await desktop(browser,true);await desktop(browser,false);await touch(browser)}
  finally {await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
