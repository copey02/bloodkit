// Run offline against both built documents with local Chrome and Playwright.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const url=name=>pathToFileURL(resolve(__dirname,"../../../build/tab-bar",name+".html")).href;

async function open(browser,gpu,options={},query="") {
  const context=await browser.newContext({offline:true,viewport:{width:728,height:532},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const p=await context.newPage(), errors=[];
  p.setDefaultTimeout(7000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await p.goto(url(gpu?"TabBar":"Inline")+query);
  await p.waitForSelector("[role=tab]");
  if (gpu) await p.waitForSelector("[data-gpu] canvas");
  return {p,async close(){await context.close();assert.deepEqual(errors,[])}};
}
const frame=p=>p.evaluate(()=>control.frame);
const raf=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
async function idle(p) {
  await raf(p);
  await p.waitForFunction(()=>!control.frame.moving && !control.frame.held);
  return frame(p);
}
const tab=(p,name)=>p.getByRole("tab",{name,exact:true});
const point=(p,x,y)=>p.mouse.move(x,y);
const select=(p,label)=>p.getByRole("radio",{name:label,exact:true}).check();

async function desktop(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:2});
  const press=k=>p.keyboard.press(k), $=id=>p.locator("#"+id), focus=()=>p.evaluate(()=>document.activeElement.getAttribute("aria-label"));
  const start=await idle(p);
  assert.equal(start.active,0);
  assert.equal(start.items.length,4);
  assert.equal(await $("destinations").locator("canvas").first().evaluate(c=>c.width/c.clientWidth),2);
  const coast=tab(p,"Coast");
  await coast.focus(); await press("ArrowLeft"); await idle(p);
  assert.equal(await focus(),"Sunset");
  await press("Home"); await press("ArrowRight"); await press("ArrowRight");
  assert.equal((await idle(p)).active,2);
  assert.equal(await focus(),"Harbor");
  assert.equal(await tab(p,"Harbor").getAttribute("aria-selected"),"true");
  assert.equal(await $("destinations").locator("[tabindex='0']").count(),1);
  await press("End"); await press("Home");
  await idle(p);
  const [a,b,c,d]=start.items;
  await point(p,a.x,a.y); await p.mouse.down();
  await point(p,c.x-9,c.y); await raf(p);
  const drag=await frame(p);
  assert.ok(drag.scrubbing && drag.held && drag.highlight===2 && drag.active===0);
  assert.equal(drag.lens.x,c.x-9);
  assert.deepEqual(drag.crop,start.crop);
  await point(p,d.x,d.y); await p.mouse.up();
  const sunset=await idle(p);
  assert.equal(sunset.active,3);
  assert.notDeepEqual(sunset.crop,start.crop);
  await point(p,d.x,d.y); await p.mouse.down(); await point(p,a.x,a.y-130);
  await p.mouse.up();
  assert.equal((await idle(p)).active,3);
  await point(p,c.x,c.y); await p.mouse.down(); await point(p,b.x,b.y);
  await press("Escape"); await p.mouse.up();
  assert.equal((await idle(p)).active,3);
  await press("2"); assert.equal((await idle(p)).font,0);
  assert.equal(await coast.getAttribute("aria-label"),"Coast");
  await press("3");
  const split=await idle(p);
  assert.ok(split.detached.w>=44 && split.lens.x===split.detached.x);
  await p.mouse.click(split.plate.x+split.plate.w/2+5,split.plate.y);
  assert.equal((await idle(p)).active,3);
  await tab(p,"Peaks").click();
  assert.equal((await idle(p)).active,1);
  await $("tune").click();
  await select(p,"Regular");
  assert.equal(await $("blur").inputValue(),"9");
  assert.equal(await $("tint").inputValue(),"0.2");
  await $("edge").selectOption("Top");
  assert.ok((await idle(p)).plate.y<100);
  await select(p,"Tinted");
  await $("blur").fill("0"); await $("tint").fill("0");
  await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{configurable:true,value:{writeText:async s=>window.copied=s}}));
  await $("copy").click();
  const code=await p.evaluate(()=>window.copied);
  assert.match(code,/tabbar.Style \{/);
  assert.match(code,/layout: \.Split, edge: \.Top/);
  assert.match(code,/material: \.Tinted, tint: 0.0, blur: 0.0/);
  await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{configurable:true,value:undefined}));
  await $("copy").click();
  assert.equal(await $("code").inputValue(),code);
  assert.equal(await $("code").evaluate(el=>el.selectionEnd-el.selectionStart),code.length);
  await $("reset").click(); await press("Escape");
  assert.equal(await $("tint").inputValue(),"0.05");
  assert.equal((await idle(p)).active,1);
  await $("file").setInputFiles(resolve(__dirname,"../../composer/Headlands.jpg"));
  await p.waitForFunction(()=>art.src.startsWith("blob:"));
  if (gpu) await p.waitForSelector("[data-gpu]");
  await $("restore").click();
  await p.waitForFunction(()=>art.src.startsWith("data:"));
  if (gpu) await p.waitForSelector("[data-gpu]");
  await p.evaluate(()=>{document.documentElement.dir="rtl";control.update()});
  const mirrored=await idle(p);
  assert.ok(mirrored.items[0].x>mirrored.items[1].x);
  await tab(p,"Peaks").focus(); await press("ArrowRight"); await idle(p);
  assert.equal(await focus(),"Coast");
  assert.equal(await p.evaluate(()=>control.frame.moving),false);
  await close();
  console.log(gpu?"WebGPU":"Canvas","keyboard, RTL, pointer capture, styles, clipboard and custom photo passed");
}

async function phone(browser) {
  const {p,close}=await open(browser,false,{viewport:{width:320,height:532},isMobile:true,hasTouch:true,reducedMotion:"reduce"},"?v=3");
  const start=await idle(p);
  assert.ok(start.detached.w && start.items.every(c=>c.hit.h>=44 && c.hit.w>=44));
  await tab(p,"Sunset").tap();
  assert.equal((await idle(p)).active,3);
  await p.locator("#tune").tap(); await select(p,"Regular");
  await p.locator("#edge").selectOption("Top");
  await idle(p);
  const panel=await p.locator("#panel").boundingBox();
  assert.ok(panel.y>(await frame(p)).plate.y+32);
  await p.locator("#tune").tap();
  await tab(p,"Coast").tap();
  const f=await idle(p);
  assert.equal(f.active,0);
  const session=await p.context().newCDPSession(p);
  async function touch(type,x,y) {
    const touchPoints=type==="touchEnd" || type==="touchCancel"?[]:[{x,y,id:4}];
    await session.send("Input.dispatchTouchEvent",{type,touchPoints});
  }
  const [a,,c]=f.items;
  await touch("touchStart",a.x,a.y); await touch("touchMove",c.x,c.y); await raf(p);
  const scrub=await frame(p);
  assert.ok(scrub.scrubbing && scrub.highlight===2 && scrub.active===0 && !scrub.moving);
  await touch("touchCancel"); assert.equal((await idle(p)).active,0);
  await touch("touchStart",a.x,a.y); await touch("touchMove",c.x,c.y); await touch("touchEnd");
  assert.equal((await idle(p)).active,2);
  assert.equal(await p.evaluate(()=>document.documentElement.scrollWidth),320);
  await close();
  console.log("320 px touch, reduced motion, split targets and cancellation passed");
}

async function optics(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:"light"});
  const measure=async()=>{
    await idle(p);
    const png=await p.screenshot();
    return p.evaluate(async base64=>{
      const photo=new Image();
      photo.src="data:image/png;base64,"+base64;
      await photo.decode();
      const canvas=document.createElement("canvas"),w=canvas.width=photo.width;
      canvas.height=photo.height;
      const ctx=canvas.getContext("2d");
      ctx.drawImage(photo,0,0);
      const bytes=ctx.getImageData(0,0,w,canvas.height).data;
      const luma=([r,g,b])=>{
        const linear=x=>x<=.04045?x/12.92:((x+.055)/1.055)**2.4;
        return .2126*linear(r/255)+.7152*linear(g/255)+.0722*linear(b/255);
      };
      const color=getComputedStyle(document.querySelector("[role=tab]")).color;
      const ink=luma(color.match(/\d+/g).map(Number));
      let minimum=21;
      const band=[],rim=[];
      const f=control.frame;
      for (const r of f.items) {
        for (let dy=-17;dy<=17;dy++) {
          const span=dy<6?10:18;
          for (let dx=-span;dx<span;dx++) {
            const i=4*(Math.floor(r.y+dy)*w+Math.floor(r.x+dx));
            const rgb=bytes.subarray(i,i+3),y=luma(rgb);
            minimum=Math.min(minimum,(Math.max(ink,y)+.05)/(Math.min(ink,y)+.05));
            band.push(...rgb);
          }
        }
        for(let j=1;j<=6;j++) for(let x=-16;x<16;x++) {
          const i=4*(Math.floor(r.y-r.h/2+j)*w+Math.floor(r.x+x));
          rim.push(bytes[i]);
        }
      }
      return {minimum,white:ink>.8,band,rim};
    },png.toString("base64"));
  };
  await p.addStyleTag({content:".tab-content{visibility:hidden!important}"});
  const samples={};
  for (const [kind,edge,white] of [["sea",0,true],["sky",1,false],["bright",0,false],["dark",0,true],["stripes",0]]) {
    await p.evaluate(async([kind,edge])=>{
      style.edge=edge; sync();
      if (kind==="sea" || kind==="sky") return;
      const canvas=document.createElement("canvas"),g=canvas.getContext("2d");
      canvas.width=demo.clientWidth; canvas.height=demo.clientHeight;
      if(kind==="stripes"){
        for (let y=0;y<canvas.height;y+=9) {
          g.fillStyle=y%18?"white":"black";
          g.fillRect(0,y,canvas.width,9);
        }
      } else {
        g.fillStyle=kind==="bright"?"white":"#08080a";
        g.fillRect(0,0,canvas.width,canvas.height);
      }
      await showPhoto(await new Promise(done=>canvas.toBlob(done)));
    },[kind,edge]);
    if (gpu) await p.waitForSelector("[data-gpu] canvas");
    const f=samples[kind]=await measure();
    if (white!==undefined) assert.equal(f.white,white,kind+" foreground");
    assert.equal(await p.locator("#destinations canvas").first().evaluate(c=>!!c.getContext("2d")),!gpu);
    console.log(gpu?"WebGPU":"Canvas",kind,"min contrast",f.minimum.toFixed(2));
    assert.ok(f.minimum>=4.5,kind+" minimum contrast "+f.minimum);
    if (kind==="stripes") {
      await p.evaluate(()=>{style.refraction=0;sync()});
      const plain=await measure();
      assert.ok(f.rim.some((v,i)=>Math.abs(v-plain.rim[i])>32),"refraction changed the edge");
    }
  }
  await p.emulateMedia({contrast:"more"});
  const flat=await measure();
  assert.ok(flat.minimum>=7 && !flat.white);
  await close();
  return samples;
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try {
    await desktop(browser,false);
    await desktop(browser,true);
    await phone(browser);
    const cpu=await optics(browser,false),gpu=await optics(browser,true);
    for(const name of Object.keys(cpu)){
      const a=cpu[name], b=gpu[name];
      assert.equal(a.white,b.white);
      const delta=a.band.reduce((sum,v,i)=>sum+Math.abs(v-b.band[i]),0)/a.band.length;
      console.log(name,"mean RGB difference",delta.toFixed(2));
      assert.ok(delta<4,name+" mean channel error "+delta);
    }
  } finally { await browser.close() }
})().catch(e=>{console.error(e);process.exitCode=1});
