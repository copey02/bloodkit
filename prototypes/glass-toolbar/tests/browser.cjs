// Run after build.py web, with Playwright and Google Chrome installed.
const assert=require("node:assert/strict");
const {chromium}=require("playwright");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/glass-toolbar");
const url=file=>pathToFileURL(resolve(out,file)).href;

async function exercise(browser,renderer,phone){
  const width=phone?390:1030,height=phone?710:610,file=phone?"Inline.html":"Mariner.html";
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
  await page.waitForSelector('.mariner[data-renderer="'+renderer+'"] .glint-photo');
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

  assert.equal((await snapshot()).mode,3);
  assert.equal(await page.getByRole("radio",{checked:true}).getAttribute("aria-label"),"Gallery");
  assert.equal(await page.locator(".mariner-photos img").count(),7);
  const webgpu=await page.evaluate(()=>[...document.querySelectorAll(".glint-glass")].every(c=>!!c.getContext("webgpu")));
  assert.equal(webgpu,renderer==="WebGPU");
  await page.evaluate(()=>Promise.all([...app.root.querySelectorAll("img")].map(el=>el.decode())));
  if(!phone){
    // The sidebar must respond to tint without grading the adjacent photograph.
    const clip=await page.locator(".mariner-photos img").first().boundingBox();
    const root=await page.locator(".mariner").boundingBox();
    // GPU submission and final composition can follow the last animation
    // frame. Require two identical captures at each setting independently.
    const stable=async clip=>{
      let last=await page.screenshot({clip});
      for(let i=0;i<5;i++){
        const next=await page.screenshot({clip});
        if(next.equals(last))return next;
        last=next;
      }
      assert.fail(renderer+" did not settle");
    };
    const sample=async tint=>{
      await page.evaluate(t=>app.configure({tint:t}),tint);
      await settle();
      const side={x:root.x+12,y:root.y+303,width:190,height:78};
      return [await stable(clip),await stable(side)];
    };
    const [photo,side]=await sample(0);
    for(const t of [1,.5]){
      const [next,glass]=await sample(t);
      assert(next.equals(photo),"tint changed photo pixels");
      assert(!glass.equals(side),"tint did not change the sidebar");
    }
  }
  const first=await page.screenshot();
  await press("photo-1");assert.equal((await snapshot()).photo,1);
  assert.notDeepEqual(first,await page.screenshot());
  await press("favorite");assert.equal((await snapshot()).favorites,8);
  await press("next");assert.equal((await snapshot()).photo,2);
  await press("previous");assert.equal((await snapshot()).photo,1);
  await press("fit");assert.equal(await page.locator(".mariner-photos img").first().evaluate(el=>el.style.objectFit),"contain");
  await press(":view:0");assert.equal((await snapshot()).mode,0);
  await press("photo-3");assert.equal((await snapshot()).mode,3);
  await press(":view:1");assert.equal((await snapshot()).mode,1);
  await key("Meta+3");assert.equal((await snapshot()).mode,2);
  await key("Meta+4");assert.equal((await snapshot()).mode,3);
  if(phone){
    await press(":toggle");
    assert.equal(await target("fit").count(),0);
    await page.touchscreen.tap(365,215);await settle();
    assert.equal((await snapshot()).sidebar,false);
    await press(":toggle");
  }
  await press(":nav:favorites");
  assert.equal((await snapshot()).section,"favorites");
  assert.equal(await page.locator(".mariner-photos img").count(),1);
  await key("Meta+[");assert.equal((await snapshot()).section,"library");
  await key("Meta+]");assert.equal((await snapshot()).section,"favorites");
  await key("Meta+[");
  await key("Meta+f");assert.equal(await focus(),":search");
  const search=page.getByRole("searchbox");
  await search.fill("Italy");await settle();
  assert.equal(await page.evaluate(()=>app.state.results),3);
  const result=await page.evaluate(async()=>{
    const el=document.activeElement;
    el.dispatchEvent(new CompositionEvent("compositionstart",{bubbles:true}));
    el.value="山";
    el.dispatchEvent(new InputEvent("input",{bubbles:true,isComposing:true}));
    await new Promise(requestAnimationFrame);
    const before=app.snapshot().search;
    el.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true}));
    return [before,app.snapshot().search];
  });
  assert.deepEqual(result,["Italy","山"]);await settle();
  assert.equal(await page.locator(".mariner-photos img").count(),0);
  await press(":clear");assert.equal((await snapshot()).search,"");
  assert.equal(await focus(),":search");
  await key("Escape");
  if(phone)await press(":toggle");
  const tint=target(":tint");
  assert.equal(await tint.getAttribute("aria-valuetext"),"Regular");
  await tint.focus();await key("End");
  assert.equal((await snapshot()).style.tint,1);
  await key("ArrowLeft");assert.equal((await snapshot()).style.tint,.99);
  const [x,y]=await center(":tint");
  await page.mouse.move(x,y);await page.mouse.down();await page.mouse.move(x-35,y);
  await page.evaluate(()=>new Promise(requestAnimationFrame));
  assert((await page.evaluate(()=>app.state.style.tint))<.5);
  await key("Escape");await page.mouse.up();await settle();
  assert.equal((await snapshot()).style.tint,.99);
  await page.mouse.click(x,y);await settle();assert.equal((await snapshot()).style.tint,.5);
  await press(":style");assert.equal(await page.locator("#glass").isVisible(),true);
  await page.selectOption("#theme","Dark");
  await page.locator("#sidebar").fill("258");await settle();
  assert.equal((await snapshot()).style.sidebar,258);
  if(phone)await page.locator("#cancel").tap();else await page.keyboard.press("Escape");
  await page.waitForSelector("#glass",{state:"hidden"});await settle();
  assert.equal((await snapshot()).style.sidebar,220);
  await press(":style");
  await page.locator("#tint").fill("0.8");await settle();
  await page.locator("#copy").click();
  await page.waitForFunction(()=>window.copied?.includes("tint: 0.800"));
  await key("Meta+Alt+s");assert.equal((await snapshot()).sidebar,false);
  await key("Meta+Alt+s");assert.equal((await snapshot()).sidebar,true);
  if(!phone){
    const from=await center(":view:3"),to=await center(":view:0");
    await page.mouse.move(...from);await page.mouse.down();await page.mouse.move(...to,{steps:5});await page.mouse.up();await settle();
    assert.equal((await snapshot()).mode,0);
    await page.locator("#zoom").click();await settle();
    await page.locator("#minimize").click();
    await page.locator("#restore").click();await settle();
    assert.equal((await snapshot()).mode,0);
    await page.setViewportSize({width:375,height:625});await settle();
    assert.equal((await snapshot()).sidebar,false);
  }
  assert.deepEqual(errors,[]);
  await page.close();
  console.log(renderer,phone?"phone":"desktop","passed");
}

async function embedded(browser){
  const page=await browser.newPage({offline:true,viewport:{width:1100,height:820}});
  await page.addStyleTag({path:resolve(out,"Mariner.css")});
  const result=await page.evaluate(async source=>{
    const src=URL.createObjectURL(new Blob([source],{type:"text/javascript"}));
    const {mountMariner}=await import(src);
    URL.revokeObjectURL(src);
    const model={title:"Notes",destinations:[{id:"all",label:"All notes"},{id:"work",label:"Work"}]};
    const changes=[];
    const add=()=>{
      const host=document.createElement("div");
      Object.assign(host.style,{width:"840px",height:"500px",position:"relative"});
      document.body.append(host);
      const bar=mountMariner(host,{model,rtl:true,renderer:"canvas",onChange:s=>changes.push(s.section)});
      bar.content.textContent="A note";
      return bar;
    };
    const a=add(),b=add();
    const next=()=>new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok())));
    await next();
    const width=a.content.clientWidth;
    if(a.state.finish.cell.opaque)throw new Error("Missing wallpaper enabled high contrast");
    a.update({contrast:true});await next();
    if(!a.state.finish.cell.opaque)throw new Error("High contrast lost its solid material");
    a.update({contrast:false});await next();
    a.send("hover","",-1,-1);
    b.send("hover","",-1,-1);
    a.root.querySelector('[data-id=":nav:work"]').click();await next();
    const ids=[a.snapshot().section,b.snapshot().section];
    const result={width,ids,changes,rtl:a.content.offsetLeft===0};
    a.auxiliary.textContent="Selected note";
    if(!a.auxiliary.hidden)throw new Error("unexpected detail");
    a.update({hinge:{x:0,y:210,w:840,h:10}});await next();
    result.detail=[a.auxiliary.clientWidth,a.auxiliary.clientHeight,a.content.offsetTop];
    a.update({hinge:null});await next();
    a.root.querySelector('[data-id=":toggle"]').focus();await next();
    result.ring=a.state.frame.panel.ink.some(t=>t.kind==="focus");
    a.replace({...model,title:"Files"});await next();
    a.send("hover","",-1,-1);
    result.field=a.root.querySelector('input[type=search]').getAttribute("aria-label");
    a.close();b.close();a.close();
    result.removed=!document.querySelector(".mariner");
    return result;
  },readFileSync(resolve(out,"Mariner.mjs"),"utf8"));
  assert.deepEqual(result,{width:620,ids:["work","all"],changes:["work"],rtl:true,detail:[840,210,272],ring:true,field:"Search Files",removed:true});
  await page.close();
  console.log("RTL, independent mounts, custom content, replacement and disposal passed");
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const renderer of ["Canvas","WebGPU"])for(const phone of [false,true])await exercise(browser,renderer,phone);
    await embedded(browser);
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
