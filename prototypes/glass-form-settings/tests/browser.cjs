// With Playwright and Chrome installed, run node tests/browser.cjs after build.py web.
const assert = require("node:assert/strict");
const {pathToFileURL} = require("node:url");
const {resolve} = require("node:path");
const {chromium} = require("playwright");
const out = resolve(__dirname,"../../../build/glass-form-settings");

async function exercise(browser, renderer, phone) {
  const width=phone ? 390 : 820, height=phone ? 710 : 610;
  const page=await browser.newPage({offline:true,viewport:{width,height},hasTouch:phone,deviceScaleFactor:1,
    colorScheme:phone?"dark":"light",reducedMotion:phone?"reduce":"no-preference"});
  page.setDefaultTimeout(8000);
  const errors=[];
  page.on("pageerror",e=>errors.push(e.message));
  page.on("request",r=>{ if (/^https?:/.test(r.url())) errors.push(r.url()) });
  const file = phone ? "Inline.html" : "Ledger.html";
  // Keep copy tests local to this page, including on file URLs.
  await page.addInitScript(()=>Object.defineProperty(navigator,"clipboard",{value:{
    writeText:async value=>{window.copiedStyle=value}
  }}));
  await page.goto(pathToFileURL(resolve(out,file)).href+(renderer==="Canvas"?"?renderer=canvas":""));
  await page.waitForSelector('.ledger[data-renderer="'+renderer+'"] .glint-photo');
  const input=id=>page.locator('[data-id="'+id+'"]');
  const settle=async()=>{
    await page.evaluate(()=>new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok()))));
    await page.waitForFunction(()=>!app.state.frame.panel.moving);
  };
  const press=async id=>{
    if (phone) await input(id).tap(); else await input(id).click();
    await settle();
  };
  const section=async id=>{
    if(await input(":nav").count())await press(":nav");
    await press(":section:"+id);
  };
  const type=async (id,text)=>{await input(id).fill(text);await settle()};
  const key=async k=>{await page.keyboard.press(k);await settle()};
  const snapshot=()=>page.evaluate(()=>app.snapshot());
  const value=async id=>(await snapshot()).draft.find(x=>x.id===id);
  const active=()=>page.evaluate(()=>document.activeElement.dataset.id);
  await settle();
  assert.equal(await input("tone").isChecked(),true);
  const first=await page.screenshot();
  await press("tone");
  assert.equal((await value("tone")).number,0);
  assert.equal(await input("tone").isChecked(),false);
  assert.notDeepEqual(await page.screenshot(),first);
  await press("appearance:1");
  assert.equal((await value("appearance")).number,1);
  assert.equal(await input("appearance:1").isChecked(),true);
  await key("ArrowLeft");
  assert.equal((await value("appearance")).number,0);
  await press("size:plus");
  assert.equal((await value("size")).number,17);
  await press(":apply");
  const saved=(await snapshot()).saved;
  assert.deepEqual(saved,(await snapshot()).draft);
  assert.equal((await snapshot()).revision,1);
  await press(":undo");
  assert.equal((await snapshot()).revision,2);
  assert.equal((await value("size")).number,16);
  // Losing capture rolls the preview back before a new pointer starts.
  const track=await input("brightness").boundingBox(), dragY=track.y+track.height*.8;
  await page.mouse.move(track.x+track.width*.72,dragY);
  await page.mouse.down(); await page.mouse.move(track.x+track.width*.38,dragY,{steps:5});
  await page.evaluate(()=>window.dispatchEvent(new Event("blur")));
  await page.mouse.up(); await settle();
  assert.equal((await snapshot()).changed,0);
  assert.equal((await value("brightness")).number,72);
  // One real pointer drag must produce one undoable edit.
  const b=await input("brightness").boundingBox(), y=b.y+b.height*.82;
  await page.mouse.move(b.x+b.width*.72,y);
  await page.mouse.down(); await page.mouse.move(b.x+b.width*.16,y,{steps:7});
  assert.equal((await snapshot()).changed,0);
  await page.mouse.up(); await settle();
  assert((await value("brightness")).number<25);
  await press(":reset"); assert.equal((await value("brightness")).number,72);
  await press(":undo"); assert((await value("brightness")).number<25);
  await key("Control+z"); assert.equal((await snapshot()).changed,0);
  await section("battery");
  await press("dimAt:plus"); await press("dimAt:plus");
  await type(":search","output volume");
  assert.equal(await input("volume").count(),1);
  await press(":apply");
  assert.equal((await snapshot()).revision,2);
  assert.equal(await active(),"dimAt:minus");
  assert.match(await input("dimAt:minus").getAttribute("aria-label"),/Dim before sleep/);
  await press("sleepAt:plus"); await key("Control+s");
  assert.equal((await snapshot()).revision,3);
  await section("profile");
  await type("name",""); await key("Enter");
  assert.equal(await input("name").getAttribute("aria-invalid"),"true");
  assert.equal(await active(),"name");
  assert.equal((await snapshot()).revision,3);
  await input("name").evaluate(el=>{
    el.dispatchEvent(new CompositionEvent("compositionstart",{bubbles:true}));
    el.value="す";el.dispatchEvent(new InputEvent("input",{bubbles:true,isComposing:true}));
  });
  await settle();
  assert.equal((await value("name")).text,"");
  await input("name").evaluate(el=>{
    el.value="鈴木";el.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true,data:el.value}));
  });
  await settle();
  assert.equal((await value("name")).text,"鈴木");
  assert.equal(await input("name").getAttribute("aria-invalid"),"false");
  await key("Enter");
  assert.equal((await snapshot()).revision,4);
  await key("Control+f");assert.equal(await active(),":search");
  await page.keyboard.type("font");await settle();
  assert.equal(await page.evaluate(()=>app.state.frame.results),2);
  await key("Enter");assert.equal(await active(),"size:minus");
  await key("ArrowRight");assert.equal((await value("size")).number,17);
  await key("Escape");assert.equal((await snapshot()).search,"");
  await type(":search","no such setting");await press(":show-all");
  assert.equal((await snapshot()).search,"");
  const before=await snapshot();
  await press(":style");
  await page.locator("#accent").fill("#feab33");
  await settle();
  assert.equal(await page.evaluate(()=>app.state.finish.style.accent),0xfeab33);
  await key("Escape");
  assert.equal(await page.evaluate(()=>app.state.finish.style.accent),0x6fe4ff);
  await press(":style");await page.locator("#reset").click();await page.locator("#copy").click();
  await settle();
  assert.equal(await page.evaluate(()=>window.copiedStyle===app.state.literal),true);
  assert.deepEqual(await snapshot(),before);
  // Activation through the DOM without any pointer event.
  await section("display");
  await input("tone").evaluate(el=>el.click()); await settle();
  assert.equal((await value("tone")).number,0);
  await page.evaluate(()=>app.update({rtl:true,opaque:true,reduced:true}));
  await settle();
  await press("appearance:1");
  assert.equal((await value("appearance")).number,1);
  await key("ArrowRight");
  assert.equal((await value("appearance")).number,0);
  assert.equal(await page.evaluate(()=>app.root.dataset.renderer),renderer);
  assert(await page.evaluate(async()=>{
    const last=app.state;
    await new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok())));
    return last===app.state;
  }),"the settled form should not keep requesting frames");
  await page.evaluate(()=>app.close());
  assert.equal(await page.locator(".ledger").count(),0);
  assert.deepEqual(errors,[]);
  await page.close();
  console.log(file,renderer,width,"passed");
}

async function embedded(browser) {
  const pg=await browser.newPage({offline:true});
  await pg.goto(pathToFileURL(resolve(out,"Ledger.html")).href+"?renderer=canvas");
  await pg.waitForSelector(".glint-photo");
  const result=await pg.evaluate(async()=>{
    app.close();
    const commits=[];
    const next=()=>new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok())));
    const model={title:"Output",sections:[{id:"video",title:"Video",rows:[
      {id:"resolution",kind:"segments",label:"Resolution",choices:["HD","4K"]},
      {id:"hdr",kind:"switch",label:"High dynamic range"}]}]};
    const mount=()=>{
      const host=document.createElement("div");
      host.style.cssText="position:relative; width:392px; height:560px";
      document.body.append(host);
      return mountLedger(host,{model,reduced:true,renderer:"canvas",onCommit:values=>commits.push(values)});
    };
    const a=mount(), b=mount();
    await next();
    a.root.querySelector('[data-id="resolution:1"]').click();
    await next();
    a.send("press",":apply");await next();
    const checks=[a,b].map(x=>[...x.root.querySelectorAll('[type="radio"]')].map(el=>el.checked));
    a.send("press",":undo");await next();
    a.replace({sections:[{id:"new",title:"Empty",rows:[{kind:"text",label:"Name",id:"hdr"}]}]});
    await next();
    const kind=a.root.querySelector('[data-id="hdr"]').type;
    a.close(); b.close();
    return {checks,kind,commits:commits.map(fields=>fields[0].number)};
  });
  assert.deepEqual(result,{checks:[[false,true],[true,false]],kind:"text",commits:[1,0]});
  await pg.close();
  console.log("Independent forms and persistence callbacks passed");
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try {
    for (const renderer of ["Canvas","WebGPU"]) for (const phone of [false,true])
      await exercise(browser,renderer,phone);
    await embedded(browser);
  } finally { await browser.close() }
})().catch(e=>{console.error(e);process.exitCode=1});
