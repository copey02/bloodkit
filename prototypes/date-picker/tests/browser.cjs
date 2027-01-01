// Offline, using the actual Wasm payload and both bundled renderers.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const url=name=>pathToFileURL(resolve(__dirname,"../../../build/date-picker",name+".html")).href;
async function open(browser,gpu,options={},query="",doc=gpu?"DatePicker":"Inline") {
  const context=await browser.newContext({offline:true,viewport:{width:728,height:582},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const p=await context.newPage(),errors=[];
  p.setDefaultTimeout(8000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await p.goto(url(doc)+query);
  await p.waitForSelector("#calendar");
  if (gpu) await p.waitForSelector("[data-gpu] canvas:visible");
  await p.evaluate(()=>{
    window.changes=[];
    demo.addEventListener("datechange",e=>changes.push(e.detail));
  });
  return {p,async close(){await context.close();assert.deepEqual(errors,[])}};
}
const frame=p=>p.evaluate(()=>control.frame);
const raf=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
async function idle(p) {
  await raf(p);
  await p.waitForFunction(()=>!control.frame.moving && !control.frame.held);
  return frame(p);
}
const cells=p=>p.locator("#grid button");
const center=async el=>{
  const b=await el.boundingBox();
  return [b.x+b.width/2,b.y+b.height/2];
};
const pick=(p,d)=>p.locator('#grid [data-date="'+d+'"]');
async function desktop(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:2});
  const press=k=>p.keyboard.press(k), $=id=>p.locator("#"+id);
  const f=await idle(p),month=f.page.month;
  assert.equal(await cells(p).count(),42);
  assert.equal(await p.getByRole("columnheader").count(),7);
  assert.equal(await p.getByRole("dialog").count(),1);
  assert.equal(await p.getByRole("gridcell",{selected:true}).count(),1);
  assert.equal(await p.locator("#grid [tabindex='0']").count(),1);
  assert.equal(f.today,f.value.start);
  await pick(p,month+6).click();
  assert.equal((await idle(p)).draft.start,month+6);
  assert.equal((await frame(p)).value.start,f.today);
  await $("apply").click();
  assert(!(await idle(p)).opened);
  assert.deepEqual(await p.evaluate(()=>changes),[{start:month+6,end:month+6,range:false}]);
  assert(await $("trigger").evaluate(el=>el===document.activeElement));
  await press("Enter");await idle(p);
  assert(await pick(p,month+6).evaluate(el=>el===document.activeElement));
  await press("ArrowDown");assert.equal((await idle(p)).focus,month+13);
  await press("End");const edge=await idle(p);
  assert.equal(edge.index%7,6);
  await press("Home");assert.equal((await idle(p)).focus,edge.focus-6);
  await press("Shift+PageDown");const year=await idle(p);
  assert(!year.moving && year.focus>=month+365);
  await press("Shift+PageUp");await idle(p);
  await press("Enter");await idle(p);
  await $("heading").click();assert((await idle(p)).page.months);
  assert.equal(await cells(p).count(),12);
  await $("next").click();assert((await idle(p)).focus>month+364);
  await press("Escape");const back=await idle(p);
  assert(!back.page.months && back.opened && back.focus===edge.focus-6);
  await press("Escape");assert.equal((await idle(p)).value.start,month+6);
  await $("trigger").click();await idle(p);
  await $("heading").click();await idle(p);
  await $("next").click();await idle(p);
  const feb=await cells(p).nth(1).getAttribute("data-date");
  await cells(p).nth(1).click();
  assert.equal((await idle(p)).page.month,Number(feb));
  await $("today").click();assert.equal((await idle(p)).draft.start,f.today);
  await $("clear").click();assert.equal((await idle(p)).draft.start,-1000000);
  await p.mouse.click(33,340);assert(!(await idle(p)).opened);
  await press("2");const range=await idle(p);
  assert(range.range);
  const a=range.page.month+8,b=a+9;
  await pick(p,b).click();
  assert((await idle(p)).pending && await $("apply").isDisabled());
  await pick(p,a).hover();const hover=await idle(p);
  assert.deepEqual(hover.shown,{start:a,end:b});
  assert.equal(await p.getByRole("gridcell",{selected:true}).count(),1);
  await pick(p,a).click();assert.deepEqual((await idle(p)).draft,{start:a,end:b});
  assert.equal(await p.getByRole("gridcell",{selected:true}).count(),10);
  await $("apply").click();await idle(p);
  assert.equal((await p.evaluate(()=>changes)).length,2);
  await $("trigger").click();await idle(p);
  const start=await center(pick(p,b+3)),end=await center(pick(p,a-1));
  for (const cancel of ["escape","outside","blur","release"]) {
    await p.mouse.move(...start);await p.mouse.down();
    await p.mouse.move(...end,{steps:6});await raf(p);
    const drag=await frame(p);
    assert(drag.held && drag.dragging);
    assert.deepEqual(drag.shown,{start:a-1,end:b+3});
    if(cancel==="escape") await press("Escape");
    if(cancel==="outside") await p.mouse.move(30,340);
    if(cancel==="blur") await p.evaluate(()=>dispatchEvent(new Event("blur")));
    await p.mouse.up();
    const after=await idle(p);
    assert(after.opened);
    assert.deepEqual(after.draft,cancel==="release"?drag.shown:{start:a,end:b});
  }
  await $("clear").click();await idle(p);
  await $("apply").click();assert.equal((await idle(p)).value.start,-1000000);
  await press("1");assert.equal((await idle(p)).value.start,month+6);
  await p.evaluate(()=>{document.documentElement.dir="rtl";control.update()});
  await idle(p);
  assert((await center(cells(p).nth(0)))[0]>(await center(cells(p).nth(6)))[0]);
  const glass=await center(p.locator("#stage canvas.optics:visible"));
  const content=await center($("card"));
  assert(content.every((v,i)=>Math.abs(v-glass[i])<1),"RTL dates slipped off the glass");
  await pick(p,month+10).click();assert.equal((await idle(p)).draft.start,month+10);
  await press("ArrowLeft");assert.equal((await idle(p)).focus,month+11);
  await p.evaluate(()=>{document.documentElement.dir="ltr";control.update()});
  await $("tune").click();await idle(p);
  assert(await $("panel").evaluate(el=>el.scrollWidth===el.clientWidth));
  await p.getByRole("radio",{name:"Regular",exact:true}).check();
  assert.equal(await $("blur").inputValue(),"9");
  await $("monday").selectOption("Monday");
  assert((await idle(p)).monday);
  assert.equal(await p.getByRole("columnheader").first().getAttribute("aria-label"),"Monday");
  await p.evaluate(()=>{
    for (const [id,value] of [["radius",21],["roundness",.6],["tint",0],["blur",0],["refraction",0],["accent","#ffff00"]]) {
      const slider=document.getElementById(id);
      slider.value=String(value);
      slider.dispatchEvent(new Event("input"));
    }
    Object.defineProperty(navigator,"clipboard",{value:{writeText:async text=>window.copied=text},configurable:true});
  });
  await idle(p);assert(await $("card").evaluate(el=>el.hasAttribute("data-dark-accent-ink")));
  await $("copy").click();assert.match(await p.evaluate(()=>copied),/tint: 0.0, blur: 0.0/);
  await p.evaluate(()=>{navigator.clipboard.writeText=async()=>{throw Error("offline")}});
  await $("copy").click();assert.equal(await $("code").inputValue(),await p.evaluate(()=>copied));
  await $("reset").click();assert(!(await idle(p)).monday);
  await press("Escape");
  assert(await $("panel").isHidden());
  await press("r");await p.waitForFunction(()=>control.frame.opened && !control.frame.moving && !replay);
  assert.equal((await idle(p)).value.start,month+6);
  await close();
  console.log(gpu?"WebGPU":"Canvas","keyboard, drag, pointer cancel, month chooser, RTL, styling and copy passed");
}
async function phone(browser) {
  const {p,close}=await open(browser,false,{isMobile:true,hasTouch:true,deviceScaleFactor:2,
      reducedMotion:"reduce",viewport:{width:390,height:760},timezoneId:"Pacific/Kiritimati"},"","DatePicker");
  const first=await idle(p);
  assert.equal(first.today,await p.evaluate(()=>{
    const n=new Date();
    return Date.UTC(n.getFullYear(),n.getMonth(),n.getDate())/86400000;
  }));
  const cdp=await p.context().newCDPSession(p);
  const touch=async(type,pt)=>cdp.send("Input.dispatchTouchEvent",{type,touchPoints:pt?[{x:pt[0],y:pt[1]}]:[]});
  const drag=async(a,b)=>{
    await touch("touchStart",await center(cells(p).nth(a)));
    await touch("touchMove",await center(cells(p).nth(b)));
    await touch("touchEnd");
    return idle(p);
  };
  const swipe=await drag(19,16);
  assert(swipe.page.month>first.page.month && swipe.value.start===swipe.draft.start);
  await p.getByRole("button",{name:"Range",exact:true}).tap();
  const r=await idle(p);
  const d=await drag(10,24);
  assert.deepEqual(d.draft,{start:r.page.cells[10].date,end:r.page.cells[24].date});
  await cells(p).nth(8).tap();
  assert((await idle(p)).pending);
  await cells(p).nth(8).tap();
  assert(!(await idle(p)).pending);
  for (const [width,height] of [[320,568],[390,844],[844,390],[382,620],[678,466],[669,951],[951,669]]) {
    await p.setViewportSize({width,height});await idle(p);
    const bounds=await p.evaluate(()=>{
      const r=card.getBoundingClientRect();
      const visible=[...card.querySelectorAll("button")].filter(b=>b.offsetWidth && !b.closest("#outgoing"));
      return r.left>=0 && r.right<=innerWidth && r.bottom<=innerHeight+.01 &&
        visible.every(b=>{
          const z=b.getBoundingClientRect();
          return z.width>=43.9 && z.height>=43.9 && b.contains(document.elementFromPoint(z.x+z.width/2,z.y+z.height/2));
        });
    });
    assert(bounds,"reachable targets at "+width+" × "+height);
  }
  await close();
  console.log("Touch swipe, drag, tap, local date and rotating phone layouts passed");
}
async function optics(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:"light",reducedMotion:"reduce",viewport:{width:728,height:582}},"?v=2","DatePicker");
  // Leave the selection strip, button fills and glass in the screenshot.
  // Sample those exact backgrounds under each glyph, with text removed.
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
      const at=(x,y)=>4*(Math.floor(y)*w+Math.floor(x));
      let minimum=21,weakest="";
      const band=[],rim=[],body=card.getBoundingClientRect();
      const elements=card.querySelectorAll("#grid span, #heading span, #apply span, #clear span, #today span");
      for (const el of elements) {
        const style=getComputedStyle(el),ink=style.color.match(/[\d.]+/g).map(Number);
        const alpha=(ink[3]??1)*Number(style.opacity);
        const r=el.getBoundingClientRect();
        for (let y=r.y+r.height/2-5;y<=r.y+r.height/2+5;y++) for (let x=r.x+r.width/2-7;x<=r.x+r.width/2+7;x++) {
          const i=at(x,y),rgb=Array.from(bytes.subarray(i,i+3));
          const v=luma(rgb),fg=luma(rgb.map((c,j)=>c+(ink[j]-c)*alpha));
          const contrast=(Math.max(fg,v)+.05)/(Math.min(fg,v)+.05);
          if (contrast<minimum) { minimum=contrast; weakest=el.textContent+" "+rgb.join(",")+" / "+style.color }
          band.push(...rgb);
        }
      }
      for(let j=1;j<=6;j++) for(let x=36;x<body.width-36;x++) rim.push(bytes[at(body.x+x,body.y+j)]);
      return {minimum,weakest,white:!card.hasAttribute("data-dark-ink"),band,rim};
    },png.toString("base64"));
  };
  await p.addStyleTag({content:"#card span { -webkit-text-fill-color:transparent!important; text-shadow:none!important }"});
  const samples={};
  for(const kind of ["print","bright","dark","stripes"]) {
    if(kind!=="print") await p.evaluate(async kind=>{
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
    },kind);
    if (gpu) await p.waitForSelector("[data-gpu] canvas:visible");
    const f=samples[kind]=await measure();
    if (kind==="bright" || kind==="dark") assert.equal(f.white,kind==="dark");
    assert.equal(await p.locator("#stage canvas:visible").evaluate(c=>!!c.getContext("2d")),!gpu);
    console.log(gpu?"WebGPU":"Canvas",kind,"min contrast",f.minimum.toFixed(2),f.weakest);
    assert(f.minimum>=4.5,kind+" minimum contrast "+f.minimum);
    if (kind==="stripes") {
      await p.evaluate(()=>{style.refraction=0;sync()});
      const plain=await measure();
      assert(f.rim.some((v,i)=>Math.abs(v-plain.rim[i])>32),"refraction changed the edge");
    }
  }
  await p.emulateMedia({contrast:"more"});
  const flat=await measure();
  assert(!flat.white && flat.minimum>=4.5);
  await p.evaluate(()=>setDark(true));
  assert((await measure()).white);
  await close();
  return samples;
}
async function compare(browser) {
  const cpu=await optics(browser,false),gpu=await optics(browser,true);
  for(const name of Object.keys(cpu)){
    const a=cpu[name], b=gpu[name];
    assert.equal(a.white,b.white);
    const delta=a.band.reduce((sum,v,i)=>sum+Math.abs(v-b.band[i]),0)/a.band.length;
    console.log(name,"mean RGB difference",delta.toFixed(2));
    assert(delta<4,name+" mean channel error "+delta);
  }
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try {
    await compare(browser);
    await desktop(browser,false);
    await desktop(browser,true);
    await phone(browser);
  } finally { await browser.close() }
})().catch(e=>{console.error(e);process.exitCode=1});
