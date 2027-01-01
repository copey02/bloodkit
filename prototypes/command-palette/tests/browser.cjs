// Offline, using the actual Wasm payload and both bundled renderers.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const url=name=>pathToFileURL(resolve(__dirname,"../../../build/command-palette",name+".html")).href;
async function open(browser,gpu,options={},query="",doc=gpu?"CommandPalette":"Inline") {
  const context=await browser.newContext({offline:true,viewport:{width:728,height:640},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const p=await context.newPage(),errors=[];
  p.setDefaultTimeout(8000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await p.goto(url(doc)+query);
  await p.waitForSelector("#palette");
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
  await p.waitForFunction(()=>!control.frame.moving && !control.frame.pressed);
  return frame(p);
}
const center=async el=>{
  const b=await el.boundingBox();
  return [b.x+b.width/2,b.y+b.height/2];
};
const messages=p=>p.evaluate(()=>changes.map(c=>c.id));
async function optics(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:"light",reducedMotion:"reduce",viewport:{width:728,height:640}},"","CommandPalette");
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
      const band=[],rim=[],card=document.getElementById("palette"),body=card.getBoundingClientRect();
      const elements=card.querySelectorAll(".label,.heading,kbd:not(:has(svg)),footer button > span");
      for (const el of elements) {
        if (!el.offsetWidth) continue;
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
  await p.addStyleTag({content:"#palette :is(span,kbd) { -webkit-text-fill-color:transparent!important; text-shadow:none!important }"});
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
    if (kind!=="print") {
      // Each new file has the same name. Its thumbnail must follow the image.
      assert(await p.locator('[data-id="custom"] img').evaluate(img=>img.src===art.src));
    }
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
async function desktop(browser,gpu) {
  const {p,close}=await open(browser,gpu,{deviceScaleFactor:2, colorScheme:gpu?"dark":"light"});
  const press=k=>p.keyboard.press(k);
  const selected=()=>p.locator('[aria-selected=true]').getAttribute("data-id");
  const row=id=>p.locator('[role=option][data-id="'+id+'"]');
  const input=p.getByRole("combobox");
  await idle(p);
  assert(await input.evaluate(e=>document.activeElement===e));
  await press("Control+k");await press("Control+k");
  assert((await idle(p)).opened);
  assert(await input.evaluate(e=>document.activeElement===e));
  assert.equal(await p.getByRole("option").count(),7);
  assert.equal(await p.getByRole("group").count(),3);
  assert.equal(await p.locator("#results img").count(),3);
  await press("Tab");await idle(p);assert.equal(await selected(),"headlands");
  await press("Shift+Tab");await idle(p);assert.equal(await selected(),"open");
  await press("ArrowUp");await idle(p);assert.equal(await selected(),"copy");
  await press("ArrowDown");await idle(p);assert.equal(await selected(),"open");
  await input.fill("nt");await idle(p);
  assert.deepEqual(await p.locator("mark").allTextContents(),["n","t","N","t"]);
  await press("ArrowDown");await idle(p);
  assert.equal(await selected(),"night");
  assert.equal(await input.getAttribute("aria-activedescendant"),await row("night").getAttribute("id"));
  await press("Enter");await idle(p);
  assert.deepEqual(await messages(p),["night"]);
  assert(await p.evaluate(()=>document.activeElement===trigger && art.src===pictures.night));
  await press("Control+k");await idle(p);
  assert.equal(await input.inputValue(),"");
  assert.equal(await row("night").getAttribute("aria-current"),"true");
  await input.fill("nothing here");await idle(p);
  assert(await p.locator("#empty").isVisible());
  assert.equal(await input.getAttribute("aria-activedescendant"),null);
  await press("Enter");assert((await idle(p)).opened);
  await p.locator("#clear").click();await idle(p);assert.equal(await input.inputValue(),"");
  await input.evaluate(e=>{
    e.dispatchEvent(new CompositionEvent("compositionstart",{bubbles:true}));
    e.value="ini"; e.dispatchEvent(new InputEvent("input",{bubbles:true,isComposing:true}));
    e.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,isComposing:true}));
  });
  assert.equal((await idle(p)).query,"");
  assert.equal(await input.inputValue(),"ini");
  await input.evaluate(e=>{
    e.value="glass"; e.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true}));
  });
  assert.equal((await idle(p)).count,1);
  await press("Escape");await idle(p);assert.deepEqual(await messages(p),["night"]);
  await p.locator("#trigger").click();await idle(p);
  await row("tide").hover();await idle(p);assert.equal(await selected(),"tide");
  const xy=await center(row("tide"));
  await p.mouse.down();
  await p.mouse.move(xy[0]+18,xy[1]);await p.mouse.move(...xy);await p.mouse.up();
  assert((await idle(p)).opened && (await messages(p)).length===1);
  await row("tide").click();assert(!(await idle(p)).opened);
  assert.deepEqual(await messages(p),["night","tide"]);
  await press("Control+Shift+f");await idle(p);
  await press("Control+k");await idle(p);
  assert.equal(await row("tide").locator(".detail").textContent(),"Favorite");
  await p.mouse.click(15,383);assert(!(await idle(p)).opened);
  await p.locator(".proto-picker-item").nth(1).click();await idle(p);
  assert.equal(await input.inputValue(),"nt");
  await p.locator(".proto-picker-replay").click();
  await p.waitForFunction(()=>control.frame.opened && !control.frame.moving && control.frame.query==="nt");
  await p.locator("#tune").click();await idle(p);
  await p.locator("#finish label").nth(1).click();
  await p.locator("#icons").selectOption({label:"Off"});
  await p.locator("#row").fill("57");
  assert.equal((await idle(p)).row,57);
  assert.equal(await p.locator("#results .glyph").count(),0);
  const code=await p.locator("#code").inputValue();
  assert(code.includes("palette.Style") && code.includes(".Regular") && code.includes("row: 57.0"));
  await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{value:undefined}));
  await p.locator("#copy").click();await idle(p);
  const selectedText=()=>p.locator("#code").evaluate(e=>document.activeElement===e
    ? e.value.slice(e.selectionStart,e.selectionEnd) : "");
  assert.equal(await selectedText(),code);
  await p.locator("#reset").click();await idle(p);
  await press("Escape");await idle(p);
  assert(await p.locator("#panel").isHidden());
  await p.locator("#file").setInputFiles(resolve(__dirname,"../../../examples/records/covers/hinterland.png"));
  await p.waitForFunction(()=>control.frame?.rows.some(r=>r.item.id==="custom"));await idle(p);
  assert.equal(await row("custom").locator(".label").textContent(),"hinterland.png");
  await p.locator("#restore").click(); await idle(p);
  assert(await p.evaluate(()=>art.src===initialPhoto));
  assert.deepEqual(await messages(p),["night","tide","favorite","headlands"]);
  await press("Control+Shift+c");await idle(p);
  assert.equal(await selectedText(),"Headlands.jpg");
  assert.equal((await messages(p)).at(-1),"copy");
  if (gpu) {
    await p.evaluate(()=>fallback());await idle(p);
    assert.equal(await p.locator("#backend").textContent(),"Blood Wasm · Canvas");
    assert.equal(await p.locator("#stage canvas:visible").count(),1);
  }
  await close();console.log(gpu?"WebGPU":"Canvas","keyboard, pointer, IME, file images, style and cleanup passed");
}

async function phone(browser) {
  const {p,close}=await open(browser,false,{viewport:{width:390,height:640},isMobile:true,hasTouch:true,
    reducedMotion:"reduce"},"","CommandPalette");
  const f=await idle(p);
  assert.equal(f.rows.length,7);
  assert(await p.evaluate(()=>document.activeElement!==$("query")));
  for(const option of await p.getByRole("option").all()) assert((await option.boundingBox()).height>=44);
  await p.locator('[data-id="night"]').tap();assert(!(await idle(p)).opened);
  assert.deepEqual(await messages(p),["night"]);
  await p.locator("#trigger").tap();await idle(p);
  await p.setViewportSize({width:320,height:450});
  const first=(await idle(p)).rows[0].index;
  const client=await p.context().newCDPSession(p);
  const [x,y]=await center(p.getByRole("option").nth(1));
  for(const [type,dy] of [["touchStart",0],["touchMove",45],["touchMove",82],["touchEnd",82]]) {
    const touchPoints=type==="touchEnd"?[]:[{x,y:y-dy}];
    await client.send("Input.dispatchTouchEvent",{type,touchPoints});await raf(p);
  }
  const next=await idle(p);
  assert(next.opened && next.rows[0].index>first);
  assert.deepEqual(await messages(p),["night"]);
  await p.setViewportSize({width:390,height:720});
  const restored=await idle(p);
  assert.equal(restored.active,next.active);
  assert.equal(restored.rows.length,7);
  await p.locator("#query").tap();await p.locator("#query").fill("fav");
  assert.equal((await idle(p)).count,1);
  await p.locator("#run").tap();await idle(p);
  assert.deepEqual(await messages(p),["night","favorite"]);
  await p.setViewportSize({width:740,height:320});await p.locator("#trigger").tap();await idle(p);
  await p.locator("#group").tap();await idle(p);
  assert.equal(await p.locator('[aria-selected=true]').getAttribute("data-id"),"headlands");
  await close();console.log("Touch, swipe cancellation, reduced motion and rotation passed");
}

async function segments(browser) {
  const {p,close}=await open(browser,false,{viewport:{width:950,height:670},reducedMotion:"reduce"},"","CommandPalette");
  for(const vertical of [true,false]) for(const dir of ["ltr","rtl"]) {
    await p.evaluate(({vertical,dir})=>{
      const segments=vertical?[new DOMRect(0,0,470,670),new DOMRect(480,0,470,670)]:
        [new DOMRect(0,0,950,330),new DOMRect(0,340,950,330)];
      Object.defineProperty(window,"viewport",{configurable:true,value:{segments}});
      document.documentElement.dir=dir;present(0);
    },{vertical,dir});
    await idle(p);
    const b=await p.locator("#palette").boundingBox();
    if (vertical) assert(dir==="rtl"?b.x>=480:b.x+b.width<=470);
    else assert(b.y+b.height<=330);
    await p.locator('[data-id="style"]').hover();await idle(p);
    assert.equal(await p.locator("[aria-selected=true]").getAttribute("data-id"),"style");
  }
  assert.deepEqual(await messages(p),[]);
  await close();console.log("Both folds clear the palette in LTR and RTL");
}

(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try {
    await compare(browser);
    await desktop(browser,false);
    await desktop(browser,true);
    await phone(browser);
    await segments(browser);
  } finally { await browser.close() }
})().catch(e=>{console.error(e);process.exitCode=1});
