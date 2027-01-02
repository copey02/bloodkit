const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const {mkdirSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const assert=require("node:assert/strict");
const out=resolve(__dirname,"../../../build/glass-progress-gauge");
const captures=resolve(__dirname,"../captures");
mkdirSync(captures,{recursive:true});

async function proof(browser,backend,scheme){
  const p=await browser.newPage({offline:true,colorScheme:scheme,viewport:{width:940,height:660}});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.setDefaultTimeout(8000);
  const idle=async()=>p.waitForFunction(()=>!app.state.frame.moving&&app.root.querySelector(".halo-photo")&&!app.state.finish.plate.opaque);
  const shot=async name=>PNG.sync.read(await p.screenshot({
    path:resolve(captures,[backend.toLowerCase(),scheme,name].join("-")+".png")
  }));
  await p.goto(pathToFileURL(resolve(out,"Progress.html")).href+"?renderer="+backend.toLowerCase());
  await p.waitForFunction(r=>app.root.dataset.renderer===r,backend);
  await idle();
  let host,previous,regular;
  for(const [index,name] of ["ultra-clear","regular","fully-tinted"].entries()){
    await p.selectOption("#clarity",{index});
    await p.waitForFunction(i=>app.state.finish.style.tint===[0,.34,.8][i]||
      Math.abs(app.state.finish.style.tint-[0,.34,.8][i])<.00001,index);
    await idle();
    const {data,width}=await shot(name);
    const panel=await p.evaluate(()=>app.state.frame.lenses.find(l=>l.id==="panel").box);
    const patch=[];
    for(let y=Math.ceil(panel.y+20);y<panel.y+panel.h-20;y++){
      const start=(y*width+Math.ceil(panel.x+14))*4;
      patch.push(data.subarray(start,start+24));
      if(previous)assert(data.subarray(y*width*4,(y*width+48)*4).equals(previous.subarray(y*width*4,(y*width+48)*4)));
    }
    if(previous)assert(!Buffer.concat(patch).equals(previous.patch));
    previous=data;
    previous.patch=Buffer.concat(patch);
    if(index===1)regular=previous.patch;
    const hidden=await p.addStyleTag({content:"canvas,#deck{visibility:hidden!important}"});
    const pixels=PNG.sync.read(await p.screenshot()).data;
    if(host)assert(host.equals(pixels),"opaque host changed");
    host=pixels;
    await hidden.evaluate(el=>el.remove());
  }
  await p.selectOption("#clarity",{index:1});
  await p.locator('[data-id="view:1"]').click();
  await p.locator("#seek").fill("43");
  await p.waitForFunction(()=>Math.abs(app.state.frame.lenses[0].amount-.3225)<.001);
  await idle();await shot("dial");
  await p.locator('[data-id="main"]').click();
  await p.waitForFunction(()=>app.state.frame.lenses.some(l=>l.kind==="bar"&&l.start>0));
  await shot("connecting");
  await p.waitForFunction(()=>app.state.frame.targets[0].value.startsWith("Receiving"));
  await shot("live");
  await p.locator('[data-id="main"]').click();
  await p.selectOption("#theme",scheme==="light"?"Dark":"Light");
  await p.waitForFunction(light=>app.state.finish.style.light===light,scheme==="dark");
  await p.selectOption("#theme",scheme==="light"?"Light":"Dark");
  await p.setViewportSize({width:390,height:844});
  await idle();await shot("phone");
  for(const side of [true,false]){
    await p.setViewportSize({width:820,height:750});
    await p.evaluate(side=>{
      const segments=side?[{x:0,y:0,width:404,height:750},{x:416,y:0,width:404,height:750}]
        :[{x:0,y:0,width:820,height:369},{x:0,y:381,width:820,height:369}];
      Object.defineProperty(window,"viewport",{configurable:true,value:{segments}});
      fold();
    },side);
    await p.waitForFunction(side=>{
      const lenses=app.state.frame.lenses;
      const panel=lenses.find(l=>l.id==="panel").box,dial=lenses.find(l=>l.id==="dial:0").box;
      return side?panel.x>=416&&dial.x+dial.w<=404:panel.y>=381&&dial.y+dial.h<=369;
    },side);
    assert(await p.evaluate(()=>{
      const deck=document.getElementById("deck").getBoundingClientRect();
      return app.state.frame.targets.every(({box})=>box.y+box.h<=deck.top);
    }),"deck covers the panel");
    await shot(side?"book":"tabletop");
  }
  assert.deepEqual(errors,[]);
  assert.equal(await p.locator(".halo").getAttribute("data-renderer"),backend);
  await p.close();
  console.log(backend,scheme,"passed");
  return regular;
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const renderer of ["WebGPU","Canvas"]){
      const light=await proof(browser,renderer,"light");
      const dark=await proof(browser,renderer,"dark");
      assert(!light.equals(dark));
    }
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
