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
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-open-save-panel/Scribe.html")).href+
      "?renderer="+renderer.toLowerCase()+"&fold="+fold);
    await page.waitForSelector('[data-renderer="'+renderer+'"]');
  }
  async function shot(name){
    await page.evaluate(async()=>{for(const img of document.images)if(img.src&&!img.hidden)await img.decode()});
    assert.equal(await page.locator(".scribe").getAttribute("data-renderer"),renderer);
    return PNG.sync.read(await page.screenshot({path:path.join(out,renderer.toLowerCase()+"-"+name+".png")}));
  }
  await load();
  for(const theme of ["dark","light"]){
    let original;const samples=[];
    for(const clarity of ["regular","tinted","clear"]){
      const img=await shot(theme+"-"+clarity);
      const box=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x142333).box);
      const host=crop(img,box),glass=crop(img,{x:140,y:232,w:150,h:460});
      if(original){
        assert(host.equals(original),"opaque host changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      original=host;samples.push(glass);
      await target("clarity").click();await page.mouse.move(200,200);
    }
    await target("theme").click();await page.mouse.move(200,200);
  }
  const click=id=>target(id).click();
  const field=label=>page.getByPlaceholder(label);
  const still=()=>page.waitForFunction(()=>!app.frame.moving);
  // A press shows before release, lets go when it slides off, and then does nothing.
  const held=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-.27)<.001).length);
  await target("theme").focus();
  const button=await target("new").boundingBox();
  await page.mouse.move(button.x+20,button.y+20);await page.mouse.down();
  assert.equal(await held(),1);await shot("pressed");
  await page.mouse.move(60,500);assert.equal(await held(),0);
  await page.mouse.up();assert.equal(await target("new").count(),1);
  // Arrow keys move the selection, and Return opens it.
  await target("row0").focus();await page.keyboard.press("ArrowDown");await page.keyboard.press("ArrowDown");
  assert.equal(await target("row2").getAttribute("aria-pressed"),"true");
  await page.keyboard.press("Enter");
  assert.equal(await page.locator("output").textContent(),"Opened 1 file");
  await page.waitForTimeout(300);await shot("opened");
  await page.keyboard.press("ArrowUp");await page.keyboard.press("ArrowUp");
  await click("row1");await click("accept");
  assert.equal(await page.locator("output").textContent(),"Opened 2 files");
  await field("Search files").fill("FIRST light");
  assert.equal(await page.locator('[data-id^="row"]').count(),1);
  await field("Search files").fill("");
  await click("row2");await click("view");await shot("grid");
  await click("view");await shot("columns");await click("view");
  await click("path");await still();await shot("menu");await click("Pictures");
  await click("back");await click("forward");await click("new");
  await click("mode");await field("Save As").fill("Sailing");
  await click("tag1");await click("tag0");await click("format");await click("preset");
  await click("accept");
  assert.equal(await page.locator("output").textContent(),"Saved Sailing.png in memory");
  await click("back");await click("row16");await target("row17").waitFor();
  await click("Projects");await click("row0");await field("Save As").fill("Pacific Drift");await shot("save");
  await click("cancel");
  assert.equal(await field("Save As").inputValue(),"Coastal Study");
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);
    await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();await shot("phone");
  await click("mode");await shot("phone-save");
  await page.mouse.move(200,480);await page.mouse.wheel(0,180);
  await target("row0").waitFor({state:"detached"});
  await page.setViewportSize({width:844,height:390});await load();await click("mode");await shot("landscape");
  await page.setViewportSize({width:1024,height:768});await load();await shot("tablet");
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-open-save-panel/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await click("mode");await field("Save As").fill("Inline");
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
