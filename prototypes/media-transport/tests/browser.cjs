// Local Chrome with WebGPU and Playwright. All requests are offline.
const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const {chromium}=require("playwright"),{pathToFileURL}=require("node:url");
const dir=path.resolve(__dirname,"../../../build/media-transport");
async function standalone(browser){
  const page=await browser.newPage({viewport:{width:700,height:608},offline:true});
  try{
    await page.setContent('<div id="one"></div><div id="two"></div>');
    await page.addStyleTag({content:fs.readFileSync(path.join(dir,"Cadence.css"),"utf8")+
      "body{margin:0} #one,#two{position:relative;height:300px}"});
    const code=fs.readFileSync(path.join(dir,"Cadence.mjs"),"utf8");
    const track=require("../art/Pacific.json");
    await page.evaluate(async({code,track})=>{
      const url=URL.createObjectURL(new Blob([code],{type:"text/javascript"}));
      const {mountTransport}=await import(url);URL.revokeObjectURL(url);
      window.commands=[];
      window.a=mountTransport(document.querySelector("#one"),{track,webgpu:false,onCommand:r=>commands.push(r)});
      window.b=mountTransport(document.querySelector("#two"),{track:{...track,second:""},start:17,webgpu:false});
    },{code,track});
    assert.equal(await page.locator("#two button").count(),4);
    assert.equal(await page.locator("#one .cadence").getAttribute("aria-label"),"Pacific Run by Night Signal");
    // An idle frame should still animate the next interaction. Sample
    // synchronously so an unusually slow test runner cannot hide a snap.
    await page.waitForTimeout(430);
    assert(await page.evaluate(()=>{
      document.querySelector('#one [data-action="play"]').click();
      return a.frame.moving&&a.frame.morph<.1;
    }));
    assert(await page.evaluate(()=>a.playback.playing&&!b.playback.playing));
    await page.evaluate(()=>{a.report(0,23);b.update({style:{width:370}})});
    assert.equal(await page.evaluate(()=>a.playback.time),23);
    assert.equal(await page.evaluate(()=>b.playback.time),17);
    assert(await page.evaluate(()=>b.frame.layout.compact));
    // Direction changes should mirror controls within the chosen pane.
    // The physical hinge itself does not move.
    assert(await page.evaluate(()=>{
      document.querySelector("#one").dir="rtl";
      return [250,430].every(x=>{
        const hinge={x,y:0,w:20,h:300};
        a.update({hinge});
        const boxes=[a.frame.layout.bar,...a.frame.targets.map(t=>t.box)];
        a.send("down","time",.95);
        boxes.push(a.frame.tip);
        a.send("cancel");
        return boxes.every(r=>r.w>0&&(x<350?r.x>=x+20:r.x+r.w<=x));
      });
    }),"RTL controls and scrubbing lens must clear an off-center hinge");
    await page.evaluate(()=>{a.close();b.close();a.close()});
    assert.equal(await page.locator(".cadence").count(),0);
    assert(await page.evaluate(()=>!commands.at(-1).playing));
    console.log("Independent mounts, RTL hinge placement and cleanup passed");
  }finally{await page.close()}
}

async function failedOutput(browser){
  const page=await browser.newPage({viewport:{width:375,height:720},offline:true});
  try{
    await page.addInitScript(()=>{
      const Audio=window.AudioContext;
      window.routes=[];
      window.AudioContext=class extends Audio{
        constructor(options){
          super({sinkId:{type:"none"}});
          this.stalled=routes.length===0;
          routes.push(options?.sinkId?.type||"default");
        }
        get currentTime(){return this.stalled?0:super.currentTime}
      };
    });
    const url=pathToFileURL(path.join(dir,"Inline.html"));
    url.searchParams.set("renderer","canvas");
    await page.goto(url.href);
    await page.locator('[data-action="b"]').click();
    await page.locator('[data-action="play"]').click();
    await page.locator("#retry").waitFor({timeout:9000});
    assert(await page.evaluate(()=>!player.playback.playing&&player.playback.time===32));
    await page.locator("#retry").click();
    await page.waitForFunction(()=>player.playback.time>32.1);
    const resumed=await page.evaluate(()=>player.playback);
    assert(resumed.playing&&resumed.source_b&&resumed.volume===0);
    await page.keyboard.press("m");
    await page.waitForFunction(t=>player.playback.time>t+.15,resumed.time);
    assert.deepEqual(await page.evaluate(()=>routes),["default","none","default"]);
    assert(await page.evaluate(()=>player.playback.volume===.65&&player.playback.source_b));
    console.log("Stalled output, silent retry and unmute passed");
  }finally{await page.close()}
}

async function exercise(browser,name,gpu){
  const page=await browser.newPage({viewport:{width:920,height:680},hasTouch:true,offline:true,
    deviceScaleFactor:name==="Inline.html"?1:2,colorScheme:gpu?"light":"dark"});
  const problems=[];
  page.on("pageerror",e=>problems.push(e.message));
  page.on("console",e=>{if(e.type()==="error")problems.push(e.text())});
  page.setDefaultTimeout(8000);
  const state=()=>page.evaluate(()=>player.playback);
  const key=k=>page.keyboard.press(k),button=id=>page.locator('[data-action="'+id+'"]');
  const aim=async (id,ratio=.5)=>{
    const r=await button(id).boundingBox();
    assert(r.width>=43.99&&r.height>=43.99);
    return [r.x+r.width*ratio,r.y+r.height/2];
  };
  const click=id=>button(id).click();
  const settle=()=>page.waitForFunction(()=>!player.frame.moving);
  try{
    const url=pathToFileURL(path.join(dir,name));
    if(!gpu)url.searchParams.set("renderer","canvas");
    // A silent Web Audio sink renders real samples on headless machines
    // where a muted system output may never advance currentTime.
    await page.addInitScript(()=>{
      const Native=window.AudioContext,create=Native.prototype.createBufferSource;
      window.AudioContext=class extends Native{constructor(){super({sinkId:{type:"none"}})}};
      window.starts=[];
      window.AudioContext.prototype.createBufferSource=function(){
        const source=create.call(this),start=source.start.bind(source);
        source.start=(time,at)=>{
          const data=source.buffer.getChannelData(0);
          let energy=0;
          for(let i=0;i<data.length;i+=97)energy+=data[i]*data[i];
          starts.push({time,at,energy,duration:source.buffer.duration});
          return start(time,at);
        };
        return source;
      };
    });
    await page.goto(url.href);
    await page.waitForSelector(gpu?'[data-renderer="WebGPU"]':'[data-renderer="Canvas"]');
    await page.waitForFunction(()=>art.complete&&art.naturalWidth>0);
    const rail=page.locator(".cadence-glass.bar");
    await rail.waitFor();
    assert(gpu?await rail.evaluate(el=>!!el.getContext("webgpu")):await rail.evaluate(el=>!!el.getContext("2d")));
    assert.deepEqual((await state()).time,32);
    assert.equal(await button("a").getAttribute("aria-pressed"),"true");
    assert.equal(await button("time").getAttribute("aria-valuetext"),"0:32 of 1:36, Coast Road");
    await click("play");
    await page.waitForFunction(()=>player.playback.time>32.08&&player.frame.morph>.97);
    const play=await state();
    const starts=await page.evaluate(()=>window.starts);
    assert.equal(starts.length,2);
    assert(starts.every(a=>a.energy>20&&Math.abs(a.duration-96)<.05));
    assert(Math.abs(starts[0].energy-starts[1].energy)>1);
    assert.equal(starts[0].time,starts[1].time);
    assert.equal(starts[0].at,32);
    await click("b");
    const after=await state();
    assert(after.playing&&after.source_b&&after.time>=play.time&&after.time<play.time+2);
    assert.equal(await page.evaluate(()=>starts.length),2);
    await key("Space");
    assert(!(await state()).playing);
    await settle();
    const paused=await state();
    await click("forward");
    assert(Math.abs((await state()).time-paused.time-10)<.01);
    await click("back");await key("ArrowLeft");await key("ArrowRight");
    assert(Math.abs((await state()).time-paused.time)<.01);
    await key("m");assert.equal((await state()).volume,0);
    await key("m");await key("ArrowDown");assert(Math.abs((await state()).volume-.60)<.001);
    await key("ArrowUp");await key("a");assert(!(await state()).source_b);
    await click("volume");await settle();
    await page.mouse.move(...await aim("gain",.15));await page.mouse.down();
    await page.mouse.move(...await aim("gain",.35),{steps:4});
    assert(Math.abs((await state()).volume-.35)<.02);
    await key("Escape");await page.mouse.up();assert(Math.abs((await state()).volume-.65)<.001);
    await page.touchscreen.tap(...await aim("gain",.72));
    assert(Math.abs((await state()).volume-.72)<.02);
    await key("Escape");await settle();assert(await button("gain").isHidden());
    await key("Space");await page.waitForFunction(()=>!!deck.clock());
    await page.mouse.move(...await aim("time",.5));await page.mouse.down();
    const held=await state();assert(!held.playing);
    await page.mouse.move(...await aim("time",.86),{steps:4});
    assert(await page.evaluate(()=>player.frame.scrubbing&&player.frame.chapter==="Homebound"));
    assert(await button("a").isHidden()&&await button("b").isHidden());
    assert.equal((await state()).time,held.time);
    await key("Escape");await page.mouse.up();assert((await state()).playing);
    assert.equal((await state()).seek,held.seek);
    await key("Space");
    await page.mouse.move(...await aim("time",.2));await page.mouse.down();
    await page.mouse.move(...await aim("time",.75),{steps:5});await page.mouse.up();
    assert(Math.abs((await state()).time-72)<.4);
    assert.equal((await state()).seek,held.seek+1);
    await key("End");assert.equal((await state()).time,96);
    await key("Space");await page.waitForFunction(()=>player.playback.playing&&player.playback.time<2);
    await key("Space");await key("Home");assert.equal((await state()).time,0);
    const chapters=page.locator("#chapters");
    await page.locator("#marks").focus();await key("Enter");
    assert(await chapters.isVisible());
    assert.match(await chapters.locator("[aria-current=true]").textContent(),/Overlook/);
    await key("ArrowDown");await key("ArrowDown");await key("Enter");
    assert(await chapters.isHidden());
    assert(Math.abs((await state()).time-43.2)<.01);
    await page.locator("#marks").click();
    assert.match(await chapters.locator("[aria-current=true]").textContent(),/Blue Hour/);
    await key("Escape");assert(await chapters.isHidden());
    await page.setViewportSize({width:390,height:784});
    await page.waitForFunction(()=>art.naturalWidth<art.naturalHeight&&player.frame.layout.compact);
    await page.emulateMedia({reducedMotion:"reduce",contrast:"more"});
    await page.touchscreen.tap(...await aim("b"));assert((await state()).source_b);
    await page.touchscreen.tap(...await aim("play"));
    assert(await page.evaluate(()=>!player.frame.moving&&player.frame.morph===1));
    await page.touchscreen.tap(...await aim("play"));
    await page.evaluate(()=>{document.querySelector("#stage").dir="rtl";player.update()});
    assert((await aim("a"))[0]>(await aim("b"))[0]);
    await page.touchscreen.tap(...await aim("time",.25));
    assert(Math.abs((await state()).time-72)<.7);
    await page.locator("#tune").click();await page.locator("#tint").fill("0.29");
    assert.match(await page.locator("#code").inputValue(),/tint: 0.290/);
    await page.locator("#reset").click();await key("Escape");
    assert(await page.locator("#panel").isHidden());
    assert.deepEqual(problems,[]);
    console.log(name,gpu?"WebGPU":"Canvas","synchronized audio, keyboard, scrub, touch and RTL passed");
  }catch(e){
    console.error(name,gpu?"WebGPU":"Canvas",problems,await state().catch(()=>null));throw e;
  }finally{await page.close()}
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true,args:["--mute-audio"]});
  try{
    await standalone(browser);
    await failedOutput(browser);
    for(const name of ["Player.html","Inline.html"])for(const gpu of [false,true])await exercise(browser,name,gpu);
  }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
