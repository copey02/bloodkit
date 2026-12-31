// Optional offline regression pass. Run after build.py web with Playwright and Google Chrome installed.
const assert=require("node:assert/strict");
const {chromium}=require("playwright");
const {pathToFileURL}=require("node:url");
const {resolve}=require("node:path");
const root=resolve(__dirname,"../../../build/command");

async function exercise(browser, gpu) {
  const context=await browser.newContext({viewport:{width:788,height:664},colorScheme:gpu?"light":"dark",offline:true});
  if (!gpu)await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const page=await context.newPage(), errors=[];
  page.setDefaultTimeout(4500);
  page.on("pageerror",e=>errors.push(e.message));
  page.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  page.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  const $=name=>page.locator("#"+name);
  const panel=$("cmd-panel"),input=$("cmd-input"),text=$("text");
  const open=()=>panel.waitFor(), hidden=()=>panel.waitFor({state:"hidden"});
  const row=id=>panel.locator('[data-id="'+id+'"]');
  const active=()=>panel.locator("[data-lit]").getAttribute("data-id");
  const pick=async name=>{await page.getByRole("button",{name,exact:true}).click();await open()};
  const key=key=>page.keyboard.press(key);
  const shot=async name=>{
    await page.waitForFunction(()=>!document.getAnimations().some(a=>a.playState==="running"));
    if(gpu)await page.screenshot({path:resolve(root,"Chrome"+name+".png")});
  };
  await page.goto(pathToFileURL(resolve(root,gpu?"CommandMenu.html":"Inline.html")).href);
  await open();
  if(gpu)await page.waitForSelector("[data-gpu] #cmd-panel[data-texture]");
  assert.equal(await active(),"opus");
  await shot("Models");
  const header=await input.boundingBox();
  await input.fill("openai");
  assert.deepEqual(await input.boundingBox(),header);
  assert.equal(await page.getByRole("option").count(),2);
  await key("ArrowDown");
  assert.equal(await active(),"mini");
  await key("Enter");
  await hidden();assert.equal(await $("agent").textContent(),"GPT-6.3 mini");
  assert.equal(await $("agent").evaluate(el=>el===document.activeElement),true);
  assert.equal(await $("agent").locator("svg.cm-iris").count(),1);
  await $("agent").click();await open();
  assert.equal(await active(),"mini");
  await input.fill("no such model");
  await $("cmd-empty").waitFor();
  await key("Enter");assert.ok(await panel.isVisible());
  await $("cmd-clear").click();
  assert.equal(await active(),"mini");
  await key("Escape");await hidden();
  await text.fill("A quiet coastline");
  await key("Control+k");await open();
  assert.equal(await input.evaluate(el=>el===document.activeElement),true);
  await shot("Palette");
  await input.fill("switch");
  await key("Enter");assert.equal(await input.inputValue(),"");
  await key("Escape");assert.equal(await input.inputValue(),"switch");
  await key("Enter");await $("cmd-dismiss").click();
  assert.equal(await input.inputValue(),"switch");assert.equal(await active(),"pick");
  await input.fill("claude");
  await key("ArrowDown");await key("Enter");await hidden();
  assert.equal(await $("agent").textContent(),"Sonnet 5.6");
  assert.equal(await text.inputValue(),"A quiet coastline");
  assert.ok(await text.evaluate(el=>el===document.activeElement));
  await $("effort").click();await open();
  await key("Home");await key("Enter");await hidden();
  assert.equal(await $("effort").textContent(),"Low");
  await pick("Context");await shot("Context");
  await row("insert").click();
  assert.ok(await $("cmd-back").isVisible());
  await row("colors").click();await hidden();
  assert.match(await text.inputValue(),/A quiet coastline\nPick five colors/);
  await page.locator("#attachments .file").waitFor();
  await $("queue").click();
  await $("top").waitFor();
  await page.mouse.click(750,180,{button:"right"});
  await open();
  const at=await panel.boundingBox();
  assert.ok(at.x+at.width<750);
  await row("attach").click();await hidden();
  await page.locator("#attachments .file").click();
  await $("viewer").locator("img").evaluate(img=>img.decode());
  await key("Escape");
  await pick("Palette");await input.fill("edit queued");await key("Enter");await hidden();
  assert.match(await text.inputValue(),/Pick five colors/);
  await pick("Models");
  await $("night").click();
  await $("settings").click();
  await $("cmd-row").fill("47");
  assert.equal((await row("opus").boundingBox()).height,47);
  await $("cmd-reset").click();assert.equal((await row("opus").boundingBox()).height,37);
  await $("settings").click();
  await key("Escape");await hidden();
  // The initial press opens the menu. Dragging to a different row commits on release.
  const trigger=await $("agent").boundingBox();
  await page.mouse.move(trigger.x+18,trigger.y+15);
  await page.mouse.down();await open();
  const target=await row("gemini").boundingBox();
  await page.mouse.move(target.x+30,target.y+16,{steps:8});await page.mouse.up();
  await hidden();assert.equal(await $("agent").textContent(),"Gemini 3.1 Pro");
  await page.mouse.click(558,162,{button:"right"});await open();
  await key("i");await key("ArrowRight");
  await row("describe").waitFor();
  await key("ArrowLeft");await row("pick").waitFor();
  await key("Escape");await hidden();
  await pick("Palette");
  await input.fill("swatch");await key("Enter");await hidden();
  await key("Control+k");
  await input.fill("show conversation");await key("Enter");await hidden();
  await $("chat").waitFor();
  await $("agent").click();await open();
  assert.equal(await panel.getAttribute("data-texture"),null);
  await key("Escape");await hidden();
  assert.deepEqual(errors,[]);
  console.log("Desktop passed selection, nested search, draft state, keyboard, context click, drag and tuning on "+(gpu?"WebGPU":"browser glass"));
  await context.close();
}

async function oneContext(browser) {
  const page=await browser.newPage({viewport:{width:800,height:700},offline:true});
  await page.addInitScript(()=>{
    const get=HTMLCanvasElement.prototype.getContext;
    HTMLCanvasElement.prototype.getContext=function(kind,...args) {
      if(kind==="webgpu"&&this.id==="cmd-glass")return null;
      return get.call(this,kind,...args);
    };
  });
  await page.goto(pathToFileURL(resolve(root,"CommandMenu.html")).href);
  const panel=page.locator("#cmd-panel");
  await page.waitForSelector("[data-gpu] #cmd-panel:visible",{timeout:8000});
  assert.equal(await panel.getAttribute("data-texture"),null);
  assert.match(await panel.evaluate(el=>getComputedStyle(el).backdropFilter),/blur/);
  await page.close();
  console.log("A single available WebGPU context leaves the menu readable on browser glass.");
}

async function mobile(browser) {
  const page=await browser.newPage({viewport:{width:390,height:750},isMobile:true,hasTouch:true,colorScheme:"dark",reducedMotion:"reduce"});
  page.setDefaultTimeout(4900);
  const errors=[];
  page.on("pageerror",e=>errors.push(e.message));
  const $=id=>page.locator("#"+id);
  await page.goto(pathToFileURL(resolve(root,"CommandMenu.html")).href+"?v=2");
  await page.waitForSelector("[data-sheet]");
  assert.equal(await $("cmd-panel").getAttribute("data-kind"),"palette");
  assert.ok(await $("cmd-input").evaluate(el=>el!==document.activeElement));
  await page.screenshot({path:resolve(root,"ChromeTouch.png")});
  await $("cmd-input").tap();
  await $("cmd-input").fill("color");
  await page.locator('[data-id="colors"]').tap();
  assert.match(await $("text").inputValue(),/hex values/);
  await page.touchscreen.tap(300,160);
  await $("agent").tap();
  await $("cmd-panel").waitFor();
  assert.ok(await $("cmd-input").evaluate(el=>el!==document.activeElement));
  for(const [width,height] of [[320,514],[740,348],[390,750]]) {
    await page.setViewportSize({width,height});
    await page.waitForFunction(()=>{
      const r=document.getElementById("cmd-panel").getBoundingClientRect();
      return Math.abs(r.width-innerWidth+20)<.25 && Math.abs(r.bottom-innerHeight+10)<.25;
    });
    const r=await $("cmd-panel").boundingBox();
    assert.ok(r.x>=0&&r.y>=0&&r.x+r.width<=width+.1&&r.y+r.height<=height+.1);
  }
  await $("cmd-dismiss").tap();
  const session=await page.context().newCDPSession(page);
  await session.send("Input.dispatchTouchEvent",{type:"touchStart",touchPoints:[{x:182,y:230}]});
  await page.waitForSelector('#cmd-panel[data-kind="context"]:visible');
  await session.send("Input.dispatchTouchEvent",{type:"touchEnd",touchPoints:[]});
  await page.locator('[data-id="insert"]').tap();
  await page.locator('[data-id="crop"]').tap();
  assert.match(await $("text").inputValue(),/album cover/);
  assert.equal(await page.locator("#attachments .file").count(),1);
  await page.setViewportSize({width:740,height:450});
  await $("effort").tap();
  await $("cmd-label").waitFor();
  assert.equal(await $("cmd-label").textContent(),"Reasoning effort");
  await $("cmd-dismiss").tap();await $("cmd-panel").waitFor({state:"hidden"});
  assert.deepEqual(errors,[]);
  console.log("Touch passed quiet keyboard, reduced motion, sheet bounds, long press and prompt insertion.");
  await page.close();
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{await exercise(browser,true);await exercise(browser,false);await oneContext(browser);await mobile(browser)}
  finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
