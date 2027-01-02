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
// The lowest contrast of white over any pixel of an area.
function white(img,{x,y,w,h}){
  let low=21;const d=crop(img,{x,y,w,h});
  for(let i=0;i<d.length;i+=4)low=Math.min(low,1.05/(.05+.2126*channel(d[i])+.7152*channel(d[i+1])+.0722*channel(d[i+2])));
  return low;
}
async function verify(browser,renderer){
  const page=await browser.newPage({offline:true,viewport:{width:1280,height:924}});
  page.setDefaultTimeout(9000);
  const errors=[];
  page.on("pageerror",e=>{console.error(e);errors.push(e)});
  const target=id=>page.locator('[data-id="'+id+'"]');

  async function load(fold=""){
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-lock-screen/Horizon.html")).href+
      "?renderer="+renderer.toLowerCase()+"&fold="+fold);
    await page.waitForSelector('[data-renderer="'+renderer+'"]');
  }
  async function shot(name){
    await page.evaluate(async()=>{for(const img of document.images)if(img.src&&!img.hidden)await img.decode()});
    assert.equal(await page.locator(".horizon").getAttribute("data-renderer"),renderer);
    return PNG.sync.read(await page.screenshot({path:path.join(out,renderer.toLowerCase()+"-"+name+".png")}));
  }
  await load();
  for(const theme of ["dark","light"]){
    let original;const samples=[];
    for(const clarity of ["regular","tinted","clear"]){
      const img=await shot(theme+"-"+clarity);
      const box=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x142333).box);
      const host=crop(img,box),glass=crop(img,{x:330,y:120,w:620,h:260});
      if(original){
        assert(host.equals(original),"opaque host changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      // The shade keeps the date legible over the brightest sky, measured beside the glyphs.
      const shade=await page.evaluate(()=>app.frame.ink.find(i=>i.color===0x0B1526).box);
      assert(white(img,{x:shade.x+17,y:shade.y+1,w:shade.w-34,h:4})>=4.5,"date contrast");
      original=host;samples.push(glass);
      await target("clarity").click();await page.mouse.move(200,200);
    }
    await target("theme").click();await page.mouse.move(200,200);
  }
  const still=()=>page.waitForFunction(()=>!app.frame.moving);
  const lit=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-.27)<.001).length);
  // A press shows before release, lets go when it slides off, and then does nothing.
  const pill=await target("weight").boundingBox();
  const title=await target("weight").getAttribute("aria-label");
  await page.mouse.move(pill.x+20,pill.y+20);await page.mouse.down();
  assert.equal(await lit(),1);await shot("pressed");
  await page.mouse.move(60,500);assert.equal(await lit(),0);
  await page.mouse.move(pill.x+20,pill.y+20);assert.equal(await lit(),1);
  await page.mouse.move(60,500);await page.mouse.up();
  assert.equal(await target("weight").getAttribute("aria-label"),title);
  // The button grows into the keypad, turns around halfway, and settles where it began.
  const glass=()=>page.evaluate(()=>app.frame.lenses.find(l=>l.id==="unlock")?.box.w);
  const small=await glass();
  await target("unlock").click();
  await page.waitForFunction(w=>app.frame.lenses.find(l=>l.id==="unlock").box.w>w+10,small);
  await page.keyboard.press("Escape");await still();assert.equal(await glass(),small);
  // From the keyboard it lands at once, and digits type.
  await target("unlock").focus();await page.keyboard.press("Enter");
  assert.equal(await page.evaluate(()=>app.frame.moving),false);assert(await glass()>small+100);
  await page.keyboard.press("2");await page.keyboard.press("Escape");
  await target("unlock").waitFor();assert.equal(await page.evaluate(()=>app.frame.moving),false);
  await page.mouse.move(200,200);
  await target("weight").click();await still();
  await target("style").click();await shot("solid");
  await target("style").click();await target("weight").click();await still();await shot("thin");
  await target("weight").click();await target("stack").click();await still();await shot("messages");await target("play").click();
  assert.match(await target("play").getAttribute("aria-label"),/Play/);
  await target("unlock").click();await still();
  const start=Date.now();
  await page.clock.setFixedTime(start);
  for(const key of [1,1,1,1])await target("key"+key).click();
  assert.equal(await page.locator("output").textContent(),"Try 1 2 3 4");
  await page.clock.setFixedTime(start+35);
  await page.waitForFunction(()=>app.frame.moving);
  await shot("retry");
  await page.clock.setFixedTime(start+1000);
  await page.waitForFunction(()=>!app.frame.moving);
  for(const key of [1,2,3])await target("key"+key).click();
  await shot("entry");await target("key4").click();
  await target("lock").waitFor();await still();await shot("unlocked");await target("lock").click();
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);
    await target("unlock").click();await still();await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();await shot("phone");
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-lock-screen/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await target("unlock").click();await target("cancel").click();await target("unlock").waitFor();
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
