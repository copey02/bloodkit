// Offline, using the actual Wasm payload and both bundled renderers.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const url=name=>pathToFileURL(resolve(__dirname,"../../../build/glass-context-menu",name+".html")).href;
async function open(browser,gpu,options={},query="",doc=gpu?"ContextMenu":"Inline") {
  const context=await browser.newContext({offline:true,viewport:{width:728,height:582},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const p=await context.newPage(),errors=[];
  p.setDefaultTimeout(8000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await p.goto(url(doc)+query);
  await p.waitForSelector("#photoMenu");
  if (gpu) await p.waitForSelector("[data-gpu] canvas:visible");
  await p.evaluate(()=>{
    window.changes=[];
    demo.addEventListener("command",e=>changes.push(e.detail));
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
const center=async el=>{
  const b=await el.boundingBox();
  return [b.x+b.width/2,b.y+b.height/2];
};
const row=(p,id)=>p.locator('[role=menu]:visible [data-id="'+id+'"]');
const messages=p=>p.evaluate(()=>changes.map(c=>c.id));
async function desktop(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:2});
  const press=k=>p.keyboard.press(k), mouse=p.mouse;
  await idle(p);
  assert.equal(await p.getByRole("menu").count(),1);
  assert.equal(await p.getByRole("separator").count(),2);
  assert.equal(await p.getByRole("menuitem").count(),12);
  assert.equal((await frame(p)).layout.main.active,-1);
  await press("Escape");assert(!(await idle(p)).opened);
  assert(await p.evaluate(()=>document.activeElement===trigger));
  await press("Shift+F10");let f=await idle(p);
  assert.equal(f.layout.main.active,0);
  await press("ArrowDown");await press("ArrowRight");f=await idle(p);
  assert.equal(f.layout.sub.page,"albums");
  assert.equal(await p.getByRole("menuitemcheckbox").count(),3);
  assert.equal(f.layout.sub.active,0);
  await press("ArrowLeft");assert.equal((await idle(p)).layout.main.active,1);
  await press("l");await press("ArrowRight");await idle(p);
  assert.equal(await row(p,"Remove Label").getAttribute("aria-disabled"),"true");
  await press("End");assert.equal((await idle(p)).layout.sub.active,2);
  await press("Enter");assert(!(await idle(p)).opened);
  assert.deepEqual(await messages(p),["Indigo"]);
  assert(await p.evaluate(()=>document.activeElement===trigger));
  const bounds=await p.locator("#stage").boundingBox();
  const x=bounds.x+bounds.width-4,y=bounds.y+bounds.height-4;
  await mouse.click(x,y,{button:"right"});
  f=await idle(p);
  assert.equal(f.layout.main.active,-1);
  assert(f.layout.main.flipped);
  const album=await center(row(p,"album"));
  await mouse.move(...album);
  await p.waitForSelector("#childMenu:visible");
  f=await idle(p);
  assert(f.layout.sub.body.x+f.layout.sub.body.w<f.layout.main.body.x);
  const end=await center(row(p,"Wallpapers"));
  await mouse.move(...end,{steps:10});
  await idle(p);assert.equal((await frame(p)).layout.sub.active,2);
  await mouse.click(...end);assert(!(await idle(p)).opened);
  assert.deepEqual(await messages(p),["Indigo","Wallpapers"]);
  await mouse.move(bounds.x+20,bounds.y+18);await mouse.down({button:"right"});
  await p.waitForSelector("#photoMenu:visible");
  const favorite=await center(row(p,"favorite"));
  await mouse.move(...favorite,{steps:4});await mouse.up({button:"right"});
  assert(!(await idle(p)).opened);
  assert.deepEqual(await messages(p),["Indigo","Wallpapers","favorite"]);
  await p.keyboard.down("Control");await mouse.click(x,y);await p.keyboard.up("Control");
  assert((await idle(p)).opened);
  assert.equal(await row(p,"favorite").locator("span").textContent(),"Unfavorite");
  await mouse.move(...await center(row(p,"tag")));
  await p.waitForSelector("#childMenu:visible");
  assert.equal(await row(p,"Indigo").getAttribute("aria-checked"),"true");
  await press("Escape");await idle(p);
  assert.equal(await p.getByRole("menu").count(),1);
  await mouse.click(bounds.x+12,bounds.y+14);assert(!(await idle(p)).opened);
  await p.locator("#trigger").click();await idle(p);
  await row(p,"trash").click();await idle(p);
  assert.equal(await p.locator("#dots").textContent(),"Undo");
  await p.locator("#trigger").click();await idle(p);
  assert.deepEqual(await messages(p),["Indigo","Wallpapers","favorite","trash","restore"]);
  await p.evaluate(()=>document.documentElement.dir="rtl");
  await press("Shift+F10");await idle(p);
  await press("ArrowDown");await press("ArrowLeft");await idle(p);
  assert.equal((await frame(p)).layout.sub.page,"albums");
  await press("ArrowRight");await idle(p);
  assert.equal((await frame(p)).layout.main.active,1);
  await mouse.click(...await center(row(p,"favorite")));await idle(p);
  assert.equal((await messages(p)).at(-1),"favorite");
  await p.evaluate(()=>{document.documentElement.dir="ltr";window.copied="";Object.defineProperty(navigator,"clipboard",
    {value:{writeText:async s=>window.copied=s},configurable:true})});
  await press("Shift+F10");await idle(p);await press("Meta+c");await idle(p);
  assert.equal(await p.evaluate(()=>window.copied),"Headlands.jpg");
  await press("Shift+F10");await idle(p);
  await press("f");assert(!(await idle(p)).opened);
  assert.equal((await messages(p)).at(-1),"favorite");
  await press("2");await idle(p);
  assert((await frame(p)).layout.sub.body.w>0);
  await mouse.click(bounds.x+10,bounds.y+12);
  assert(!(await idle(p)).opened);
  assert.equal((await messages(p)).at(-1),"favorite");
  await p.locator("#tune").click();await idle(p);
  await p.locator("#icons").selectOption({index:0});
  await p.locator("#row").fill("47");
  await p.locator("#finish input").nth(2).check();
  await p.locator("#copy").click();
  const code=await p.evaluate(()=>window.copied);
  assert(code.includes("material: .Tinted")&&code.includes("icons: false")&&code.includes("row: 47.0"));
  await p.locator("#reset").click();await idle(p);
  assert.equal(await p.locator("#row").inputValue(),"40");
  await press("Escape"); assert(await p.locator("#panel").isHidden());
  await p.locator(".proto-picker-replay").click();
  await p.waitForFunction(()=>!replay&&control.frame.opened&&!control.frame.moving);
  await p.evaluate(()=>{navigator.clipboard.writeText=async()=>{throw Error("Denied")}});
  await p.locator("#tune").click();
  await p.locator("#copy").click();
  const exported=await p.locator("#code").inputValue();
  assert(exported.startsWith("loomkit.Style {"));
  assert(await p.evaluate(()=>document.activeElement===document.getElementById("code")
    && document.activeElement.selectionEnd===document.activeElement.value.length));
  await close();
  console.log(gpu?"WebGPU":"Canvas","keyboard, RTL, submenu intent, pointer drag, undo, clipboard and style passed");
}

// What the hand notices: names, presses, press-drag-release, instant highlights and keys.
async function feel(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:gpu?"dark":"light"});
  const $=id=>p.locator("#"+id),mouse=p.mouse,press=k=>p.keyboard.press(k);
  const over=async el=>mouse.move(...await center(el));
  await idle(p);
  assert.equal(await p.locator("[title]").count(),0);
  // The first name waits, its neighbors do not.
  await over($("dark"));await p.waitForTimeout(250);assert(await $("tip").isHidden());
  await $("tip").waitFor();assert.equal(await $("tip").textContent(),"Dark appearance");
  await over($("tune"));assert.equal(await $("tip").textContent(),"Appearance & Physics");
  await mouse.down();assert(await $("tip").isHidden());await mouse.move(40,330);await mouse.up();
  assert(await $("panel").isHidden(),"sliding off a button lets go of it");
  await press("Escape");await raf(p);
  let f=await frame(p);assert(!f.opened&&!f.moving,"Escape lands at once");
  // A mouse opens the pull-down on the press. Letting go leaves it open.
  const trigger=$("trigger");
  await over(trigger);await mouse.down();
  f=await frame(p);assert(f.opened===false||f.held);
  await p.waitForFunction(()=>control.frame.opened&&control.frame.held);
  await mouse.up();f=await idle(p);assert(f.opened&&f.layout.main.active===-1);
  const peak=await p.evaluate(()=>{
    window.peak=0;const look=()=>{window.peak=Math.max(window.peak,control.frame.progress);requestAnimationFrame(look)};look();return 0;
  });
  await trigger.click();f=await idle(p);assert(!f.opened,"a second press closes it");
  // Press, drag, release picks in one motion, and the opening never overshoots.
  await over(trigger);await mouse.down();
  await p.waitForFunction(()=>control.frame.opened&&!control.frame.moving);
  await mouse.move(...await center(row(p,"favorite")),{steps:5});await mouse.up();
  assert(!(await idle(p)).opened);assert.deepEqual(await messages(p),["favorite"]);
  assert(peak===0&&await p.evaluate(()=>window.peak)<=1);
  // The highlight is under the pointer on the next frame.
  await press("1");await raf(p);
  f=await frame(p);assert(f.opened&&!f.moving&&f.progress===1,"keys open at once");
  for (const id of ["trash","copy","favorite"]) {
    await over(row(p,id));await raf(p);
    f=await frame(p);assert.equal(f.layout.main.pill,f.layout.main.rows.find(r=>r.item.id===id).y);
  }
  // A press that slides off an action picks nothing, and the menu stays.
  await mouse.down();await mouse.move(20,300);await mouse.up();
  assert((await idle(p)).opened);assert.deepEqual(await messages(p),["favorite"]);
  // The mouse lets it fade, and opening again turns it around midway.
  const turn=await p.evaluate(()=>new Promise(done=>{
    control.dispatch("close");let low=1;
    const look=()=>{const f=control.frame;low=Math.min(low,f.progress);
      if(!f.opened&&f.progress<.7&&f.progress>0){control.dispatch("center");done(f.progress);return}
      requestAnimationFrame(look)};requestAnimationFrame(look);
  }));
  await raf(p);f=await frame(p);assert(f.opened&&turn>0&&f.progress>=turn*.5,"turned around at "+turn);
  // Focus goes back to the trigger, its ring only after a key.
  await press("Escape");await raf(p);
  const ring=()=>trigger.evaluate(e=>getComputedStyle(e).outlineColor);
  assert.equal(await p.evaluate(()=>document.activeElement.id),"trigger");
  assert.equal(await ring(),"rgb(255, 255, 255)");assert(await $("tip").isHidden());
  await mouse.move(300,300);await mouse.move(310,310);
  assert.equal(await ring(),"rgba(0, 0, 0, 0)");
  await close();
  console.log(gpu?"WebGPU":"Canvas","names, slide-off, press-drag-release, highlight and keys at once passed");
}

async function phone(browser) {
  const {p,close}=await open(browser,false,{hasTouch:true,isMobile:true,viewport:{width:390,height:748}});
  await idle(p);await row(p,"album").tap();let f=await idle(p);
  assert.equal(f.layout.main.page,"albums");
  assert.equal(f.layout.sub.body.w,0);
  await p.locator("[data-back]").tap();await idle(p);
  assert.equal((await frame(p)).layout.main.page,"photo");
  await p.touchscreen.tap(14,173);assert(!(await idle(p)).opened);
  const client=await p.context().newCDPSession(p);
  const touch=(type,x,y)=>client.send("Input.dispatchTouchEvent",{type,touchPoints:x===undefined?[]:[{x,y}]});
  await touch("touchStart",72,200);await touch("touchMove",94,217);
  await touch("touchEnd");await idle(p);assert(!(await frame(p)).opened);
  await touch("touchStart",28,172);
  await p.waitForFunction(()=>control.frame.opened&&control.frame.held);
  await touch("touchEnd");f=await idle(p);
  assert(f.opened);assert.deepEqual(await messages(p),[]);
  await row(p,"album").tap();await idle(p);
  for (const [width,height] of [[844,390],[466,678],[678,466],[669,951],[951,669],[320,568]]) {
    await p.setViewportSize({width,height});f=await idle(p);
    assert.equal(f.layout.main.page,"albums");assert(f.layout.main.rows.every(r=>r.h>=44));
    const b=await p.locator("#photoMenu").boundingBox();
    assert(b.x>=0 && b.y>=0 && b.x+b.width<=width+.1 && b.y+b.height<=height+.1);
  }
  await row(p,"Postcards").tap();await idle(p);
  assert.deepEqual(await messages(p),["Postcards"]);
  await touch("touchStart",30,165);await p.waitForFunction(()=>control.frame.opened&&control.frame.held);
  await touch("touchCancel");assert(!(await idle(p)).opened);
  assert.deepEqual(await messages(p),["Postcards"]);
  await close();console.log("Touch long press, scroll cancellation, compact navigation and rotation passed");
}

async function segments(browser) {
  const {p,close}=await open(browser,false,{viewport:{width:950,height:670},reducedMotion:"reduce"},"","ContextMenu");
  for (const vertical of [true,false]) {
    await p.evaluate(vertical=>{
      const segments=vertical ? [new DOMRect(0,0,470,670),new DOMRect(480,0,470,670)] :
                                [new DOMRect(0,0,950,330),new DOMRect(0,340,950,330)];
      Object.defineProperty(window,"viewport",{configurable:true,value:{segments}});
    },vertical);
    for (const dir of ["ltr","rtl"]) {
      await p.evaluate(dir=>document.documentElement.dir=dir,dir);
      for (const far of [false,true]) {
        await p.mouse.click(far?916:22,far?569:108,{button:"right"});
        await idle(p);
        await row(p,"album").click();await idle(p);
        assert(await row(p,"Postcards").isVisible());
        for (const menu of await p.getByRole("menu").all()) {
          const b=await menu.boundingBox();
          if (vertical) assert(far?b.x>=480:b.x+b.width<=470);
          else assert(far?b.y>=340:b.y+b.height<=330);
        }
        await p.keyboard.press("Escape");await idle(p);
        await p.keyboard.press("Escape");await idle(p);
      }
    }
  }
  assert.deepEqual(await messages(p),[]);
  await close();console.log("Menus cleared both viewport segment boundaries in LTR and RTL");
}

async function optics(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:"light",reducedMotion:"reduce",viewport:{width:728,height:582}},"","ContextMenu");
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
      const band=[],rim=[],card=document.getElementById("photoMenu"),body=card.getBoundingClientRect();
      const elements=card.querySelectorAll("button>span,button>kbd");
      for (const el of elements) {
        const style=getComputedStyle(el),ink=style.color.match(/[\d.]+/g).map(Number);
        const alpha=(ink[3]??1)*Number(style.opacity);
        const r=el.getBoundingClientRect();
        for (let y=r.y+r.height/2-5;y<=r.y+r.height/2+5;y++) for (let x=r.x+1;x<=r.right-1;x++) {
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
  await p.addStyleTag({content:"#photoMenu :is(span,kbd) { -webkit-text-fill-color:transparent!important; text-shadow:none!important }"});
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
      await showPhoto(new File([await new Promise(done=>canvas.toBlob(done))],"sample.png",{type:"image/png"}));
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
  const [cpu,gpu]=await Promise.all([optics(browser,false),optics(browser,true)]);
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
    const only=process.argv[2],both=[false,true].filter(gpu=>!only||gpu===(only==="WebGPU"));
    await Promise.all([...both.flatMap(gpu=>[desktop(browser,gpu),feel(browser,gpu)]),phone(browser),segments(browser)]);
    await compare(browser);
  } finally { await browser.close() }
})().catch(e=>{console.error(e);process.exitCode=1});
