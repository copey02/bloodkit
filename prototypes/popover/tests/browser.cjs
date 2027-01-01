// Run offline against both built documents with local Chrome and Playwright.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const url=name=>pathToFileURL(resolve(__dirname,"../../../build/popover",name+".html")).href;

async function open(browser,gpu,options={},query="") {
  const context=await browser.newContext({offline:true,viewport:{width:728,height:532},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const p=await context.newPage(), errors=[];
  p.setDefaultTimeout(7000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await p.goto(url(gpu?"Popover":"Inline")+query);
  await p.waitForSelector("#card");
  if (gpu) await p.waitForSelector("[data-gpu] canvas:visible");
  return {p,async close(){await context.close();assert.deepEqual(errors,[])}};
}
const frame=p=>p.evaluate(()=>control.frame);
const raf=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
async function idle(p) {
  await raf(p);
  await p.waitForFunction(()=>!control.frame.moving && !control.frame.held);
  return frame(p);
}
async function desktop(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:2});
  const press=k=>p.keyboard.press(k), $=id=>p.locator("#"+id);
  const first=await idle(p);
  assert.equal(first.side,1);
  assert.equal(first.active,1);
  assert.equal(first.detent,2);
  assert.equal(await $("card").getAttribute("role"),"dialog");
  await $("save").click();
  assert.equal((await idle(p)).saved,2);
  await $("details").click();
  assert.ok((await idle(p)).rowAlpha.every(a=>a>.99));
  await p.locator(".stop").last().click();
  assert.equal((await idle(p)).active,2);
  await $("next").click();
  assert.equal((await idle(p)).active,0);
  await press("ArrowRight");
  assert.equal((await idle(p)).active,1);
  assert.equal(await $("save").getAttribute("aria-pressed"),"true");
  await $("close").focus(); await press("Escape");
  await raf(p);
  assert.ok(await $("card").evaluate(el=>el.inert));
  assert.equal((await idle(p)).opacity,0);
  assert.ok(await p.locator(".pin").nth(1).evaluate(el=>el===document.activeElement));
  await press("Enter");
  assert.equal((await idle(p)).detent,2);
  assert.ok(await $("card").evaluate(el=>el===document.activeElement));
  await p.mouse.click(43,320);
  assert.equal((await idle(p)).detent,0);
  await press("r"); assert.equal((await idle(p)).detent,2);
  await press("3");
  let f=await idle(p);
  assert.ok(f.drawer && f.progress===1 && f.saved===2);
  const grab=await $("grip").boundingBox();
  const x=grab.x+grab.width/2,y=grab.y+17;
  await p.mouse.move(x,y);await p.mouse.down();
  await p.mouse.move(x+260,y-76,{steps:5});await raf(p);
  f=await frame(p);
  assert.ok(f.held && f.dragging);
  assert.deepEqual(f.rowAlpha,[1,0,0]);
  assert.equal(await p.locator(".stop:visible").count(),1);
  assert.ok(Math.abs(f.body.h-first.body.h-76)<1);
  await p.evaluate(()=>dispatchEvent(new Event("blur")));
  await p.mouse.up();
  assert.equal((await idle(p)).detent,2);
  await press("End");assert.equal((await idle(p)).detent,3);
  await press("Home");assert.equal((await idle(p)).detent,1);
  await $("grip").click();
  assert.equal((await idle(p)).detent,2);
  await press("2"); assert.ok(!(await idle(p)).drawer);
  await $("tune").click(); await idle(p);
  assert.ok(await $("panel").evaluate(el=>el.scrollWidth===el.clientWidth));
  await p.getByRole("radio",{name:"Regular",exact:true}).check();
  assert.equal(await $("blur").inputValue(),"9");
  await $("side").selectOption("Left");
  await p.evaluate(()=>{
    for(const [id,n] of [["arrow",9],["liquid",.425],["blur",7.5],["tint",0],["refraction",0],["drawerWidth",332]]) {
      const slider=document.getElementById(id);
      slider.value=n;slider.dispatchEvent(new Event("input"));
    }
    Object.defineProperty(navigator,"clipboard",{configurable:true,value:{writeText:async text=>{window.copied=text}}});
  });
  await $("copy").click();
  const code=await p.evaluate(()=>window.copied);
  assert.match(code,/floatpanel.Style \{/);
  assert.match(code,/presentation: \.Popover, side: \.Left/);
  assert.match(code,/material: \.Regular, tint: 0.0, blur: 7.5/);
  assert.match(code,/refraction: 0.0/);
  assert.match(code,/width: 300.0, drawer_width: 332.0/);
  await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{configurable:true,value:undefined}));
  await $("copy").click();
  assert.equal(await $("code").inputValue(),code);
  assert.equal(await $("code").evaluate(el=>el.selectionEnd-el.selectionStart),code.length);
  await $("reset").click();await press("Escape");
  assert.equal(await $("tint").inputValue(),"0.05");
  assert.equal((await idle(p)).saved,2);
  await $("file").setInputFiles(resolve(__dirname,"../../composer/Headlands.jpg"));
  await p.waitForFunction(()=>art.src.startsWith("blob:"));
  if (gpu) await p.waitForSelector("[data-gpu]");
  await $("restore").click();
  await p.waitForFunction(()=>art.src.startsWith("data:"));
  if (gpu) await p.waitForSelector("[data-gpu]");
  await p.evaluate(()=>{document.documentElement.dir="rtl"; control.update()});
  await idle(p);await press("ArrowRight");
  assert.equal((await idle(p)).active,0);
  assert.ok((await $("close").boundingBox()).x < (await $("heading").boundingBox()).x);
  await p.evaluate(()=>{safe.style.inset="47px 10px 34px";present(2)});
  await idle(p);
  const safeBounds=await $("safe").boundingBox(), drawer=await $("card").boundingBox();
  assert.equal(drawer.y+drawer.height,safeBounds.y+safeBounds.height-12);
  assert.ok((await $("tune").boundingBox()).y>=47);
  await close();
  console.log(gpu?"WebGPU":"Canvas","pins, outside click, Escape, keyboard, interruption, styles, clipboard, RTL and photos passed");
}

async function phone(browser) {
  const {p,close}=await open(browser,false,{viewport:{width:320,height:532},isMobile:true,hasTouch:true,reducedMotion:"reduce"});
  const start=await idle(p);
  assert.ok(start.drawer && !start.moving);
  const $=id=>p.locator("#"+id);
  await $("save").tap();await $("details").tap();
  assert.deepEqual((await idle(p)).rowAlpha,[1,1,1]);
  await $("tune").tap();await idle(p);
  const panel=await $("panel").boundingBox(),card=await $("card").boundingBox();
  assert.ok(panel.y>card.y+card.height);
  assert.ok((await frame(p)).horizontal);
  await p.locator(".stop").first().tap();
  assert.equal((await idle(p)).active,0);
  await $("tune").tap();await idle(p);
  const session=await p.context().newCDPSession(p);
  async function touch(type,x,y) {
    const touchPoints=type==="touchEnd" || type==="touchCancel"?[]:[{x,y,id:4}];
    await session.send("Input.dispatchTouchEvent",{type,touchPoints});
  }
  const grab=await $("grip").boundingBox();
  const x=grab.x+100,y=grab.y+16;
  await touch("touchStart",x,y);await touch("touchMove",x,y-103);await raf(p);
  const drag=await frame(p);
  assert.ok(drag.dragging && drag.held && Math.abs(drag.body.h-start.body.h-103)<1);
  await touch("touchCancel"); assert.equal((await idle(p)).detent,2);
  await touch("touchStart",x,y); await touch("touchMove",x,y-140); await touch("touchEnd");
  assert.equal((await idle(p)).detent,3);
  await p.setViewportSize({width:850,height:720});await idle(p);
  const wide=await frame(p);
  assert.ok(!wide.drawer && wide.saved===2 && wide.detent===3 && wide.active===0);
  await p.setViewportSize({width:320,height:532});
  assert.equal((await idle(p)).drawer,true);
  assert.equal(await p.evaluate(()=>document.documentElement.scrollWidth),320);
  await close();
  console.log("320 px touch, reduced motion, short inspector, fold, unfold and cancellation passed");
}

// Sample outside the body, inside each pointer. A saturated test tint
// makes an absent or reversed tip easy to distinguish from the backdrop.
async function pointerTips(p) {
  await p.setViewportSize({width:1056,height:760});
  await p.evaluate(()=>{demo.style.height="760px";resize()});
  for (const side of [1,2,3,4]) {
    await p.evaluate(side=>{
      Object.assign(style,{side,arrow:18,tint:1,material:2,accent:0xff00ff});
      sync();
    },side);
    const f=await idle(p),r=await p.locator("#card").boundingBox();
    assert.equal(f.side,side);
    assert.equal(f.arrow,18);
    const x=side===3?r.x-7:side===4?r.x+r.width+7:r.x+r.width/2+f.offset;
    const y=side===1?r.y-7:side===2?r.y+r.height+7:r.y+r.height/2+f.offset;
    const png=await p.screenshot({clip:{x:Math.round(x),y:Math.round(y),width:1,height:1}});
    const [red,green,blue]=await p.evaluate(async data=>{
      const pic=new Image();
      pic.src="data:image/png;base64,"+data;
      await pic.decode();
      const ctx=document.createElement("canvas").getContext("2d");
      ctx.drawImage(pic,0,0);
      return [...ctx.getImageData(0,0,1,1).data];
    },png.toString("base64"));
    assert.ok(red>140 && blue>140 && green<40,"missing pointer on side "+side);
  }
}

async function optics(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:"light",reducedMotion:"reduce",viewport:{width:728,height:558}});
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
      const color=getComputedStyle(card).color;
      const ink=luma(color.match(/\d+/g).map(Number));
      let minimum=21;
      const band=[],rim=[];
      const r=card.getBoundingClientRect(),head=document.getElementById("heading").getBoundingClientRect();
      const at=(x,y)=>4*(Math.floor(y)*w+Math.floor(x));
      for (let y=head.top+4;y<head.bottom-4;y++) for(let x=head.left;x<head.right;x++) {
        const i=at(x,y),rgb=bytes.subarray(i,i+3),v=luma(rgb);
        minimum=Math.min(minimum,(Math.max(ink,v)+.05)/(Math.min(ink,v)+.05));
        band.push(...rgb);
      }
      for(let j=1;j<=6;j++) for(let x=36;x<r.width-36;x++) {
        rim.push(bytes[at(r.x+x,r.y+j)]);
      }
      return {minimum,white:ink>.8,band,rim};
    },png.toString("base64"));
  };
  await p.addStyleTag({content:"#heading>*{visibility:hidden!important}"});
  const samples={};
  for (const [kind,edge,white] of [["sea",1,true],["sky",2,false],["bright",0,false],["dark",0,true],["stripes",0]]) {
    await p.evaluate(async([kind,edge])=>{
      style.side=edge; sync();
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
    if (gpu) await p.waitForSelector("[data-gpu] canvas:visible");
    const f=samples[kind]=await measure();
    if (white!==undefined) assert.equal(f.white,white,kind+" foreground");
    assert.equal(await p.locator("#stage canvas:visible").evaluate(c=>!!c.getContext("2d")),!gpu);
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
  await p.emulateMedia({contrast:"no-preference"});
  await pointerTips(p);
  console.log(gpu?"WebGPU":"Canvas","four pointer tips passed");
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
