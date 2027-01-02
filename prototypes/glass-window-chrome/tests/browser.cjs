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
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-window-chrome/Cascade.html")).href+
      "?renderer="+renderer.toLowerCase()+"&fold="+fold);
    await page.waitForSelector('[data-renderer="'+renderer+'"]');
  }
  async function shot(name){
    await page.evaluate(async()=>{for(const img of document.images)if(img.src&&!img.hidden)await img.decode()});
    assert.equal(await page.locator(".cascade").getAttribute("data-renderer"),renderer);
    return PNG.sync.read(await page.screenshot({path:path.join(out,renderer.toLowerCase()+"-"+name+".png")}));
  }
  await load();
  for(const theme of ["dark","light"]){
    let original;const samples=[];
    for(const clarity of ["regular","tinted","clear"]){
      const img=await shot(theme+"-"+clarity);
      const box=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x142333).box);
      const host=crop(img,box),glass=crop(img,{x:188,y:232,w:170,h:460});
      if(original){
        assert(host.equals(original),"opaque host changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      original=host;samples.push(glass);
      await target("clarity").click();await page.mouse.move(200,200);
    }
    await target("theme").click();await page.mouse.move(200,200);
  }
  const bounds=()=>page.evaluate(()=>app.frame.layout.body);
  const initial=await bounds();
  const still=()=>page.waitForFunction(()=>!app.frame.moving);
  const held=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-.18)<.001&&i.box.w<40).length);
  // A press shows before release, lets go when it slides off, and then does nothing.
  await target("theme").focus();
  const button=await target("view").boundingBox();
  await page.mouse.move(button.x+20,button.y+20);await page.mouse.down();
  assert.equal(await held(),1);await shot("pressed");
  await page.mouse.move(60,500);assert.equal(await held(),0);
  await page.mouse.up();assert.equal(await page.evaluate(()=>app.frame.ink.filter(i=>i.text==="list.bullet").length),0);
  // Passing over green opens nothing. Resting does, and leaving closes it.
  const green=await target("zoom").boundingBox();
  await page.mouse.move(green.x+9,green.y+20);await page.mouse.move(700,820);await page.waitForTimeout(500);
  assert.equal(await target("Fill").count(),0);
  await target("zoom").hover();await target("Fill").waitFor();
  await page.mouse.move(700,820);await target("Fill").waitFor({state:"detached"});await still();
  // From the keyboard the layouts answer the arrows, land at once and give focus back.
  await target("zoom").focus();await page.keyboard.press("Enter");
  await page.keyboard.press("ArrowDown");await page.keyboard.press("ArrowRight");await page.keyboard.press("Enter");
  assert.equal(await page.evaluate(()=>app.frame.moving),false);
  assert((await bounds()).x>initial.x);
  assert.equal(await page.evaluate(()=>document.activeElement.dataset.id),"zoom");
  await target("zoom").click();await target("Return to Previous Size").click();await still();
  assert.deepEqual(await bounds(),initial);
  await target("active").click();await shot("inactive");await target("active").click();
  await target("zoom").hover();await target("Left Half").waitFor();await still();await shot("menu");
  await target("Left Half").hover();await still();await shot("preview");await target("Left Half").click();await still();
  assert((await bounds()).w<initial.w);await shot("left");
  await target("zoom").click();await target("Return to Previous Size").click();await still();
  assert.deepEqual(await bounds(),initial);
  const first=()=>page.evaluate(()=>app.frame.ink.find(i=>i.kind==="picture").text);
  const firstPhoto=await first();
  const toolbar=await target("view").boundingBox();
  await page.mouse.move(690,450);await page.mouse.wheel(0,120);
  await page.waitForFunction(before=>app.frame.ink.find(i=>i.kind==="picture").text!==before,firstPhoto);
  assert.deepEqual(await target("view").boundingBox(),toolbar);
  await target("search").click();await page.locator("input").fill("Kyoto");
  assert.equal(await page.evaluate(()=>app.frame.ink.filter(t=>t.kind==="picture").length),1);
  await shot("search");
  await target("search").click();
  await target("view").click();await shot("grid");
  await target("mini").click();await target("restore").click();await still();
  await target("share").click();await page.waitForTimeout(300);await shot("shared");
  assert.equal(await page.locator("output").textContent(),"Share preview · Projects");
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);
    await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();await shot("phone");
  await target("sidebar").click();await still();await shot("phone-sidebar");await target("Pictures").click();
  await target("zoom").click();await target("Bottom Right").click();
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-window-chrome/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await target("close").click();await target("restore").click();
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
