// Optional offline integration suite. Requires Playwright and installed Chrome.
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const pageURL=name=>pathToFileURL(resolve(__dirname,"../../../build/glass-toast",name+".html")).href;

async function open(browser,gpu,options={},query=""){
  const context=await browser.newContext({offline:true,viewport:{width:728,height:532},...options});
  if (!gpu) await context.addInitScript(()=>Object.defineProperty(navigator,"gpu",{value:undefined}));
  const page=await context.newPage(), errors=[];
  page.setDefaultTimeout(5000);
  page.on("pageerror",e=>errors.push(e.message));
  page.on("console",m=>{if (m.type()==="error") errors.push(m.text())});
  page.on("request",r=>{if (/^https?:/.test(r.url())) errors.push(r.url())});
  await page.goto(pageURL(gpu?"Toast":"Inline")+query);
  await page.waitForFunction(()=>control.frame?.cards.at(-1)?.interactive&&!control.frame.moving);
  if (gpu) await page.waitForSelector("[data-gpu] canvas");
  return {page,async close(){await context.close(); assert.deepEqual(errors,[])}};
}
const frame=page=>page.evaluate(()=>control.frame);
const idle=page=>page.waitForFunction(()=>!control.frame.held&&!control.frame.moving);
const wait=async(page,title)=>page.waitForFunction(s=>control.frame.cards.some(c=>c.interactive && c.mix===1 && c.title===s),title);
const near=(n,v)=>assert.ok(Math.abs(n-v)<.1,n+" != "+v);
async function desktop(browser,gpu){
  const {page:p,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark",deviceScaleFactor:2});
  const press=k=>p.keyboard.press(k), mouse=p.mouse, action=p.locator(".action:visible").last();
  const $=id=>p.locator("#"+id);
  const saved=(await frame(p)).cards.at(-1);
  const density=()=>p.locator(".toast[data-ready] canvas").last().evaluate(c=>c.width/c.clientWidth);
  near(await density(),2);
  assert.ok(saved.w>220 && saved.action==="Undo" && saved.radius===saved.h/2);
  assert.equal(await $("live").textContent(),"Saved to Library");
  await action.click();
  await wait(p,"Save undone"); assert.equal((await frame(p)).saved,false);
  await press("3");
  await wait(p,"Sending photo…");
  const loading=(await frame(p)).cards.at(-1);
  await wait(p,"Send failed");
  assert.equal((await frame(p)).cards.at(-1).id,loading.id);
  await action.click();
  await wait(p,"Sending photo…"); await wait(p,"Photo sent");
  assert.equal((await frame(p)).cards.at(-1).id,loading.id);
  await mouse.move(32,164);
  await p.waitForFunction(()=>control.frame.next>0 && !control.frame.moving);
  await p.waitForTimeout(650);
  const exit=await p.evaluate(()=>new Promise(resolve=>{
    dispatchEvent(new PointerEvent("pointerdown"));control.dismiss();
    requestAnimationFrame(()=>resolve(control.frame.cards.at(-1)));
  }));
  assert.ok(exit?.closing && exit.opacity>0, "idle time must not swallow the exit");
  await p.waitForFunction(()=>control.frame.cards.length===0);
  await press("4");
  await p.waitForFunction(()=>control.frame.count===3 && !control.frame.moving);
  const front=(await frame(p)).cards.at(-1);
  await p.waitForTimeout(650);
  await mouse.move(front.x,front.y);
  await p.waitForFunction(()=>control.frame.expanded&&!control.frame.moving);
  assert.ok((await frame(p)).cards.every(c=>c.interactive));
  assert.ok((await frame(p)).cards.at(-1).progress>front.progress+.1, "charge idle time before pausing");
  for (const y of [front.y+30,front.y+60,front.y+90,front.y+120]) {
    await mouse.move(front.x,y);
    assert.ok((await frame(p)).expanded);
  }
  await mouse.move(30,180);
  await p.waitForFunction(()=>!control.frame.expanded&&!control.frame.moving);
  await press("1");
  await p.waitForFunction(id=>control.frame.cards.at(-1)?.id!==id && control.frame.count===1 && !control.frame.moving,front.id);
  await wait(p,"Saved to Library");
  await mouse.move(saved.x,saved.y); await mouse.down();
  await mouse.move(saved.x+32,saved.y+4);
  await p.waitForFunction(()=>control.frame.held && control.frame.cards.at(-1).br>0);
  near((await frame(p)).cards.at(-1).x,saved.x+32);
  near(await density(),gpu?2:1.25);
  await p.waitForTimeout(130);
  await mouse.up(); await idle(p);
  near(await density(),2);
  near((await frame(p)).cards.at(-1).x,saved.x);
  await mouse.down(); await mouse.move(saved.x+168,saved.y); await mouse.up();
  await p.waitForFunction(()=>control.frame.cards.length===0);
  await $("tune").click(); await wait(p,"Saved to Library");
  for (const [name,blur,tint] of [["Regular","9","0.2"],["Tinted","4","0.28"],["Clear","1.5","0.05"]]) {
    await p.getByRole("radio",{name,exact:true}).check();
    assert.equal(await $("blur").inputValue(),blur);
    assert.equal(await $("tint").inputValue(),tint);
    assert.ok((await $("code").inputValue()).includes("material: ."+name));
  }
  await $("tint").fill("0");
  await $("blur").fill("0");
  assert.match(await $("code").inputValue(),/tint: 0\.0, blur: 0\.0/);
  await $("shape").selectOption({index:1});
  for (let i=0;i<6;i++) {
    await $("origin"+i).check();
    await p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>done())));
    await p.waitForFunction(i=>style.origin===i && control.frame.cards.at(-1)?.interactive && !control.frame.moving &&
      (control.frame.cards.at(-1).y<200)===(i<3),i);
    const c=(await frame(p)).cards.at(-1), box=await $("notices").boundingBox();
    near(c.radius,c.h*.3);
    near(c.x,[24+c.w/2,box.width/2,box.width-24-c.w/2][i%3]);
    assert.ok(c.x+c.w/2<(await $("panel").boundingBox()).x);
  }
  await $("accent").fill("#ffffff");
  assert.equal(await $("notices").evaluate(el=>el.style.getPropertyValue("--check")),"black");
  await $("accent").fill("#101020");
  assert.equal(await $("notices").evaluate(el=>el.style.getPropertyValue("--check")),"white");
  await $("liquid").fill(".35"); await $("blur").fill("7.5");
  assert.match(await $("code").inputValue(),/origin: .BottomTrailing, shape: .Rounded/);
  assert.match(await $("code").inputValue(),/liquid: 0.35/);
  await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{value:undefined}));
  await $("copy").click(); await $("code").waitFor({state:"visible"});
  assert.ok(await $("code").evaluate(el=>el.selectionEnd===el.value.length && el.selectionStart===0));
  await $("reset").click(); await $("tune").click(); await idle(p);
  await $("dark").click();
  assert.equal(await $("dark").getAttribute("aria-pressed"),gpu?"true":"false");
  await $("file").setInputFiles(resolve(__dirname,"../../composer/Headlands.jpg"));
  await $("restore").waitFor({state:"visible"});
  await $("restore").click(); await $("restore").waitFor({state:"hidden"});
  if (gpu) await p.waitForSelector("[data-gpu] canvas");
  await p.locator(".dismiss:visible").last().focus();
  await p.waitForFunction(()=>control.frame.paused);
  await press("Enter"); await p.waitForFunction(()=>!control.frame.cards.length);
  await press("r"); await wait(p,"Saved to Library"); await idle(p);
  assert.equal(await p.locator(".toast .label .current").last().evaluate(el=>el.scrollWidth<=el.clientWidth),true);
  await close();
  console.log((gpu?"WebGPU":"Canvas")+" desktop, gestures, stack, retry, style copy and photo replacement passed");
}

// Force the same foreground on each end of a gray ramp. The old label mask
// flattened the darker or brighter half and left a stripe on a uniform face.
async function response(page,gpu) {
  const cases=await page.evaluate(async useGPU=>{
    const errors=[],engine=useGPU?await webGPU(e=>errors.push(String(e))):canvasGlass();
    const source=document.createElement("canvas"),card=document.createElement("canvas");
    const w=source.width=641,h=source.height=349;
    const g=source.getContext("2d",{willReadFrequently:true});
    const pose={x:160,y:87,w:288,h:118,radius:24,tension:0,bx:160,by:87,br:0,opacity:1};
    const result=[];
    for(const flat of [false,true]) {
      const ramp=g.createLinearGradient(45,0,w-45,0);
      ramp.addColorStop(0,"black");ramp.addColorStop(1,"white");
      g.fillStyle=flat?"#767676":ramp;
      g.fillRect(0,0,w,h);
      const image=new Image();
      image.src=source.toDataURL();
      await image.decode();
      if(useGPU)await engine.upload(image);
      for(const light of [true,false])for(const blur of [1.5,9]) {
        const glass=[.9,blur===9?1.32:1.14,blur,+light,...(light?[1,1,1]:[.025,.035,.055]),blur===9?.2:.05];
        engine.draw(card,pose,{width:320,height:174,image},glass,2,false);
        g.drawImage(card,320-card.width/2,174-card.height/2);
        const {data}=g.getImageData(80,64,480,220);
        const red=(x,y)=>data[(y*480+x)*4];
        const samples=[];
        if(flat) {
          for(let y=0;y<220;y++) {
            let total=0;
            for(let x=40;x<440;x++)total+=red(x,y);
            samples.push(total/400);
          }
        } else {
          for(let x=0;x<480;x+=32) {
            let total=0;
            for(let y=90;y<130;y++)total+=red(x,y);
            samples.push(total/40);
          }
        }
        result.push({flat,light,blur,samples});
      }
    }
    if(useGPU)engine.close();
    if(errors.length)throw Error(errors.join(", "));
    return result;
  },gpu);
  for(const {flat,light,blur,samples} of cases) {
    const label=(gpu?"WebGPU":"Canvas")+" light="+light+" blur="+blur;
    if(flat)assert.ok(Math.max(...samples)-Math.min(...samples)<.3,label+" changed across the panel");
    else assert.ok(samples.every((v,i)=>!i||v>samples[i-1]+.3),label+" lost gray levels");
  }
  return cases.flatMap(c=>c.samples);
}

// Read the composited glass with the label hidden. Reading the WebGPU
// canvas itself after presentation can return an empty swap-chain image.
async function optics(browser,gpu) {
  const {page:p,close}=await open(browser,gpu,{colorScheme:"light",reducedMotion:"reduce"});
  const toast=p.locator(".toast[data-ready]");
  const settle=()=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
  await p.addStyleTag({content:".toast .ink{visibility:hidden}"});
  await p.evaluate(()=>{Object.assign(style,center.preset(0));sync();play(0,true)});
  const label=async()=>{
    await settle();
    const box=await toast.boundingBox();
    const clip={x:Math.round(box.x),y:Math.round(box.y),width:Math.round(box.width),height:Math.round(box.height)};
    const png=await p.screenshot({clip});
    return toast.evaluate(async(el,data)=>{
      const image=new Image();
      image.src="data:image/png;base64,"+data;
      await image.decode();
      const canvas=document.createElement("canvas"),w=canvas.width=image.width,h=canvas.height=image.height;
      const g=canvas.getContext("2d");
      g.drawImage(image,0,0);
      const bytes=g.getImageData(0,0,w,h).data;
      const rgb=s=>getComputedStyle(el.querySelector(s)).color.match(/\d+/g).map(Number);
      const luminance=([r,g,b])=>{
        const linear=x=>x<=.04045?x/12.92:((x+.055)/1.055)**2.4;
        return .2126*linear(r/255)+.7152*linear(g/255)+.0722*linear(b/255);
      };
      const ratio=(a,b)=>(Math.max(a,b)+.05)/(Math.min(a,b)+.05);
      const ink=luminance(rgb(".label")),action=luminance(rgb(".action"));
      let minimum=ratio(ink,action);
      const band=[],rim=[];
      for(let x=50;x<w-88;x++) {
        for(let y=(h>>1)-7;y<=(h>>1)+7;y++) {
          const index=(y*w+x)*4, colors=bytes.subarray(index,index+3);
          minimum=Math.min(minimum,ratio(ink,luminance(colors)));
          band.push(...colors);
        }
        for(let y=1;y<7;y++) rim.push(bytes[(y*w+x)*4],bytes[((h-1-y)*w+x)*4]);
      }
      return {minimum,white:ink>.9,band,rim};
    },png.toString("base64"));
  };
  const captures={};
  for (const [name,origin,white] of [["sea",4,true],["sky",2,false],["stripes",4],["bright",4,false],["dark",4,true]]) {
    await p.evaluate(async([name,origin])=>{
      style.origin=origin; sync("origin");
      if (["sea","sky"].includes(name)) return;
      const c=document.createElement("canvas"),g=c.getContext("2d");
      c.width=art.clientWidth; c.height=art.clientHeight;
      if(name==="stripes") {
        for(let y=0;y<c.height;y+=7) {
          g.fillStyle=y%14?"#fff":"#000";
          g.fillRect(0,y,c.width,7);
        }
      } else {
        g.fillStyle=name==="bright"?"#ffffff":"#050508";
        g.fillRect(0,0,c.width,c.height);
      }
      await showPhoto(await new Promise(resolve=>c.toBlob(resolve)));
    },[name,origin]);
    if (gpu) await p.waitForSelector("[data-gpu] canvas");
    const sample=captures[name]=await label();
    assert.equal(await toast.locator("canvas").evaluate(c=>!!c.getContext("2d")),!gpu);
    assert.ok(sample.minimum>=4.5,name+" contrast "+sample.minimum);
    if(white!==undefined) assert.equal(sample.white,white,name+" polarity");
    if(name==="stripes"){
      await p.evaluate(()=>{style.refraction=0; sync("refraction")});
      const noLens=await label();
      assert.ok(sample.band.every((v,i)=>v===noLens.band[i]),"refraction moved the flat face");
      assert.ok(sample.rim.some((c,i)=>Math.abs(c-noLens.rim[i])>32));
      await p.evaluate(()=>{style.refraction=.9; sync("refraction")});
    }
  }
  const tones=await response(p,gpu);
  await p.emulateMedia({contrast:"more"});
  const flat=await label();
  assert.ok(flat.band.every(c=>c===255) && !flat.white && flat.minimum>17);
  await close();
  console.log(gpu?"WebGPU":"Canvas","minimum label contrast",
    Object.entries(captures).map(([name,c])=>name+" "+c.minimum.toFixed(2)).join(", "));
  return {captures,tones};
}

async function phone(browser){
  const {page:p,close}=await open(browser,false,{viewport:{width:320,height:532},reducedMotion:"reduce",isMobile:true,hasTouch:true},"?v=4");
  await p.waitForFunction(()=>control.frame.count===3);
  assert.equal((await frame(p)).moving,false);
  await p.locator(".toast[data-ready] .label").tap();
  await p.waitForFunction(()=>control.frame.cards.every(c=>c.interactive));
  await p.getByRole("button",{name:"Undo",exact:true}).tap();
  await wait(p,"Save undone");
  await p.locator("#tune").tap();
  await p.locator("#origin0").tap();
  await p.locator("#stack").selectOption({index:2});
  await p.waitForFunction(()=>control.frame.count===1&&control.frame.cards.at(-1).title==="Saved to Library");
  const f=await frame(p);
  assert.ok(f.cards[0].y-f.cards[0].h/2<=24 && f.cards[0].br===0 && !f.moving);
  assert.equal(await p.evaluate(()=>document.documentElement.scrollWidth),320);
  await p.locator("#tune").tap();
  await p.locator(".toast .dismiss").tap();
  await p.waitForFunction(()=>control.frame.count===0);
  await close();
  console.log("Narrow touch layout, reduced motion, replace and direct dismissal passed");
}
// Presses, names, and the difference between a click and a key.
async function feel(browser,gpu){
  const {page:p,close}=await open(browser,gpu,{colorScheme:gpu?"light":"dark"},"?v=4");
  const $=id=>p.locator("#"+id),mouse=p.mouse,press=k=>p.keyboard.press(k);
  const over=async el=>{const b=await el.boundingBox();await mouse.move(b.x+b.width/2,b.y+b.height/2)};
  const next=()=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
  const shown=el=>el.evaluate(e=>+getComputedStyle(e).opacity);
  await p.waitForFunction(()=>control.frame.count===3&&!control.frame.moving);
  assert.equal(await p.locator("[title]").count(),0);
  // The first name waits, its neighbors do not.
  await over($("dark"));await p.waitForTimeout(250);assert.ok(await $("tip").isHidden());
  await $("tip").waitFor();assert.equal(await $("tip").textContent(),"Dark glass");
  await over($("tune"));assert.equal(await $("tip").textContent(),"Appearance & Physics");
  await mouse.down();assert.ok(await $("tip").isHidden());await mouse.move(200,250);await mouse.up();
  assert.ok(await $("panel").isHidden(),"sliding off a button lets go of it");
  // Arrow keys open the stack on the next frame, the mouse lets it glide.
  await press("ArrowDown");await next();
  let f=await frame(p);assert.ok(f.expanded&&!f.moving&&f.cards.every(c=>c.interactive));
  const clear=p.locator(".clear-all");
  assert.equal(await shown(clear),1);
  await press("ArrowDown");await next();
  await press("Escape");await next();
  f=await frame(p);assert.equal(f.cards.length,2);assert.ok(!f.moving,"Escape lands at once");
  await p.evaluate(()=>document.activeElement.blur());await next();
  assert.ok(await clear.isHidden());
  const front=f.cards.at(-1);
  await mouse.move(front.x,front.y);await next();
  f=await frame(p);assert.ok(f.expanded&&f.moving);
  await idle(p);await p.waitForFunction(()=>!demo.getAnimations({subtree:true}).some(a=>a.transitionProperty));
  // Leaving fades Clear All, and returning turns it around.
  const part=p.evaluate(()=>new Promise(done=>{
    const el=document.querySelector(".clear-all"),end=performance.now()+2500;
    const look=()=>{const n=+getComputedStyle(el).opacity;n>0&&n<1||performance.now()>end?done(n):requestAnimationFrame(look)};look();
  }));
  await mouse.move(30,250);
  assert.ok(await part>0&&await part<1,"fade "+await part);
  await mouse.move(front.x,front.y);await p.waitForFunction(()=>getComputedStyle(document.querySelector(".clear-all")).opacity==="1");
  // Dismiss shows its press and a drag from it is not a click.
  const x=p.locator(".toast[data-ready] .dismiss").last();
  await over(x);await mouse.down();
  assert.equal(await p.locator("[data-press]").count(),1);
  const b=await x.boundingBox();
  await mouse.move(b.x+b.width/2+30,b.y+b.height/2);await next();
  assert.equal(await p.locator("[data-press]").count(),0);
  await p.waitForTimeout(120);await mouse.up();await idle(p);
  assert.equal((await frame(p)).count,2);
  // An action acts on release and lets go when the press slides off.
  const act=p.locator(".toast[data-ready] .action").last();
  await over(act);await mouse.down();await mouse.move(200,300);await mouse.up();
  assert.equal((await frame(p)).count,2);
  await close();
  console.log((gpu?"WebGPU":"Canvas")+" feel passed · names, slide-off, keys at once, Clear All and presses");
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try {
    const only=process.argv[2];
    const both=[false,true].filter(gpu=>!only||gpu===(only==="WebGPU"));
    await Promise.all([...both.flatMap(gpu=>[desktop(browser,gpu),feel(browser,gpu)]),phone(browser)]);
    const [{captures:cpu,tones:a},{captures:gpu,tones:b}]=await Promise.all([optics(browser,false),optics(browser,true)]);
    assert.equal(a.length,b.length);
    assert.ok(a.every((v,i)=>Math.abs(v-b[i])<3),"gray ramp differs between renderers");
    for(const name of Object.keys(cpu)){
      const a=cpu[name],b=gpu[name];
      assert.equal(a.white,b.white);
      const delta=a.band.reduce((sum,v,i)=>sum+Math.abs(v-b.band[i]),0)/a.band.length;
      assert.ok(delta<3,name+" mean channel error "+delta);
    }
  }
  finally { await browser.close() }
})().catch(e=>{ console.error(e); process.exitCode=1 });
