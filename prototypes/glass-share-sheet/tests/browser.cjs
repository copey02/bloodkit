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
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-share-sheet/Relay.html")).href+
      "?renderer="+renderer.toLowerCase()+"&fold="+fold);
    await page.waitForSelector('[data-renderer="'+renderer+'"]');
  }
  async function shot(name){
    await page.evaluate(async()=>{for(const img of document.images)if(img.src&&!img.hidden)await img.decode()});
    assert.equal(await page.locator(".relay").getAttribute("data-renderer"),renderer);
    return PNG.sync.read(await page.screenshot({path:path.join(out,renderer.toLowerCase()+"-"+name+".png")}));
  }
  await load();
  for(const theme of ["dark","light"]){
    let original;const samples=[];
    for(const clarity of ["regular","tinted","clear"]){
      const img=await shot(theme+"-"+clarity);
      const box=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x142333).box);
      const photo=crop(img,{x:20,y:90,w:320,h:740});
      const host=Buffer.concat([crop(img,box),photo]),glass=crop(img,{x:412,y:218,w:420,h:520});
      if(original){
        assert(host.equals(original),"host card or uncovered photo changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      original=host;samples.push(glass);
      await target("clarity").click();await page.mouse.move(200,200);
    }
    await target("theme").click();await page.mouse.move(200,200);
  }
  const click=id=>target(id).click();
  // A press shows before release, lets go when it slides off, and then does nothing.
  const held=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-.21)<.001).length);
  const row=await target("action2").boundingBox();
  await page.mouse.move(row.x+90,row.y+20);await page.mouse.down();
  assert.equal(await held(),1);
  await shot("pressed");
  await page.mouse.move(120,300);assert.equal(await held(),0);
  await page.mouse.up();assert.equal(await target("action2").getAttribute("aria-pressed"),"false");
  const selected=async id=>assert.equal(await target(id).getAttribute("aria-pressed"),"true");
  await click("options");await click("location");await click("data");await selected("location");await selected("data");
  await page.mouse.move(100,100);await page.waitForFunction(()=>!app.frame.moving);
  await shot("options");
  await click("format");await click("format");await click("format");await click("options");
  await click("next");await target("person0").waitFor({state:"detached"});
  await click("person1");assert.equal(await page.locator("output").textContent(),"Selected Eli");
  await click("app0");assert.equal(await page.locator("output").textContent(),"Selected Messages");
  await page.mouse.move(100,100);await page.waitForTimeout(600);await shot("messages");
  await target("action0").focus();await page.keyboard.press("ArrowDown");await page.keyboard.press("Enter");
  await selected("action1");
  await click("airdrop");
  await page.waitForFunction(()=>document.querySelector("output").textContent==="Waiting…");
  await page.waitForFunction(()=>document.querySelector("output").textContent.startsWith("Sending "));
  await page.waitForFunction(()=>document.querySelector("output").textContent==="Sent ✓");
  await page.mouse.move(100,100);await shot("sent");
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-share-sheet/Relay.html")).href+
    "?renderer="+renderer.toLowerCase()+"&scene=sending");
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  assert.equal(await page.locator("output").textContent(),"Sending 68%");
  await shot("sending");
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);
    await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();await shot("phone");
  await click("options");await page.mouse.move(195,120);
  await page.waitForFunction(()=>!app.frame.moving);await shot("phone-options");
  await page.setViewportSize({width:844,height:390});await load();await shot("landscape");
  await page.setViewportSize({width:1024,height:768});await load();await shot("tablet");
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-share-sheet/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await click("options");await click("data");await selected("data");
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
