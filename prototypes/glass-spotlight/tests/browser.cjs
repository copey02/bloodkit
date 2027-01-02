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
      const img=await shot(theme+"-"+clarity);
      const box=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x142333).box);
      const host=crop(img,box),glass=crop(img,{x:240,y:250,w:180,h:180});
      if(original){
        assert(host.equals(original),"opaque host changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      original=host;samples.push(glass);
      await target("clarity").click();
    }
    await target("theme").click();
  }
  await field.fill("coast");
  assert.match(await target("row0").getAttribute("aria-label"),/North coast/);
  if(renderer==="WebGPU")await shot("typing");
  await field.fill("zzzz");
  assert.equal(await target("run").count(),0);
  if(renderer==="WebGPU")await shot("empty");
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
  await target("Notes").click();await target("row0").click();
  await shot("phone");await target("back").click();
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
  try{for(const name of ["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
