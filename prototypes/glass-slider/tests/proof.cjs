const assert=require("node:assert/strict");
const {mkdirSync,readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const out=resolve(__dirname,"../../../build/glass-slider");
const folder=resolve(__dirname,"../captures");
mkdirSync(folder,{recursive:true});
const linear=c=>(c/=255)<=.04045?c/12.92:((c+.055)/1.055)**2.4;
const light=p=>.2126*linear(p[0])+.7152*linear(p[1])+.0722*linear(p[2]);
const ratio=(a,b)=>(Math.max(light(a),light(b))+.05)/(Math.min(light(a),light(b))+.05);
// Every caption against the glass behind it, and both halves of each rail, on real pixels.
async function legible(page,name){
  const read=async()=>PNG.sync.read(await page.screenshot());
  const at=(png,x,y)=>{const i=(Math.round(y)*png.width+Math.round(x))*4;return [...png.data.subarray(i,i+3)]};
  const {words,ink,rails}=await page.evaluate(()=>({
    words:[...document.querySelectorAll(".readout,.scale")].map(el=>{const r=el.getBoundingClientRect();return [r.x,r.y,r.width,r.height]}),
    ink:getComputedStyle(stage).color.match(/\d+/g).map(Number),
    rails:mode===1?[]:[...document.querySelectorAll(".glass-slider")].map((el,i)=>{
      const r=el.getBoundingClientRect();return {x:r.x,y:r.y,f:rows[i].control.frame}})
  }));
  const shown=await read(),hide=await page.addStyleTag({content:".readout *,.scale *{visibility:hidden}"}),bare=await read();
  await hide.evaluate(el=>el.remove());
  let text=99,rail=99;
  for(const [x,y,w,h] of words)for(let j=0;j<h;j+=2)for(let i=0;i<w;i+=2)text=Math.min(text,ratio(ink,at(bare,x+i,y+j)));
  for(const {x,y,f} of rails){
    if(f.width<100)continue;
    for(let i=f.start+6;i<f.end-6;i+=2){
      if([f.a.x,f.range?f.b.x:f.a.x,(f.start+f.end)/2].some(n=>Math.abs(i-n)<27))continue;
      rail=Math.min(rail,ratio(at(shown,x+i,y+24),at(shown,x+i,y+33)));
    }
  }
  if(process.env.PROBE)console.log(name,"text",text.toFixed(2),"rail",rail.toFixed(2));
  else assert(text>=4.5&&rail>=3,name+" text "+text+" rail "+rail);
}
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
  const settled=()=>page.waitForFunction(()=>!stage.getAnimations({subtree:true}).length&&!picker.getAnimations({subtree:true}).length);
  // Visit another tab first, so both frames below have the same layers.
  await page.evaluate(()=>{activate(1);activate(0)});await settled();
  const idle=PNG.sync.read(await shot("idle"));
  const bounds=await page.locator("#stage").boundingBox(),tabs=await page.locator(".proto-picker").boundingBox();
  let host,regular;
  for(const [i,name] of ["ultra-clear","regular","fully-tinted"].entries()){
    await page.selectOption("#clarity",{index:i},{force:true});
    for(const n of [1,2,3,0]){
      await page.evaluate(n=>activate(n),n);
      await legible(page,[backend,scheme,name,n].join(" "));
    }
    const box=await hold(0);
    await settled();
    const frame=PNG.sync.read(await shot(name));
    const k=(Math.round(box.y+24)*frame.width+Math.round(box.x+box.width/2))*4;
    assert(idle.data[k]>249&&idle.data[k+1]>249&&idle.data[k+2]>249);
    assert(frame.data[k]<246||frame.data[k+1]<246);
    if(i===1)regular=frame.data;
    for(let y=0;y<frame.height;y++)for(let x=0;x<frame.width;x++){
      if(y>=bounds.y-60&&x>=bounds.x-30&&x<=bounds.x+bounds.width+30)continue;
      // The picker's moving highlight rasters its captions slightly differently.
      if(y<tabs.y+tabs.height+40&&x>=tabs.x-30&&x<=tabs.x+tabs.width+30)continue;
      const j=(y*frame.width+x)*4;
      // Chrome can round a channel by one when it recomposites the filter.
      for(let c=0;c<3;c++)assert(Math.abs(frame.data[j+c]-idle.data[j+c])<=1,["changed outside the panel at",x,y,frame.data[j+c],idle.data[j+c]].join(" "));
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
  await page.waitForFunction(()=>getComputedStyle(panel).display==="none"&&!demo.getAnimations({subtree:true}).length);
  await page.locator("#clear").focus();await page.keyboard.press("Shift+Tab");
  assert(await page.locator("#tip").isVisible());
  await shot("name");
  await page.evaluate(()=>document.activeElement.blur());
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
    const only=process.argv[2]?.toLowerCase();
    await Promise.all(["webgpu","canvas"].filter(b=>!only||b===only).flatMap(b=>["light","dark"].map(s=>proof(browser,b,s))));
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
