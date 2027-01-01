// Offline, using the actual Wasm payload and both bundled renderers.
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const url=name=>pathToFileURL(resolve(__dirname,"../../../build/color-picker",name+".html")).href;
async function open(browser,gpu,options={},query="",doc=gpu?"ColorPicker":"Inline") {
  const context=await browser.newContext({offline:true,viewport:{width:728,height:640},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const p=await context.newPage(),errors=[];
  p.setDefaultTimeout(8000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("console",m=>{if(m.type()==="error")errors.push(m.text())});
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  await p.goto(url(doc)+query);
  await p.waitForSelector(".iris");
  if (gpu) await p.waitForSelector("[data-gpu] canvas:visible");
  await p.evaluate(()=>{
    window.changes=[];
    window.inputs=[];
    stage.addEventListener("colorinput",e=>inputs.push(e.detail));
    stage.addEventListener("colorchange",e=>changes.push(e.detail));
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
const button=(p,id)=>p.locator('.iris [data-id="'+id+'"]');
async function optics(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:"light",reducedMotion:"reduce",viewport:{width:728,height:640}},"","ColorPicker");
  // Leave the button fills and glass in the screenshot.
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
      const band=[],rim=[],card=document.querySelector(".iris"),body=card.getBoundingClientRect();
      const elements=card.querySelectorAll(".code,.number,.format-name,.ratio,.grade");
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
  await p.addStyleTag({content:".iris :is(span,kbd) { -webkit-text-fill-color:transparent!important; text-shadow:none!important }"});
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
    assert.equal(await p.locator("#stage canvas.spectrum:visible").evaluate(c=>!!c.getContext("2d")),!gpu);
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

async function pixels(p,points) {
  const base64=(await p.screenshot()).toString("base64");
  return p.evaluate(async({base64,points})=>{
    const photo=new Image();
    photo.src="data:image/png;base64,"+base64;
    await photo.decode();
    const canvas=document.createElement("canvas"),w=canvas.width=photo.width;
    canvas.height=photo.height;
    const ctx=canvas.getContext("2d");ctx.drawImage(photo,0,0);
    const bytes=ctx.getImageData(0,0,w,canvas.height).data;
    return points.map(([x,y])=>{
      const i=4*(Math.floor(y)*w+Math.floor(x));
      return Array.from(bytes.subarray(i,i+3));
    });
  },{base64,points});
}
const color=n=>[n>>>24,(n>>>16)&255,(n>>>8)&255];
const delta=(a,b)=>Math.max(...a.map((v,i)=>Math.abs(b[i]-v)));
async function spectrum(browser,gpu) {
  const {p,close}=await open(browser,gpu,{colorScheme:"light",reducedMotion:"reduce"});
  const orig=await idle(p);
  const rect=await button(p,"field").boundingBox();
  const sample=(x,y)=>[rect.x+rect.width*x,rect.y+rect.height*y];
  const at=sample(.46,.43);
  const h=orig.sample.hue/60;
  const stop=[Math.abs(h-3)-1,2-Math.abs(h-2),2-Math.abs(h-4)].map(n=>Math.max(0,Math.min(1,n)));
  const values=[],points=[];
  for (let j=1;j<=10;j++) for (let i=1;i<=21;i++) {
    const [x,y]=sample(i/22,j/11);
    if (Math.hypot(x-rect.x-orig.sample.saturation*rect.width,y-rect.y-(1-orig.sample.value)*rect.height)<36) continue;
    const s=(Math.floor(x)+.5-rect.x)/rect.width, v=1-(Math.floor(y)+.5-rect.y)/rect.height;
    points.push([x,y]);values.push(stop.map(c=>Math.round((1-s+s*c)*v*255)));
  }
  const initial=await pixels(p,points);
  const error=Math.max(...initial.map((v,i)=>delta(v,values[i])));
  assert(error<=3,"spectrum max sRGB byte error "+error);
  const radial=Array.from({length:75},(_,i)=>[at[0]+i-37,at[1]]);
  const openField=await pixels(p,radial);
  await p.mouse.move(...at);await p.mouse.down();
  await raf(p);
  let held=await frame(p);
  assert(!held.moving && held.held==="field" && held.radius===28);
  assert(Math.abs(held.center.x-held.layout.field.x-rect.width*.46)<.01);
  const lens=await pixels(p,radial);
  assert(delta(lens[37],color(held.rgba))<=3,"sample at the center of the loupe");
  assert(Math.min(...lens[63])>213 && Math.min(...lens[11])>213,"both lens edges have a specular rim");
  assert(delta(lens[49],lens[37])<delta(openField[49],openField[37]),"the loupe magnifies the gradient");
  await p.mouse.move(rect.x-10,rect.y+rect.height+5);
  await raf(p);
  held=await frame(p);
  assert(held.sample.saturation===0 && held.sample.value===0);
  await p.keyboard.press("Escape");await p.mouse.up();
  const restored=await idle(p);
  assert.equal(restored.rgba,orig.rgba);assert.equal(restored.revision,0);
  const b=await p.locator(".iris").boundingBox();
  for (const [id,row,max,axis] of [["hue",orig.hue,360,"hue"],["opacity",orig.opacity,1,"alpha"]]) {
    const y=b.y+row.y+row.h/2;
    await p.mouse.move(b.x+row.x+2,y);await p.mouse.down();
    await p.mouse.move(b.x+row.x-5,y);
    await raf(p);assert.equal((await frame(p)).sample[axis],0);
    await p.mouse.move(b.x+row.x+row.w+5,y);await p.mouse.up();
    assert.equal((await idle(p)).sample[axis],max,id);
  }
  console.log(gpu?"WebGPU":"Canvas",points.length,"spectrum samples, max byte error",error,"loupe and rails passed");
  await close();
  return lens;
}
async function gradients(browser) {
  const cpu=await spectrum(browser,false),gpu=await spectrum(browser,true);
  const interior=cpu.slice(12,-12).map((v,i)=>delta(v,gpu[12+i]));
  assert(Math.max(...interior)<=3,"loupe parity "+Math.max(...interior));
}

async function desktop(browser,gpu) {
  const {p,close}=await open(browser,gpu,{deviceScaleFactor:2,colorScheme:gpu?"dark":"light"});
  const press=k=>p.keyboard.press(k);
  const click=async id=>{await button(p,id).click();return idle(p)};
  const slider=name=>p.getByRole("slider",{name,exact:true});
  const start=await idle(p);
  assert.equal(start.rgba,0x7752e8ff);
  assert.equal(await p.getByRole("slider").count(),4);
  assert.equal(await p.locator(".spectrum:visible").getAttribute("data-engine"),gpu?"gpu":"cpu");
  await p.evaluate(()=>{window.copied=[];Object.defineProperty(navigator,"clipboard",{configurable:true,
    value:{writeText:async value=>copied.push(value)}})});
  for (const name of ["HEX","RGB","OKLCH"]) {
    const f=await click("copy");
    assert.equal(f.readout.name,name);assert.equal(await p.evaluate(()=>copied.at(-1)),f.readout.css);
    await click("format");
  }
  await slider("Saturation").focus();
  await press("Home");await press("Shift+ArrowRight");await press("ArrowDown");
  let f=await idle(p);
  assert(Math.abs(f.sample.saturation-.1)<.001 && f.sample.value<start.sample.value);
  await slider("Hue").focus();
  await press("End");await press("ArrowLeft");
  assert.equal((await idle(p)).sample.hue,359);
  await slider("Opacity").focus();await press("Home");
  f=await idle(p);assert.equal(f.sample.alpha,0);
  // The controls stay legible even when the ink itself is invisible.
  const paper=await p.locator(".iris .paper").evaluateAll(items=>items.map(el=>{
    const style=getComputedStyle(el);
    return [style.color,style.backgroundColor];
  }));
  const white="rgb(255, 255, 255)",black="rgb(0, 0, 0)";
  assert.deepEqual(paper,[[black,white],[white,black]]);
  await click("white");
  assert.equal(await p.locator(".iris .letter").evaluate(el=>getComputedStyle(el).color),white);
  await click("white");
  await press("Control+z");
  assert.equal((await idle(p)).sample.alpha,1);
  const paste=async text=>p.evaluate(text=>{
    const data=new DataTransfer();data.setData("text/plain",text);
    return document.dispatchEvent(new ClipboardEvent("paste",{clipboardData:data,cancelable:true}));
  },text);
  assert(await paste("hello"));assert(!await paste("#fffe"));
  f=await idle(p);assert.equal(f.rgba,0xffffffee);
  assert.equal((await click("white")).fit,"Adjust to AA");
  assert.equal(await p.getByRole("slider").count(),2);
  assert.equal((await click("fit")).white.grade,"AA");
  assert.equal((await click("fit")).white.grade,"AAA");
  assert.equal((await click("fit")).mode,0);
  assert.equal((await click("black")).mode,2);
  await press("Escape");assert.equal((await idle(p)).mode,0);
  await click("swatch-1");await click("swatch-2");
  f=await click("tray");
  assert(f.history && f.targets.find(t=>t.id==="swatch-1").color===0xffa321ff);
  assert.equal((await click("swatch-1")).rgba,0xffa321ff);
  await press("Control+c");assert.equal(await p.evaluate(()=>copied.at(-1)),"#FFA321");
  await p.locator(".proto-picker-replay").click();
  assert.equal((await idle(p)).rgba,start.rgba);
  await p.locator("#tune").click();
  await p.locator('#finish input[value="1"]').check();
  assert.equal(await p.locator("#blur").inputValue(),"9");
  await p.locator("#loupe").focus();await press("End");
  await p.locator("#copy").click();
  assert.match(await p.evaluate(()=>copied.at(-1)),/material: .Regular[\s\S]+loupe: 68.0/);
  await p.locator("#reset").click();
  await press("Escape");assert(await p.locator("#panel").isHidden());
  await p.evaluate(()=>{navigator.clipboard.writeText=async()=>{throw new Error("blocked")}});
  await click("copy");
  assert(await p.locator("#code").isVisible());
  assert.equal(await p.locator("#code").inputValue(),"#7752E8");
  await press("Escape");
  await p.locator("#file").setInputFiles(resolve(__dirname,"../../../examples/records/covers/hinterland.png"));
  await p.waitForFunction(()=>art.src.startsWith("blob:") && art.complete && !document.getElementById("restore").hidden);
  await p.locator("#restore").click();
  await p.waitForFunction(()=>art.src===initialPhoto && art.complete);
  if (gpu) {
    await p.waitForSelector("[data-gpu] canvas:visible");
    await p.evaluate(()=>fallback());
    await p.waitForSelector(".spectrum[data-engine=cpu]:visible");
    assert.equal((await idle(p)).rgba,start.rgba);
  }
  await p.evaluate(()=>{control.close();control.close()});
  assert.equal(await p.locator("#stage canvas").count(),0);
  await close();
  console.log(gpu?"WebGPU":"Canvas","copy, paste, keyboard, undo, fit, history, style, image import, fallback and cleanup passed");
}

async function desktops(browser) {
  await desktop(browser,false);await desktop(browser,true);
}

// Only the generated module and stylesheet are present. No demo globals,
// element IDs, toolbar, page reset or network connection.
async function standalone(browser) {
  const dir=resolve(__dirname,"../../../build/color-picker");
  const p=await browser.newPage({offline:true,viewport:{width:810,height:590}});
  p.setDefaultTimeout(5000);
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  await p.setContent('<main style="display:flex">'+
    '<div style="position:relative;width:390px;height:550px"><section class="iris" aria-label="Color"></section></div>'.repeat(2)+'</main>');
  await p.addStyleTag({content:readFileSync(resolve(dir,"Iris.css"),"utf8")});
  await p.evaluate(async source=>{
    const url=URL.createObjectURL(new Blob([source],{type:"text/javascript"}));
    const {createIris,mountIris}=await import(url);
    URL.revokeObjectURL(url);
    const image=new Image();
    image.src=document.createElement("canvas").toDataURL();
    await image.decode();
    window.copies=[];window.commits=[];
    window.pickers=[...document.querySelectorAll("main > div")].map((stage,i)=>{
      const model=createIris(i?0x00ff00ff:0xff0000ff);
      model.configure({radius:i?18:99});
      model.swatches([0x347aecff,0x6742aa80]);
      return mountIris(stage,model,{
        backdrop:()=>({image,left:0,top:0,width:innerWidth,height:innerHeight}),
        copy:text=>copies.push([i,text]), change:rgba=>commits.push([i,rgba])
      });
    });
  },readFileSync(resolve(dir,"Iris.mjs"),"utf8"));
  const cards=p.locator(".iris");
  await p.waitForSelector(".iris-stage .spectrum:visible");
  assert.deepEqual(await cards.evaluateAll(a=>a.map(c=>c.style.borderRadius)),["44px","18px"]);
  const first=cards.nth(0),second=cards.nth(1);
  await first.locator(".swatch").last().click();
  await first.locator(".copy").click();await second.locator(".copy").click();
  assert.deepEqual(await p.evaluate(()=>copies),[[0,"#6742AA80"],[1,"#00FF00"]]);
  assert.deepEqual(await p.evaluate(()=>commits),[[0,0x6742aa80]]);
  await p.evaluate(()=>pickers[0].close());
  await second.locator(".field").click();await raf(p);
  assert.equal(await p.evaluate(()=>commits[1][0]),1);
  await p.evaluate(()=>pickers[1].close());
  assert.equal(await p.locator("canvas,.iris-stage,[data-id]").count(),0);
  assert.deepEqual(errors,[]);
  await p.close();
  console.log("Two independent module embeds passed without demo HTML, scripts or styles");
}

async function phone(browser) {
  const {p,close}=await open(browser,true,{viewport:{width:390,height:844},isMobile:true,hasTouch:true,
    deviceScaleFactor:3,reducedMotion:"reduce"},"","ColorPicker");
  const start=await idle(p);
  const session=await p.context().newCDPSession(p);
  const touch=async(type,...touchPoints)=>{await session.send("Input.dispatchTouchEvent",{type,touchPoints});await raf(p)};
  const [x,y]=await center(button(p,"field"));
  await touch("touchStart",{x,y});
  await touch("touchMove",{x:x+40,y:y+20});
  let f=await frame(p);
  assert.equal(f.held,"field");assert(!f.moving && f.rgba!==start.rgba);
  await touch("touchCancel");
  assert.equal((await idle(p)).rgba,start.rgba);
  assert.equal(await p.evaluate(()=>changes.length),0);
  await touch("touchStart",{x,y});
  await touch("touchMove",{x:x+42,y:y+30});
  await touch("touchEnd");
  const committed=await idle(p);
  assert.equal(await p.evaluate(()=>inputs.at(-1)),committed.rgba);
  assert.deepEqual(await p.evaluate(()=>changes),[committed.rgba]);
  await touch("touchStart",{x,y});
  await touch("touchStart",{x,y},{x:x+20,y:y+8});
  await touch("touchEnd");
  assert.equal((await idle(p)).rgba,committed.rgba);
  for (const [width,height] of [[852,393],[320,568],[390,844],[270,592],[218,509],[568,320]]) {
    await p.setViewportSize({width,height});
    f=await idle(p);
    assert.equal(f.rgba,committed.rgba);assert.equal(f.layout.wide,width>height);
    assert(f.targets.some(t=>t.id==="black") && f.targets.some(t=>t.id==="tray"));
    for (const el of await p.locator(".iris [data-id]").all()) {
      const b=await el.boundingBox();
      assert(b.width>=43.99 && b.height>=43.99 && b.x>=0 && b.y>=0 && b.x+b.width<=width+.1 && b.y+b.height<=height+.1,JSON.stringify([width,height,await el.getAttribute("data-id"),b]));
    }
    for (let i=0;i<3;i++) {
      await button(p,"format").tap();await idle(p);
      const valid=await p.evaluate(()=>{
        const header=document.querySelector(".iris .copy").getBoundingClientRect();
        return [...document.querySelectorAll(".iris .copy > *")].every(el=>{
          const r=el.getBoundingClientRect();
          return !r.width || (r.left>=header.x && r.right<=header.right+.5 && r.top>=header.y && r.bottom<=header.bottom+.5);
        });
      });
      assert(valid,"header overflow at "+width+" in "+(await frame(p)).readout.name);
    }
  }
  await close();console.log("Touch, cancellation, single commits, rotation, narrow readouts and 44-point hit areas passed");
}

async function segments(browser) {
  const {p,close}=await open(browser,false,{viewport:{width:950,height:670},reducedMotion:"reduce"},"","ColorPicker");
  for(const vertical of [true,false]) for(const dir of ["ltr","rtl"]) {
    await p.evaluate(({vertical,dir})=>{
      const segments=vertical?[new DOMRect(0,0,470,670),new DOMRect(480,0,470,670)]:
        [new DOMRect(0,0,950,330),new DOMRect(0,340,950,330)];
      Object.defineProperty(window,"viewport",{configurable:true,value:{segments}});
      document.documentElement.dir=dir;present(0);
    },{vertical,dir});
    await idle(p);
    const b=await p.locator(".iris").boundingBox();
    if (vertical) assert(dir==="rtl"?b.x>=480:b.x+b.width<=470);
    else assert(b.y+b.height<=330);
    const r=await button(p,"field").boundingBox();
    await p.mouse.click(r.x+r.width*.24,r.y+r.height*.36);
    const f=await idle(p);
    assert(Math.abs(f.sample.saturation-(dir==="rtl"?.76:.24))<.005);
    assert(Math.abs(f.sample.value-.64)<.005);
  }
  await close();console.log("Both fold directions keep Iris clear of the hinge in LTR and RTL");
}

(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try {
    await standalone(browser);
    await compare(browser);
    await gradients(browser);
    await desktops(browser);
    await phone(browser);
    await segments(browser);
  } finally { await browser.close() }
})().catch(e=>{console.error(e);process.exitCode=1});
