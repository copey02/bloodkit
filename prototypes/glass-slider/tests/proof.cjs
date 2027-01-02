const assert=require("node:assert/strict");
const {mkdirSync,readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const out=resolve(__dirname,"../../../build/glass-slider");
const folder=resolve(__dirname,"../captures");
mkdirSync(folder,{recursive:true});
async function proof(browser,backend,scheme){
  const page=await browser.newPage({offline:true,viewport:{width:864,height:564},colorScheme:scheme});
  page.setDefaultTimeout(6500);
  const errors=[];
  page.on("pageerror",e=>errors.push(e.message));
  await page.goto(pathToFileURL(resolve(out,"Slider.html")).href+(backend==="canvas"?"?canvas":""));
  await page.waitForSelector(backend==="canvas"?".glass-slider canvas":"[data-gpu] .glass-slider canvas");
  await page.evaluate(()=>document.fonts.ready);
  const mouse=page.mouse;
  const shot=name=>page.screenshot({path:resolve(folder,[backend,scheme,name].join("-")+".png")});
  const hold=async i=>{
    const rail=page.locator(".glass-slider").nth(i);
    const box=await rail.boundingBox();
    const x=await page.evaluate(i=>rows[i].control.frame.a.x,i);
    await mouse.move(box.x+x,box.y+24);await mouse.down();
    await page.waitForFunction(i=>rows[i].control.frame.held&&!rows[i].control.frame.moving,i);
    assert.equal(await page.evaluate(i=>rows[i].control.frame.a.lift,i),1);
    return box;
  };
  const release=async()=>{
    await mouse.up();
    await page.waitForFunction(()=>rows.every(r=>!r.control.frame.moving));
  };
  const idle=PNG.sync.read(await shot("idle"));
  const bounds=await page.locator("#stage").boundingBox();
  let host,regular;
  for(const [i,name] of ["ultra-clear","regular","fully-tinted"].entries()){
    await page.selectOption("#clarity",{index:i},{force:true});
    const box=await hold(0);
    const frame=PNG.sync.read(await shot(name));
    const k=(Math.round(box.y+24)*frame.width+Math.round(box.x+box.width/2))*4;
    assert(idle.data[k]>249&&idle.data[k+1]>249&&idle.data[k+2]>249);
    assert(frame.data[k]<246||frame.data[k+1]<246);
    if(i===1)regular=frame.data;
    for(let y=0;y<frame.height;y++)for(let x=0;x<frame.width;x++){
      if(y>=bounds.y-60&&x>=bounds.x-30&&x<=bounds.x+bounds.width+30)continue;
      const j=(y*frame.width+x)*4;
      assert.equal(frame.data.readUInt32LE(j),idle.data.readUInt32LE(j));
    }
    await page.evaluate(()=>stage.style.visibility="hidden");
    const pixels=PNG.sync.read(await page.screenshot()).data;
    host??=pixels;assert(host.equals(pixels),"photo changed with clarity");
    await page.evaluate(()=>stage.style.visibility="visible");
    await release();
  }
  await page.evaluate(()=>{style.refraction=0;$("clarity").selectedIndex=1;$("clarity").onchange()});
  const box=await hold(0);
  const flat=PNG.sync.read(await page.screenshot());
  let changed=0;
  for(let y=6;y<42;y++)for(let x=-25;x<=25;x++){
    const j=(Math.round(box.y+y)*flat.width+Math.round(box.x+box.width/2+x))*4;
    if([0,1,2].some(c=>Math.abs(flat.data[j+c]-regular[j+c])>8))changed++;
  }
  assert(changed>16,"insufficient lens displacement "+changed);
  await release();
  await page.evaluate(()=>{style.refraction=.86;activate(3);sync()});
  await hold(0);
  assert.match(await page.locator(".dial-value:visible").textContent(),/18.00 s/);
  await shot("trim");await release();
  const sw=await hold(2);
  assert.equal(sw.width,54);
  await shot("switch");await release();
  const toggle=page.getByRole("switch");
  assert.equal(await toggle.getAttribute("aria-checked"),"false");
  await toggle.press("Space");
  assert.equal(await toggle.getAttribute("aria-checked"),"true");
  await page.evaluate(()=>activate(1));
  const ruler=await hold(0);
  await mouse.move(ruler.x+ruler.width/2+78,ruler.y-66);
  assert(await page.evaluate(()=>rows[0].control.frame.fine));
  await page.waitForFunction(()=>!rows[0].control.frame.moving);
  await shot("detents");
  await release();
  await page.evaluate(()=>{activate(0);togglePanel(true)});
  await page.evaluate(()=>Promise.all(document.querySelector(".proto-picker").getAnimations({subtree:true}).filter(a=>a.effect.getTiming().iterations!==Infinity).map(a=>a.finished)));
  await shot("tuner");
  await page.evaluate(()=>togglePanel(false));
  await page.emulateMedia({contrast:"more"});
  await page.waitForFunction(()=>contrast.matches);
  const bg=await page.locator("#stage").evaluate(el=>getComputedStyle(el,"::before").backgroundColor);
  assert.match(bg,/^rgb\(/);
  const ink=await page.locator(".readout strong").first().evaluate(el=>getComputedStyle(el).color);
  const luminance=color=>color.match(/\d+/g).slice(0,3).reduce((sum,n,i)=>{
    const c=+n/255;
    return sum+[.2126,.7152,.0722][i]*(c<=.04045?c/12.92:((c+.055)/1.055)**2.4);
  },0);
  const a=luminance(ink),b=luminance(bg);
  assert((Math.max(a,b)+.05)/(Math.min(a,b)+.05)>=7);
  await page.evaluate(()=>{
    Object.defineProperty(window,"viewport",{configurable:true,value:{segments:[
      {x:0,y:0,width:426,height:564},{x:438,y:0,width:426,height:564}
    ]}});
    resize();
  });
  const pane=await page.locator("#stage").boundingBox();
  assert(pane.x>=0&&pane.x+pane.width<=426);
  assert.deepEqual(errors,[]);
  console.log(backend,scheme,"identical photo, switch, trim, contrast,",changed,"refracted pixels");
  await page.close();
}
async function embed(browser){
  const page=await browser.newPage({offline:true});
  const read=file=>readFileSync(file).toString("base64");
  await page.setContent('<img style="width:500px;height:300px;object-fit:cover"><div style="position:absolute;top:100px;width:360px"></div>');
  await page.addStyleTag({path:resolve(out,"Dial.css")});
  await page.evaluate(async([js,jpeg])=>{
    const {mountDial}=await import("data:text/javascript;base64,"+js);
    const image=document.querySelector("img");
    image.src="data:image/jpeg;base64,"+jpeg;
    window.dial=await mountDial(document.querySelector("div"),image,{canvas:true,label:"Exposure",spec:{min:-2,max:2,low:0,center:true}});
  },[read(resolve(out,"Dial.mjs")),read(resolve(__dirname,"../../composer/Headlands.jpg"))]);
  await page.getByRole("slider").press("Shift+ArrowRight");
  assert(Math.abs(await page.evaluate(()=>dial.frame.low)-.4)<.001);
  await page.evaluate(()=>dial.close());
  assert.equal(await page.locator("canvas").count(),0);
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    await embed(browser);
    for(const backend of ["webgpu","canvas"])for(const scheme of ["light","dark"])await proof(browser,backend,scheme);
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
