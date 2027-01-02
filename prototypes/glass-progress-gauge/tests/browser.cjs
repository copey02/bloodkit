const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const {mkdirSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const assert=require("node:assert/strict");
const out=resolve(__dirname,"../../../build/glass-progress-gauge");
const captures=resolve(__dirname,"../captures");
mkdirSync(captures,{recursive:true});

const channel=v=>(v/=255)<=.03928?v/12.92:((v+.055)/1.055)**2.4;
// The lowest contrast of the text over any pixel of an empty area.
function contrast(png,x,y,w,h,light){
  let low=21;
  for(let j=Math.ceil(y);j<y+h;j++)for(let i=Math.ceil(x);i<x+w;i++){
    const k=(j*png.width+i)*4,d=png.data;
    const rgb=[d[k],d[k+1],d[k+2]],lum=c=>.05+.2126*channel(c[0])+.7152*channel(c[1])+.0722*channel(c[2]);
    const l=lum(rgb);
    low=Math.min(low,light?l/lum([9,29,53]):lum(rgb.map(v=>v*.14+255*.86))/l);
  }
  return low;
}
async function proof(browser,backend,scheme){
  const p=await browser.newPage({offline:true,colorScheme:scheme,viewport:{width:940,height:660}});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.setDefaultTimeout(8000);
  const drawn=()=>p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
  const idle=async()=>{await drawn();await p.waitForFunction(()=>!app.state.frame.moving&&app.root.querySelector(".halo-photo")&&!app.state.finish.plate.opaque);await drawn()};
  const lens=id=>p.evaluate(id=>app.state.frame.lenses.find(l=>l.id===id),id);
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
    const png=await shot(name),{data,width}=png;
    const panel=await p.evaluate(()=>app.state.frame.lenses.find(l=>l.id==="panel").box);
    const window=(await lens("window")).box,pill=(await lens("selection")).box;
    const last=await p.evaluate(()=>app.state.frame.targets.find(t=>t.id==="channel2").box);
    for(const [what,x,y,w,h] of [["heading",panel.x+190,panel.y+24,60,40],["channel",panel.x+150,panel.y+100,90,10],
      ["infrared",panel.x+150,last.y+16,90,10],["readout",window.x+window.w/2-20,window.y+10,40,12],
      ["selection",pill.x+15,pill.y+pill.h-9,pill.w-30,5]]){
      const low=contrast(png,x,y,w,h,scheme==="light");
      if(process.env.PROBE)console.log(backend,scheme,name,what,low.toFixed(2));
      else assert(low>=4.5,[scheme,name,what,"contrast",low].join(" "));
    }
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
  // A press shows before release, lets go when it slides off and then does nothing. No ring for the mouse.
  const lit=a=>p.evaluate(a=>app.state.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-a)<.001).length,a);
  const ring=()=>p.evaluate(()=>app.state.frame.ink.filter(i=>i.kind==="focus").length);
  const text=()=>p.evaluate(()=>app.state.frame.ink.findLast(i=>i.kind==="text").text);
  const spot=async id=>{const b=await p.locator('[data-id="'+id+'"]').boundingBox();return [b.x+b.width/2,b.y+b.height/2]};
  const rest=[6,6];
  await p.mouse.move(...rest);await drawn();assert.equal(await lit(.08),0);
  await p.mouse.move(...await spot("reset"));await drawn();assert.equal(await lit(.08),1);
  await p.mouse.down();await drawn();assert.equal(await lit(.18),1);assert.equal(await ring(),0);await idle();await shot("pressed");
  await p.mouse.move(...rest);await drawn();assert.equal(await lit(.18),0);await p.mouse.up();await idle();
  assert.equal(await p.evaluate(()=>app.state.frame.targets[0].number),.68);
  // The first name waits. Its neighbor's does not.
  await p.mouse.move(...await spot("loss"));await drawn();assert.notEqual(await text(),"Simulate signal loss");
  await p.waitForFunction(()=>app.state.frame.ink.findLast(i=>i.kind==="text").text==="Simulate signal loss");
  await idle();await shot("name");
  await p.mouse.move(...await spot("finish"));await drawn();assert.equal(await text(),"Complete transfer");
  await p.mouse.move(...rest);await idle();
  // Charts cross-fade for the pointer. Keys land at once, with a ring.
  await p.mouse.click(...await spot("view:2"));
  await p.waitForFunction(()=>{const o=id=>app.state.frame.lenses.find(l=>l.id===id)?.opacity??0;return o("dial:0")>.05&&o("orbit:0")>.05});
  await p.mouse.click(...await spot("view:0"));await idle();assert.equal((await lens("dial:0")).opacity,1);
  await p.keyboard.press("Tab");await p.locator('[data-id="view:0"]').press("ArrowRight");await drawn();
  assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"view:1");assert.equal(await ring(),1);
  assert.equal((await lens("arc:0")).opacity,1);assert.equal(await lens("dial:0"),undefined);
  await p.keyboard.press("ArrowLeft");await drawn();await p.keyboard.press("Escape");
  await p.locator("#seek").press("End");await drawn();assert.equal((await lens("channel0:0")).amount,1);await idle();
  await p.locator("#seek").fill("68");await p.mouse.move(...rest);await idle();
  await p.locator('[data-id="view:1"]').click();
  await p.locator("#seek").fill("43");
  await p.waitForFunction(()=>Math.abs(app.state.frame.lenses.find(l=>l.id==="arc:0")?.amount-.3225)<.001);
  await p.mouse.move(...rest);await p.evaluate(()=>document.activeElement.blur());await idle();await shot("dial");
  await p.locator('[data-id="main"]').click();
  await p.waitForFunction(()=>app.state.frame.lenses.some(l=>l.kind==="bar"&&l.start>.3));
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
      const panel=lenses.find(l=>l.id==="panel").box,dial=lenses.find(l=>l.id==="arc:0").box;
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
    for(const renderer of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"]){
      const [light,dark]=await Promise.all(["light","dark"].map(scheme=>proof(browser,renderer,scheme)));
      assert(!light.equals(dark));
    }
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
