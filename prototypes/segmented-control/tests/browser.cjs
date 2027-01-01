// Optional offline Chrome proof. Use a locally installed Playwright.
const assert=require("node:assert/strict");
const fs=require("node:fs");
const {chromium}=require("playwright");
const {pathToFileURL}=require("node:url");
const path=require("node:path");
const out=path.join(__dirname,"../../../build/segmented-control");
async function checkInk(page) {
  const pixels=await page.evaluate(()=>{
    // Copy in the same task as the draw, before a GPU surface is presented.
    const src=document.querySelector(".prism-ink");
    const canvas=document.createElement("canvas");
    canvas.width=src.width;canvas.height=src.height;
    const ctx=canvas.getContext("2d",{willReadFrequently:true});
    function mask(refraction) {
      control.update({style:{refraction}});
      ctx.clearRect(0,0,canvas.width,canvas.height);
      ctx.drawImage(src,0,0);
      return ctx.getImageData(0,0,canvas.width,canvas.height).data;
    }
    const a=mask(0),b=mask(.94),f=control.frame,l=f.lens;
    const ratio=canvas.width/parseFloat(src.style.width);
    if(ratio<2) throw new Error("Low-resolution glyph mask");
    let total=0,inside=0,outside=0;
    for(let i=3;i<a.length;i+=4) {
      if(a[i]>80) total++;
      if(Math.abs(a[i]-b[i])<12) continue;
      const x=((i>>2)%canvas.width+.5)/ratio;
      if(Math.abs(x-l.cx)>l.width/2+1) outside++;
      else inside++;
    }
    return {total,inside,outside};
  });
  assert(pixels.total>1000&&pixels.inside>120&&pixels.outside===0,JSON.stringify(pixels));
  console.log("Changed mask pixels",pixels.inside,"under lens,",pixels.outside,"elsewhere");
}

// Mount the distributable on a blank page, with no demo CSS, photo or toolbar.
async function component(browser) {
  const page=await browser.newPage({viewport:{width:640,height:384}});
  await page.context().setOffline(true);
  try {
    await page.setContent('<div id="first"></div><div id="second"></div>');
    await page.addStyleTag({path:path.join(out,"PrismClear.css")});
    await page.addStyleTag({content:"body>div { position:relative; height:140px }"});
    await page.evaluate(async source=>{
      const url=URL.createObjectURL(new Blob([source],{type:"text/javascript"}));
      const {mountPrism}=await import(url);
      URL.revokeObjectURL(url);
      const items=[{label:"All"},{label:"Later",disabled:true},{label:"Unread",count:123}];
      window.changes=[];
      for(const id of ["first","second"]) {
        window[id+"Picker"]=mountPrism(document.getElementById(id),{
          label:id,items,gpu:false,onChange(i){window.changes.push([id,i])}
        });
      }
    },fs.readFileSync(path.join(out,"PrismClear.mjs"),"utf8"));
    const first=page.locator("#first"),second=page.locator("#second");
    const choice=first.getByRole("radio",{name:"Unread, 123"});
    await choice.click();
    assert(await choice.isChecked());
    assert(await second.getByRole("radio",{name:"All"}).isChecked());
    await page.evaluate(()=>firstPicker.update({items:[{label:"Locked",disabled:true}]}));
    assert.equal(await first.locator('[aria-checked="true"]').count(),0);
    assert(await first.locator(".prism-lens").isHidden());
    await page.evaluate(()=>{ firstPicker.close();firstPicker.close();secondPicker.replay() });
    await second.getByRole("radio",{name:"Unread, 123"}).click();
    assert.deepEqual(await page.evaluate(()=>window.changes),[["first",2],["second",2]]);
    await page.evaluate(()=>{secondPicker.update({items:[]});secondPicker.close()});
    assert.equal(await page.locator('[role="radiogroup"]').count(),0);
    console.log("Standalone module passed with two independent mounts");
  } finally { await page.close() }
}

async function test(browser,name,gpu) {
  const url=pathToFileURL(path.join(out,name));
  if(!gpu) url.searchParams.set("renderer","canvas");
  const page=await browser.newPage({viewport:{width:920,height:680},
    deviceScaleFactor:name==="Inline.html"?1:2,hasTouch:true});
  await page.context().setOffline(true);
  const errors=[];
  page.on("pageerror",e=>errors.push(e.message));
  page.on("console",e=>{if(e.type()==="error") errors.push(e.text())});
  page.setDefaultTimeout(6000);
  try {
    await page.goto(url.href);
    await page.waitForFunction(want=>!!document.querySelector("#demo[data-gpu]")===want,gpu);
    const rail=page.getByRole("radiogroup",{name:"Photo treatment"});
    const nodes=rail.getByRole("radio");
    const label=i=>nodes.nth(i);
    const checked=i=>page.waitForFunction(i=>document.querySelectorAll('[role="radio"]')[i].ariaChecked==="true",i);
    const point=async i=>{
      const r=await label(i).boundingBox();
      assert(r.width>=44 && r.height>=44);
      return [r.x+r.width/2,r.y+r.height/2];
    };
    await checked(1);
    assert.equal(await nodes.count(),3);
    assert.equal(await label(1).getAttribute("aria-label"),"Edits, 2");
    assert.equal(await rail.locator("canvas").count(),3);
    await checkInk(page);
    const a=await point(0),b=await point(1),c=await point(2);
    await page.mouse.move(...b);await page.mouse.down();await page.mouse.move(...c,{steps:5});
    await checked(1);
    assert.equal(await page.locator("#art").getAttribute("data-grade"),"2");
    await page.keyboard.press("Escape");await page.mouse.up();await checked(1);
    assert.equal(await page.locator("#art").getAttribute("data-grade"),"1");
    await page.mouse.move(...b);await page.mouse.down();await page.mouse.move(...a,{steps:6});await page.mouse.up();
    await checked(0);
    await page.touchscreen.tap(...c);await checked(2);
    await label(2).focus();
    for(const [key,i] of [["Home",0],["ArrowRight",1],["End",2],["ArrowDown",0],["ArrowUp",2]]) {
      await page.keyboard.press(key);await checked(i);assert(await label(i).evaluate(e=>e===document.activeElement));
    }
    await page.locator("#tune").click();
    await page.locator("#disabled").check();
    assert.equal(await label(1).getAttribute("aria-disabled"),"true");
    await page.locator("#badge").uncheck();
    assert.equal(await label(1).getAttribute("aria-label"),"Edits");
    await page.locator("#tint").fill("0.37");
    assert.match(await page.locator("#code").inputValue(),/tint: 0.37/);
    await page.keyboard.press("Escape");
    await label(0).focus();await page.keyboard.press("Home");await checked(0);
    await page.keyboard.press("ArrowRight");await checked(2);
    await page.mouse.click(...b);await checked(2);
    await page.mouse.move(...c);await page.mouse.down();await page.mouse.move(...b,{steps:3});await page.mouse.up();
    await checked(2);
    await page.mouse.move(...c);await page.mouse.down();await page.mouse.move(...a,{steps:4});await page.mouse.up();
    await checked(0);
    await page.setViewportSize({width:390,height:720});
    for(const mode of [1,2,3,1]) {
      await page.keyboard.press(String(mode));
      const r=await rail.boundingBox();
      assert(r.x>=0 && r.x+r.width<390);
      assert.equal(await rail.locator('[tabindex="0"]').count(),1);
      for(let i=0;i<3;i++) await point(i);
    }
    await page.emulateMedia({reducedMotion:"reduce",contrast:"more",colorScheme:"dark"});
    await page.locator("#stage").evaluate(e=>{e.dir="rtl";window.dispatchEvent(new Event("resize"))});
    assert((await point(0))[0]>(await point(2))[0]);
    await page.touchscreen.tap(...await point(2));await checked(2);
    await page.locator("#tune").click();await page.locator("#reset").click();await page.keyboard.press("Escape");
    await label(2).focus();await page.keyboard.press("ArrowRight");await checked(1);
    await page.touchscreen.tap(...await point(0));await checked(0);
    await page.locator("#file").setInputFiles(path.join(__dirname,"../../composer/Headlands.jpg"));
    await page.locator("#restore").click();
    await page.waitForFunction(want=>!!document.querySelector("#demo[data-gpu]")===want,gpu);
    assert.deepEqual(errors,[]);
    console.log(name,gpu?"WebGPU":"Canvas","passed");
  } finally { await page.close() }
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try {
    await component(browser);
    for(const name of ["Segments.html","Inline.html"])
      for(const gpu of [false,true]) await test(browser,name,gpu);
  } finally { await browser.close() }
})().catch(error=>{console.error(error);process.exitCode=1});
