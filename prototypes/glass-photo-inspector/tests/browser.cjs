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
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-photo-inspector/Aperture.html")).href+
      "?renderer="+renderer.toLowerCase()+"&fold="+fold);
    await page.waitForSelector('[data-renderer="'+renderer+'"]');
  }
  const still=()=>page.waitForFunction(()=>!app.frame.moving);
  async function shot(name){
    await still();
    await page.evaluate(async()=>{for(const img of document.images)if(img.src&&!img.hidden)await img.decode()});
    assert.equal(await page.locator(".aperture").getAttribute("data-renderer"),renderer);
    return PNG.sync.read(await page.screenshot({path:path.join(out,renderer.toLowerCase()+"-"+name+".png")}));
  }
  await load();
  for(const theme of ["dark","light"]){
    let original;const samples=[];
    for(const clarity of ["regular","tinted","clear"]){
      const img=await shot(theme+"-"+clarity);
      const box=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x142333).box);
      const host=crop(img,box),glass=crop(img,{x:970,y:280,w:255,h:341});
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
  // A press shows before release, lets go when it slides off, and then does nothing.
  const held=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-.24)<.001).length);
  await target("theme").focus();
  const button=await target("rotate").boundingBox();
  await page.mouse.move(button.x+30,button.y+20);await page.mouse.down();
  assert.equal(await held(),1);await shot("pressed");
  await page.mouse.move(200,200);assert.equal(await held(),0);
  await page.mouse.up();assert.equal(await page.evaluate(()=>app.result.turn),0);
  const info=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.kind==="text").map(i=>i.text));
  const chart=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.color===0xff524d).map(i=>i.box.h));
  const initial=await chart();
  assert.equal(initial.length,128);
  assert((await info()).includes("1,478,378 B"));
  await click("photo");assert.notDeepEqual(await chart(),initial);
  assert((await info()).includes("1,919,311 B"));
  await shot("pond");
  await click("plus");assert((await page.evaluate(()=>app.frame.targets.find(t=>t.id==="reset").label)).includes("125 percent"));
  await click("minus");await click("rotate");await click("fit");
  assert((await info()).some(t=>t.startsWith("1024 × 1536")));
  await shot("rotated");
  await click("photo");await shot("trails");await click("photo");await click("compare");await still();
  const handle=await target("split").boundingBox();
  await page.mouse.move(handle.x+32,handle.y+22);await page.mouse.down();
  await page.mouse.move(477,440,{steps:6});await page.mouse.up();
  assert(Math.abs(await page.evaluate(()=>app.result.divider)-467)<2);
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  const comparison=await shot("compare");
  const gray=crop(comparison,{x:165,y:310,w:40,h:40});
  for(let i=0;i<gray.length;i+=4)assert(Math.abs(gray[i]-gray[i+2])<=1);
  const color=crop(comparison,{x:790,y:310,w:40,h:40});
  assert(color.some((v,i)=>i%4===0&&Math.abs(v-color[i+2])>12));
  await target("split").press("ArrowRight");
  assert(await page.evaluate(()=>app.result.divider)>500);
  await click("compare");await click("markup");await still();
  async function stroke(y){
    await page.mouse.move(400,y);await page.mouse.down();
    await page.mouse.move(510,y-50,{steps:6});await page.mouse.move(665,y+10,{steps:9});
    await page.mouse.up();
  }
  const marks=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.color===0xff5c43||i.color===0xffdf3b).length);
  await stroke(450);const n=await marks();assert(n>75);
  await click("highlight");await stroke(532);assert(await marks()>n);
  await shot("markup");await click("undo");assert.equal(await marks(),n);
  await click("crop");await shot("crop");
  const square=await page.evaluate(()=>app.result.crop);
  assert.equal(square.w,square.h);
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);await shot(fold);
  }
  for(const [name,width,height] of [["phone",390,844],["landscape",844,390],["tablet",1024,768]]){
    await page.setViewportSize({width,height});await load();await shot(name);
  }
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-photo-inspector/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await click("markup");await click("highlight");
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
