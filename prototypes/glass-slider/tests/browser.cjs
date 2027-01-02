// Optional offline integration tests with Playwright and installed Chrome.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const pageURL=name=>pathToFileURL(resolve(__dirname,"../../../build/glass-slider",name+".html")).href;

async function open(browser,gpu,options={},query=""){
  const context=await browser.newContext({offline:true,viewport:{width:728,height:532},...options});
  if(!gpu)await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const page=await context.newPage(),errors=[];
  page.setDefaultTimeout(5500);
  page.on("pageerror",e=>errors.push(e.message));
  page.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  page.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await page.goto(pageURL(gpu?"Slider":"Inline")+query);
  await page.waitForFunction(()=>art.complete&&art.naturalWidth>0&&histogram&&rows[0].control.frame.travel>0);
  if(gpu)await page.waitForSelector("[data-gpu] canvas");
  return {page,async close(){await context.close();assert.deepEqual(errors,[])}};
}
const frame=page=>page.evaluate(()=>rows[0].control.frame);
const idle=page=>page.waitForFunction(()=>rows.every(r=>!r.control.frame.held&&!r.control.frame.moving));
const near=(x,y,err=.02)=>assert(Math.abs(x-y)<err,x+" differs from "+y);
async function geometry(page){
  const rect=await page.locator(".glass-slider").first().boundingBox();
  const f=await frame(page);
  return {x:r=>rect.x+f.inset+r*f.travel,y:rect.y+rect.height/2,rect};
}

// Chrome can round a channel differently when it recomposites the SVG filter.
async function pixelDelta(page,a,b){
  return page.evaluate(async frames=>{
    const [first,second]=await Promise.all(frames.map(async base64=>{
      const image=new Image();image.src="data:image/png;base64,"+base64;await image.decode();
      const c=document.createElement("canvas"),g=c.getContext("2d");
      c.width=image.width;c.height=image.height;g.drawImage(image,0,0);
      return g.getImageData(0,0,c.width,c.height).data;
    }));
    return first.reduce((max,n,i)=>Math.max(max,Math.abs(n-second[i])),0);
  },[a.toString("base64"),b.toString("base64")]);
}

async function desktop(browser,gpu){
  const {page,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:gpu?2:1});
  const $=id=>page.locator("#"+id),mouse=page.mouse,key=k=>page.keyboard.press(k);
  const variant=name=>page.getByRole("button",{name,exact:true}).click();
  const control=name=>page.getByRole("slider",{name,exact:true});
  const {x,y}=await geometry(page);
  const photo=()=>page.screenshot({clip:{x:260,y:110,width:148,height:126}});
  const before=await photo();
  await mouse.move(x(.5),y);await mouse.down();
  await mouse.move(x(.75),y,{steps:6});
  let f=await frame(page);
  assert(f.held&&f.dragging&&f.savedLow===0);
  near(f.low,1);
  assert(await pixelDelta(page,before,await photo())>30,"drag changes actual image pixels");
  await key("Escape");await mouse.up();
  assert(await pixelDelta(page,before,await photo())<=2,"cancel restores image");
  assert.equal((await frame(page)).low,0);
  for(const stop of ["blur","cancel","resize"]){
    await mouse.move(x(.5),y);await mouse.down();await mouse.move(x(.1),y);
    if(stop==="cancel")await page.locator(".glass-slider").first().dispatchEvent("pointercancel",{pointerId:1,isPrimary:true,pointerType:"mouse"});
    else await page.evaluate(type=>dispatchEvent(new Event(type)),stop);
    await mouse.up();
    f=await frame(page);assert(!f.held&&f.low===0&&f.savedLow===0,stop);
  }
  await page.keyboard.down("Shift");await mouse.move(x(.5),y);await mouse.down();
  await mouse.move(x(.75),y,{steps:4});
  f=await frame(page);assert(f.fine);near(f.low,.2);
  await mouse.up();await page.keyboard.up("Shift");
  await idle(page);near((await frame(page)).savedLow,.2);
  await mouse.move(x(.55),y);await mouse.down();await mouse.move(x(1.38),y);
  f=await frame(page);assert(f.low===2&&f.a.x>f.width-f.inset&&f.thickness<f.style.track);
  await mouse.up();await idle(page);
  f=await frame(page);near(f.a.x,f.width-f.inset);
  await control("Exposure").focus();await key("Home");assert.equal((await frame(page)).low,-2);
  await key("PageUp");near((await frame(page)).low,-1.6);
  await key("ArrowRight");near((await frame(page)).low,-1.56);
  await page.evaluate(()=>{stage.dir="rtl";resize()});
  await key("ArrowLeft");near((await frame(page)).low,-1.52);
  await mouse.click(x(.25),y);near((await frame(page)).low,1);
  await page.evaluate(()=>{stage.dir="ltr";resize()});
  await control("Saturation").focus();await key("Home");
  assert.equal(await page.evaluate(()=>edits.saturation),0);
  near((await frame(page)).low,1);
  await $("clear").click();
  assert.deepEqual(await page.evaluate(()=>edits),{enabled:1,start:-18,end:15,brightness:50,exposure:0,saturation:100,kelvin:5500,black:0,white:255});
  await variant("Stepped");
  assert.equal(new URL(page.url()).searchParams.get("v"),"2");
  let rail=await geometry(page);
  const cold=control("Temperature");
  await mouse.click(rail.x(.682),rail.y);await idle(page);
  assert.equal((await frame(page)).low,6500);
  await key("ArrowRight");assert.equal((await frame(page)).low,6750);
  assert.equal(await cold.getAttribute("aria-valuetext"),"6750 K");
  await key("r");
  await page.waitForFunction(()=>rows[0].control.frame.held&&edits.kelvin!==6750);
  await idle(page);assert.equal((await frame(page)).low,6750);
  await key("3");
  assert.equal(await page.locator("#stage input").count(),2);
  const black=control("Black point"),white=control("White point");
  rail=await geometry(page);
  await black.focus();await key("PageUp");await key("PageUp");
  await white.focus();await key("PageDown");await key("PageDown");
  assert.equal((await frame(page)).high,235);
  assert.equal((await frame(page)).low,20);
  assert.equal(await white.getAttribute("min"),"68");
  const bars=await page.locator(".distribution").evaluate(c=>c.toDataURL());
  await mouse.move(rail.x(.5),rail.y);await mouse.down();await mouse.move(rail.x(.8),rail.y);
  f=await frame(page);assert(f.active==="band"&&f.low===40&&f.high===255);
  await mouse.up();
  assert.notEqual(await page.locator(".distribution").evaluate(c=>c.toDataURL()),bars);
  await mouse.move(rail.x(40/255),rail.y);await mouse.down();await mouse.move(rail.x(1),rail.y);
  await mouse.up();await idle(page);
  f=await frame(page);assert(f.high===255&&f.low===207);
  await black.focus();await key("Home");assert.equal((await frame(page)).low,0);
  await white.focus();await key("Home");assert.equal((await frame(page)).high,48);
  await key("End");await key("2");assert.equal((await frame(page)).low,6750);
  await key("1");await $("dark").click();
  assert.equal(await $("dark").getAttribute("aria-pressed"),String(gpu));
  await $("tune").click();
  assert.match(await $("backend").textContent(),gpu?/WebGPU/:/Canvas/);
  const group=page.locator(".glass-slider").first();
  const left=await group.screenshot();
  await $("refraction").focus();await key("Home");
  assert((await group.screenshot()).equals(left),"solid idle thumb stays white");
  await $("thumb").focus();await key("End");
  await $("response").focus();await key("Home");
  await $("accent").fill("#ef3a40");
  await page.evaluate(()=>Object.defineProperty(navigator,"clipboard",{configurable:true,value:{writeText:t=>window.copied=t}}));
  await $("copy").click();
  const literal=await page.evaluate(()=>window.copied);
  assert.match(literal,/thumb: 34.0,/);assert.match(literal,/response: 0.0,/);
  assert.match(literal,new RegExp("accent: "+0xef3a40+"u32"));
  await page.evaluate(()=>Object.defineProperty(navigator,"clipboard",{value:undefined}));
  await $("copy").click();await $("code").waitFor();
  assert.equal(await $("code").inputValue(),literal);
  await $("reset").click();assert.equal((await frame(page)).style.thumb,26);
  await key("Escape");assert(await $("panel").isHidden());
  const file=resolve(__dirname,"../../composer/Headlands.jpg");
  await $("file").setInputFiles(file);
  await page.waitForFunction(()=>art.src.startsWith("blob:")&&!document.querySelector("#restore").hidden);
  if(gpu)await page.waitForSelector("[data-gpu]");
  await $("restore").click();await page.waitForFunction(()=>art.src===initialPhoto);
  await page.evaluate(async()=>{
    const data=new DataTransfer(), canvas=document.createElement("canvas");
    canvas.width=48;canvas.height=48;
    const g=canvas.getContext("2d");g.fillStyle="#404040";g.fillRect(0,0,48,48);
    const blob=await new Promise(done=>canvas.toBlob(done));
    data.items.add(new File([blob],"grey.png",{type:"image/png"}));
    demo.dispatchEvent(new DragEvent("drop",{dataTransfer:data}));
  });
  await page.waitForFunction(()=>art.alt==="grey.png"&&histogram.filter(v=>v>0).length===1);
  if(gpu)await page.waitForSelector("[data-gpu]");
  await $("restore").click();await page.waitForFunction(()=>art.src===initialPhoto);
  await $("file").setInputFiles({name:"invalid.jpg",mimeType:"image/jpeg",buffer:Buffer.from("no image")});
  await page.waitForFunction(()=>document.querySelector("#message").textContent.includes("couldn’t"));
  assert(await page.evaluate(()=>art.src===initialPhoto));
  await page.emulateMedia({reducedMotion:"reduce"});
  const down=await geometry(page);
  await mouse.move(down.x(.5),down.y);await mouse.down();
  f=await frame(page);assert(!f.moving&&f.a.lift===0);
  await mouse.up();
  await close();
  console.log((gpu?"WebGPU":"Canvas")+" passed · photo pixels, gestures, capture, levels, keyboard, RTL, replay, styling, drop, histogram and reduced motion");
}

// Presses, names, transitions and the difference between a click and a key.
async function feel(browser,gpu){
  const {page,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark"});
  const $=id=>page.locator("#"+id),mouse=page.mouse,key=k=>page.keyboard.press(k);
  const over=async el=>{const b=await el.boundingBox();await mouse.move(b.x+b.width/2,b.y+b.height/2)};
  const shift=()=>page.evaluate(()=>highlight.getAnimations().length);
  assert.equal(await page.locator("[title]").count(),0);
  await page.waitForSelector(".proto-picker[data-ready]");
  // The first name waits, its neighbors do not, and a press puts it away.
  await over($("photos"));await page.waitForTimeout(250);assert(await $("tip").isHidden());
  await $("tip").waitFor();assert.equal(await $("tip").textContent(),"Choose a photo");
  await over($("clear"));assert.equal(await $("tip").textContent(),"Reset adjustments");
  assert(await $("tip").isVisible());
  await mouse.down();assert(await $("tip").isHidden());
  // Sliding off a pressed button lets go of it.
  await page.evaluate(()=>{edits.exposure=1});
  await mouse.move(300,180);await mouse.up();
  assert.equal(await page.evaluate(()=>edits.exposure),1);
  await page.evaluate(()=>{edits.exposure=0});
  // A mouse moves the picker's highlight. A key places it.
  await page.getByRole("button",{name:"Range",exact:true}).click();assert(await shift()>0);
  await key("2");assert.equal(await shift(),0);
  // Opening the panel can turn around midway.
  const scale=()=>page.evaluate(()=>+getComputedStyle(panel).opacity);
  await $("tune").click();await page.waitForTimeout(40);
  const early=await scale();
  assert(early>0&&early<1,"the panel eases in from "+early);
  await page.evaluate(()=>togglePanel(false));
  assert(await scale()<=1);
  await page.waitForFunction(()=>getComputedStyle(panel).display==="none");
  await $("tune").focus();await key("Enter");
  assert.equal(await scale(),1);assert.equal(await page.evaluate(()=>panel.getAnimations().length),0);
  await key("Escape");assert(await $("panel").isHidden());
  // A resting mouse grows the thumb. A wide step glides, its key does not.
  let {x,y}=await geometry(page);
  const rest=(await frame(page)).a.w;
  await mouse.move(x(.5),y);assert((await frame(page)).a.w>rest);
  await mouse.move(x(.5),y-90);near((await frame(page)).a.w,rest);
  await page.locator(".glass-slider input").focus();await key("ArrowRight");
  let f=await frame(page);near(f.a.x,f.inset+.55*f.travel);assert(!f.moving);
  await key("ArrowLeft");
  await mouse.move(x(.5),y);await mouse.down();await mouse.move(x(.55)+1,y);
  const path=await page.evaluate(()=>new Promise(done=>{
    const seen=[];const step=()=>{const f=rows[0].control.frame;seen.push((f.a.x-f.inset)/f.travel);seen.length<18?requestAnimationFrame(step):done(seen)};step();
  }));
  assert(path.every((n,i)=>!i||n>=path[i-1]-1e-4)&&path.at(-1)<.5502,"the step never overshoots");
  await mouse.up();await idle(page);
  // Focus is only drawn for a keyboard.
  const ring=()=>page.evaluate(()=>getComputedStyle(document.activeElement).outlineColor);
  assert.match(await ring(),/, 0\)|transparent/);
  await key("ArrowLeft");assert.doesNotMatch(await ring(),/, 0\)|transparent/);
  // A reset made with the pointer glides, from the keyboard it lands.
  await key("1");
  const exposure=page.getByRole("slider",{name:"Exposure",exact:true});
  await exposure.focus();await key("End");
  await $("clear").click();
  assert.equal(await page.evaluate(()=>edits.exposure),0);
  await idle(page);f=await frame(page);near(f.a.x,f.width/2);
  await exposure.focus();await key("End");
  await $("clear").focus();await key("Enter");
  f=await frame(page);assert(!f.moving);near(f.a.x,f.width/2);
  // A wobbly click still flips the switch. A press that slides off does not.
  await key("4");
  const sw=page.getByRole("switch"),box=await page.locator(".glass-slider").nth(2).boundingBox();
  const checked=()=>sw.getAttribute("aria-checked");
  await mouse.move(box.x+40,box.y+24);await mouse.down();await mouse.move(box.x+36,box.y+25);await mouse.up();
  assert.equal(await checked(),"false");
  await mouse.move(box.x+12,box.y+24);await mouse.down();await mouse.move(box.x+12,box.y+90);await mouse.up();
  assert.equal(await checked(),"false");
  await close();console.log((gpu?"WebGPU":"Canvas")+" feel passed · names, slide-off, mid-flight panel, hover, steps, focus, reset and switch");
}

async function touch(browser){
  const {page,close}=await open(browser,false,{hasTouch:true,isMobile:true,viewport:{width:390,height:844}},"?v=2");
  const c=await page.context().newCDPSession(page);
  assert.equal((await frame(page)).low,5500);
  const {x,y}=await geometry(page);
  const touch=(type,ratio)=>c.send("Input.dispatchTouchEvent",{type,touchPoints:ratio==null?[]:[{x:x(ratio),y}]});
  await touch("touchStart",.5);await touch("touchMove",.75);
  await page.waitForFunction(()=>edits.kelvin===6750);
  await touch("touchCancel");assert.equal((await frame(page)).low,5500);
  await touch("touchStart",.5);await touch("touchMove",.25);await touch("touchEnd");
  await idle(page);assert.equal((await frame(page)).savedLow,4250);
  for(const width of [320,390,720,1200]){
    await page.setViewportSize({width,height:620});
    for(const name of ["Range","Continuous","Stepped","Trim"]){
      await page.getByRole("button",{name,exact:true}).tap();
      assert(await page.evaluate(()=>[...document.querySelectorAll("#stage, .glass-slider, .proto-picker")].every(el=>{
        const r=el.getBoundingClientRect();
        return r.left>=0&&r.right<=innerWidth&&r.top>=0&&r.bottom<=innerHeight;
      })));
    }
  }
  await close();console.log("Touch passed · cancel, release, query selection and adaptive sizes");
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  const only=process.argv[2],both=[true,false].filter(gpu=>!only||gpu===(only==="WebGPU"));
  try{await Promise.all([...both.flatMap(gpu=>[desktop(browser,gpu),feel(browser,gpu)]),touch(browser)])}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
