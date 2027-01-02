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
  const page=await browser.newPage({offline:true,viewport:{width:1280,height:924}});
  page.setDefaultTimeout(9000);
  const errors=[];
  page.on("pageerror",e=>{console.error(e);errors.push(e)});
  const target=id=>page.locator('[data-id="'+id+'"]');

  async function load(fold=""){
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-notification-center/Chime.html")).href+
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
      const host=crop(img,box),glass=crop(img,{x:877,y:456,w:340,h:108});
      if(original){
        assert(host.equals(original),"opaque host changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      original=host;samples.push(glass);
      await target("clarity").click();await page.mouse.move(200,200);
    }
    await target("theme").click();await page.mouse.move(200,200);
  }
  assert.match(await page.locator(".chime").getAttribute("aria-label"),/\d\d:\d\d/);
  const dismissOpacity=()=>page.evaluate(()=>app.frame.ink.find(i=>i.kind==="fill"&&i.box.w===28).alpha);
  const idle=await dismissOpacity();
  await target("close0").hover();
  assert(await dismissOpacity()>idle);
  await page.mouse.move(200,200);
  await target("close0").focus();
  assert(await dismissOpacity()>idle);
  await target("check0").click();
  assert.equal(await target("check0").getAttribute("aria-pressed"),"true");
  await target("group0-0").click();
  assert.equal(await target("close1").count(),1);
  await shot("expanded");
  await target("group0-0").click();
  await target("reply0").click();await target("cancel0").click();
  await target("reply0").click();await target("send0").click();
  assert.equal(await target("close0").count(),0);
  await target("later1").click();
  await target("close2").click();
  await target("read4").click();
  assert.equal(await target("close5").count(),1);
  await target("focus").click();
  assert.equal(await target("close5").count(),0);
  assert.equal(await target("close6").count(),1);
  await shot("focus");
  await target("clear").click();await target("restore").click();
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();
  await target("check1").click();await shot("phone");
  await page.setViewportSize({width:844,height:390});await load();
  await target("widgets").click();await target("check0").click();
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-notification-center/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await target("next").click();
  assert.equal(await target("close6").count(),1);
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of ["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
