const {chromium}=require("playwright"),{PNG}=require("pngjs");
const assert=require("node:assert/strict"),path=require("node:path"),fs=require("node:fs");
const {pathToFileURL}=require("node:url");
const out=path.resolve(__dirname,"../captures");
fs.mkdirSync(out,{recursive:true});
function crop(img,{x,y,w,h}){
  const result=new PNG({width:Math.floor(w),height:Math.floor(h)});
  PNG.bitblt(img,result,Math.floor(x),Math.floor(y),result.width,result.height,0,0);
  return result.data;
}
const channel=v=>(v/=255)<=.03928?v/12.92:((v+.055)/1.055)**2.4;
// The lowest contrast of the theme's ink over any pixel of an area.
function contrast(img,{x,y,w,h},light){
  let low=21;const d=crop(img,{x,y,w,h});
  for(let i=0;i<d.length;i+=4){
    const l=.05+.2126*channel(d[i])+.7152*channel(d[i+1])+.0722*channel(d[i+2]);
    low=Math.min(low,light?l/.0573:1.05/l);
  }
  return low;
}
async function verify(browser,renderer){
  const page=await browser.newPage({offline:true,viewport:{width:1200,height:800}});
  page.setDefaultTimeout(9000);
  const errors=[];
  page.on("pageerror",e=>{console.error(e);errors.push(e)});
  const target=id=>page.locator('[data-id="'+id+'"]');
  const field=page.locator("input");
  async function load(fold=""){
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-spotlight/Lumen.html")).href+
      "?renderer="+renderer.toLowerCase()+"&fold="+fold);
    await page.waitForSelector('[data-renderer="'+renderer+'"]');
  }
  async function shot(name){
    await page.evaluate(async()=>{for(const img of document.images)if(img.src&&!img.hidden)await img.decode()});
    return PNG.sync.read(await page.screenshot({path:path.join(out,renderer.toLowerCase()+"-"+name+".png")}));
  }
  await load();
  for(const theme of ["dark","light"]){
    let original;const samples=[];
    for(const clarity of ["regular","tinted","clear"]){
      await page.mouse.move(20,500);
      const img=await shot(theme+"-"+clarity);
      const box=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x142333).box);
      const host=crop(img,box),glass=crop(img,{x:240,y:250,w:180,h:180});
      if(original){
        assert(host.equals(original),"opaque host changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      // The search bar lies over the brightest sky. Measure it past the placeholder.
      const bar=await page.evaluate(()=>app.frame.lenses.find(l=>l.id==="search").box);
      const low=contrast(img,{x:bar.x+200,y:bar.y+6,w:200,h:48},theme==="light");
      assert(low>=4.5,theme+" "+clarity+" search contrast "+low);
      original=host;samples.push(glass);
      await target("clarity").click();
    }
    await target("theme").click();
  }
  const still=()=>page.waitForFunction(()=>!app.frame.moving);
  const at=()=>page.evaluate(()=>document.activeElement.dataset.id||document.activeElement.tagName);
  const lit=a=>page.evaluate(a=>app.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-a)<.001).length,a);
  // A press shows before release, lets go when it slides off, and then does nothing. The caret stays put.
  await field.focus();await page.mouse.move(20,500);
  const pill=await target("Files").boundingBox(),rest=await lit(.18);
  await page.mouse.move(pill.x+20,pill.y+20);assert.equal(await lit(.18),rest+1);
  await page.mouse.down();assert.equal(await lit(.28),1);assert.equal(await at(),"INPUT");await shot("pressed");
  await page.mouse.move(20,500);assert.equal(await lit(.28),0);await page.mouse.up();
  assert.equal(await target("Files").getAttribute("aria-pressed"),"false");
  // Hovering a result brightens it and leaves the selection alone.
  await target("row2").hover();assert.equal(await lit(.08),1);
  assert.equal(await target("row0").getAttribute("aria-pressed"),"true");await page.mouse.move(20,500);
  // Tab walks the groups, then the buttons. Arrows lead back to the list.
  for(let i=0;i<3;i++)await field.press("Tab");
  assert.equal(await target("row11").getAttribute("aria-pressed"),"true");
  await field.press("Tab");assert.equal(await at(),"Apps");
  await page.keyboard.press("Tab");await page.keyboard.press("Enter");assert.equal(await at(),"Files");
  assert.equal(await target("Files").getAttribute("aria-pressed"),"true");
  assert.equal(await page.evaluate(()=>app.frame.moving),false);
  await page.keyboard.press("ArrowDown");assert.equal(await at(),"INPUT");
  await field.press("Escape");
  await field.fill("coast");
  assert.match(await target("row0").getAttribute("aria-label"),/North coast/);
  await shot("typing");
  await field.fill("zzzz");
  assert.equal(await target("run").count(),0);
  await shot("empty");
  await field.press("Escape");
  await field.press("ArrowDown");
  assert.equal(await page.locator(".preview").getAttribute("alt"),"Coast");
  await field.press("ArrowUp");await field.press("Tab");
  assert.equal(await target("row5").getAttribute("aria-pressed"),"true");
  for(const [i,name] of ["Apps","Files","Actions","Clipboard"].entries()){
    await field.press("Meta+"+(i+1));
    assert.equal(await target(name).getAttribute("aria-pressed"),"true");
  }
  await field.press("Meta+3");await field.press("Enter");
  assert.equal(await page.locator("output").textContent(),"Focus enabled");
  await shot("focus");
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();
  await target("Notes").click();await target("row0").click();await still();
  await shot("phone");await target("back").click();await still();
  assert.equal(await page.evaluate(()=>app.frame.targets.some(t=>t.id==="run")),false);
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-spotlight/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await target("Files").click();await target("Photos").click();
  assert.equal(await target("row3").count(),0);
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
