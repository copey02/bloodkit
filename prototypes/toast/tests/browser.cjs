// Optional offline integration suite. Requires Playwright and installed Chrome.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const pageURL=name=>pathToFileURL(resolve(__dirname,"../../../build/toast",name+".html")).href;

async function open(browser,gpu,options={},query=""){
  const context=await browser.newContext({offline:true,viewport:{width:728,height:532},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const page=await context.newPage(), errors=[];
  page.setDefaultTimeout(5000);
  page.on("pageerror",e=>errors.push(e.message));
  page.on("console",m=>{if (m.type()==="error") errors.push(m.text())});
  page.on("request",r=>{if (/^https?:/.test(r.url())) errors.push(r.url())});
  await page.goto(pageURL(gpu?"Toast":"Inline")+query);
  await page.waitForFunction(()=>control.frame?.cards.at(-1)?.interactive&&!control.frame.moving);
  if (gpu) await page.waitForSelector("[data-gpu] canvas");
  return {page,async close(){await context.close(); assert.deepEqual(errors,[])}};
}
const frame=page=>page.evaluate(()=>control.frame);
const idle=page=>page.waitForFunction(()=>!control.frame.held&&!control.frame.moving);
const wait=async(page,title)=>page.waitForFunction(s=>control.frame.cards.some(c=>c.interactive && c.mix===1 && c.title===s),title);
const near=(n,v)=>assert.ok(Math.abs(n-v)<.1,n+" != "+v);
async function desktop(browser,gpu){
  const {page:p,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:gpu?2:1});
  const press=k=>p.keyboard.press(k), mouse=p.mouse, action=p.locator(".action:visible").last();
  const $=id=>p.locator("#"+id);
  const saved=(await frame(p)).cards.at(-1);
  assert.ok(saved.w>220 && saved.action==="Undo" && saved.radius===saved.h/2);
  assert.equal(await $("live").textContent(),"Saved to Library");
  await action.click();
  await wait(p,"Save undone"); assert.equal((await frame(p)).saved,false);
  await press("3");
  await wait(p,"Sending photo…");
  const loading=(await frame(p)).cards.at(-1);
  await wait(p,"Send failed");
  assert.equal((await frame(p)).cards.at(-1).id,loading.id);
  await action.click();
  await wait(p,"Sending photo…"); await wait(p,"Photo sent");
  assert.equal((await frame(p)).cards.at(-1).id,loading.id);
  await mouse.move(32,164);
  await p.waitForFunction(()=>control.frame.next>0 && !control.frame.moving);
  await p.waitForTimeout(650);
  const exit=await p.evaluate(()=>new Promise(resolve=>{
    document.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape"}));
    requestAnimationFrame(()=>resolve(control.frame.cards.at(-1)));
  }));
  assert.ok(exit?.closing && exit.opacity>0, "idle time must not swallow the exit");
  await p.waitForFunction(()=>control.frame.cards.length===0);
  await press("4");
  await p.waitForFunction(()=>control.frame.count===3 && !control.frame.moving);
  const front=(await frame(p)).cards.at(-1);
  await p.waitForTimeout(650);
  await mouse.move(front.x,front.y);
  await p.waitForFunction(()=>control.frame.expanded&&!control.frame.moving);
  assert.ok((await frame(p)).cards.every(c=>c.interactive));
  assert.ok((await frame(p)).cards.at(-1).progress>front.progress+.1, "charge idle time before pausing");
  for (const y of [front.y-30,front.y-60,front.y-90,front.y-120]) {
    await mouse.move(front.x,y);
    assert.ok((await frame(p)).expanded);
  }
  await mouse.move(30,180);
  await p.waitForFunction(()=>!control.frame.expanded&&!control.frame.moving);
  await press("1");
  await p.waitForFunction(id=>control.frame.cards.at(-1)?.id!==id && control.frame.count===1 && !control.frame.moving,front.id);
  await wait(p,"Saved to Library");
  await mouse.move(saved.x,saved.y); await mouse.down();
  await mouse.move(saved.x+32,saved.y+4);
  await p.waitForFunction(()=>control.frame.held && control.frame.cards.at(-1).br>0);
  near((await frame(p)).cards.at(-1).x,saved.x+32);
  await p.waitForTimeout(130);
  await mouse.up(); await idle(p);
  near((await frame(p)).cards.at(-1).x,saved.x);
  await mouse.down(); await mouse.move(saved.x+133,saved.y); await mouse.up();
  await p.waitForFunction(()=>control.frame.cards.length===0);
  await $("tune").click(); await wait(p,"Saved to Library");
  await $("shape").selectOption({index:1});
  for (let i=0;i<6;i++) {
    await $("origin"+i).check();
    await p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>done())));
    await p.waitForFunction(i=>style.origin===i && control.frame.cards.at(-1)?.interactive && !control.frame.moving &&
      (control.frame.cards.at(-1).y<200)===(i<3),i);
    const c=(await frame(p)).cards.at(-1), box=await $("notices").boundingBox();
    near(c.radius,c.h*.3);
    near(c.x,[24+c.w/2,box.width/2,box.width-24-c.w/2][i%3]);
    assert.ok(c.x+c.w/2<(await $("panel").boundingBox()).x);
  }
  await $("accent").fill("#ffffff");
  assert.equal(await $("notices").evaluate(el=>el.style.getPropertyValue("--check")),"black");
  await $("accent").fill("#101020");
  assert.equal(await $("notices").evaluate(el=>el.style.getPropertyValue("--check")),"white");
  await $("liquid").fill(".35"); await $("blur").fill("7.5");
  assert.match(await $("code").inputValue(),/origin: .BottomTrailing, shape: .Rounded/);
  assert.match(await $("code").inputValue(),/liquid: 0.35/);
  await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{value:undefined}));
  await $("copy").click(); await $("code").waitFor({state:"visible"});
  assert.ok(await $("code").evaluate(el=>el.selectionEnd===el.value.length && el.selectionStart===0));
  await $("reset").click(); await $("tune").click(); await idle(p);
  await $("dark").click();
  assert.equal(await $("dark").getAttribute("aria-pressed"),gpu?"true":"false");
  await $("file").setInputFiles(resolve(__dirname,"../../composer/Headlands.jpg"));
  await $("restore").waitFor({state:"visible"});
  await $("restore").click(); await $("restore").waitFor({state:"hidden"});
  if (gpu) await p.waitForSelector("[data-gpu] canvas");
  await p.locator(".dismiss:visible").last().focus();
  await p.waitForFunction(()=>control.frame.paused);
  await press("Enter"); await p.waitForFunction(()=>!control.frame.cards.length);
  await press("r"); await wait(p,"Saved to Library"); await idle(p);
  assert.equal(await p.locator(".toast .label .current").last().evaluate(el=>el.scrollWidth<=el.clientWidth),true);
  await close();
  console.log((gpu?"WebGPU":"Canvas")+" desktop, gestures, stack, retry, style copy and photo replacement passed");
}

async function phone(browser){
  const {page:p,close}=await open(browser,false,{viewport:{width:320,height:532},reducedMotion:"reduce",isMobile:true,hasTouch:true},"?v=4");
  await p.waitForFunction(()=>control.frame.count===3);
  assert.equal((await frame(p)).moving,false);
  await p.locator(".toast[data-ready] .label").tap();
  await p.waitForFunction(()=>control.frame.cards.every(c=>c.interactive));
  await p.locator(".toast .action:visible").tap();
  await wait(p,"Save undone");
  await p.locator("#tune").tap();
  await p.locator("#origin0").tap();
  await p.locator("#stack").selectOption({index:2});
  await p.waitForFunction(()=>control.frame.count===1&&control.frame.cards.at(-1).title==="Saved to Library");
  const f=await frame(p);
  assert.ok(f.cards[0].y<60 && f.cards[0].br===0 && !f.moving);
  assert.equal(await p.evaluate(()=>document.documentElement.scrollWidth),320);
  await p.locator("#tune").tap();
  await p.locator(".toast .dismiss").tap();
  await p.waitForFunction(()=>control.frame.count===0);
  await close();
  console.log("Narrow touch layout, reduced motion, replace and direct dismissal passed");
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try { await Promise.all([desktop(browser,false),desktop(browser,true),phone(browser)]) }
  finally { await browser.close() }
})().catch(e=>{ console.error(e); process.exitCode=1 });
