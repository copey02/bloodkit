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
    low=Math.min(low,light?l/.0581:1.05/l);
  }
  return low;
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
      // The header lies over the sunset and is the hardest place to read.
      const low=contrast(img,{x:878,y:13,w:120,h:7},theme==="light");
      assert(low>=4.5,theme+" "+clarity+" header contrast "+low);
      original=host;samples.push(glass);
      await target("clarity").click();await page.mouse.move(200,200);
    }
    await target("theme").click();await page.mouse.move(200,200);
  }
  assert.match(await page.locator(".chime").getAttribute("aria-label"),/\d\d:\d\d/);
  const dismissOpacity=()=>page.evaluate(()=>{const b=app.frame.targets.find(t=>t.id==="close0").box;
    return app.frame.ink.find(i=>i.kind==="fill"&&i.box.w===28&&Math.abs(i.box.y-b.y-8)<1).alpha});
  const idle=await dismissOpacity();
  const still=()=>page.waitForFunction(()=>!app.frame.moving);
  const at=()=>page.evaluate(()=>document.activeElement.dataset.id);
  await target("close0").hover();
  const hovered=await dismissOpacity();assert(hovered>idle);
  // A press is stronger than a hover, lets go when it slides off, and then does nothing.
  await page.mouse.down();assert(await dismissOpacity()>hovered);await shot("pressed");
  await page.mouse.move(200,200);assert.equal(await dismissOpacity(),idle);await page.mouse.up();
  assert.equal(await target("close0").count(),1);
  // Hovering a button never makes it look switched on.
  await target("reply0").hover();
  assert.equal(await page.evaluate(()=>app.frame.ink.filter(i=>i.color===0x085BC9).length),0);
  await page.mouse.move(200,200);
  // The keyboard keeps its place when what it pressed goes away, and nothing moves.
  await target("clear").focus();await page.keyboard.press("Tab");assert.equal(await at(),"close0");
  assert(await dismissOpacity()>idle);
  await page.keyboard.press("ArrowDown");assert.equal(await at(),"group0-0");
  await page.keyboard.press("ArrowLeft");await page.keyboard.press("ArrowLeft");await page.keyboard.press("Enter");assert.equal(await at(),"send0");
  await page.keyboard.press("Escape");assert.equal(await at(),"reply0");
  await target("close6").focus();await page.keyboard.press("Enter");
  assert.equal(await page.evaluate(()=>app.frame.moving),false);assert.equal(await at(),"close4");
  await target("clear").focus();await page.keyboard.press("Enter");assert.equal(await at(),"restore");
  await page.keyboard.press("Enter");assert.equal(await at(),"clear");
  await page.evaluate(()=>document.activeElement.blur());
  await target("check0").click();
  assert.equal(await target("check0").getAttribute("aria-pressed"),"true");
  await target("group0-0").click();
  assert.equal(await target("close1").count(),1);
  await still();await shot("expanded");
  // Tab follows the rows that came in.
  await target("close1").focus();await page.keyboard.press("Tab");assert.equal(await at(),"reply1");
  await target("group0-0").click();
  await target("reply0").click();await target("cancel0").click();
  await target("reply0").click();await still();await shot("reply");await target("send0").click();
  assert.equal(await target("close0").count(),0);
  await target("later1").click();
  await target("close2").click();
  await target("read4").click();
  assert.equal(await target("close5").count(),1);
  await target("focus").click();
  assert.equal(await target("close5").count(),0);
  assert.equal(await target("close6").count(),1);
  await still();await shot("focus");
  await target("clear").click();await still();await shot("empty");await target("restore").click();
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();
  await target("check1").click();await still();await shot("phone");
  await page.setViewportSize({width:844,height:390});await load();
  await target("widgets").click();await still();await target("check0").click();await still();await shot("landscape");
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
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
