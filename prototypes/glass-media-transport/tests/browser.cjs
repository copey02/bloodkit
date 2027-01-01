// Local Chrome with WebGPU and Playwright. All requests are offline.
const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const {chromium}=require("playwright"),{pathToFileURL}=require("node:url");
const dir=path.resolve(__dirname,"../../../build/glass-media-transport");
async function standalone(browser){
  const page=await browser.newPage({viewport:{width:700,height:608},offline:true});
  try{
    await page.setContent('<button id="under">Document</button><div id="one"></div><div id="two"></div><div id="player"></div>');
    await page.addStyleTag({content:fs.readFileSync(path.join(dir,"CadenceMini.css"),"utf8")+
      "body{margin:0} #one,#two{position:relative;height:300px;pointer-events:none}"+
      "#under{position:absolute;inset:0}"});
    const code=fs.readFileSync(path.join(dir,"CadenceMini.mjs"),"utf8");
    const track=require("../../media-transport/art/Pacific.json");
    await page.evaluate(async({code,track})=>{
      const url=URL.createObjectURL(new Blob([code],{type:"text/javascript"}));
      const {mountMini}=await import(url);URL.revokeObjectURL(url);
      window.commands=[];
      window.a=mountMini(document.querySelector("#one"),{track,webgpu:false,onCommand:r=>commands.push(r)});
      window.b=mountMini(document.querySelector("#two"),{track:{...track,second:""},start:17,webgpu:false});
    },{code,track});
    assert.equal(await page.locator("#player").evaluate(node=>node.offsetHeight),0,
      "The reusable CSS must leave a host page's own player alone");
    assert.equal(await page.locator("#two button").count(),3);
    assert.equal(await page.locator("#one .cadence").getAttribute("aria-label"),"Pacific Run by Night Signal");
    // A floating player blocks the document under its glass, leaving
    // the surrounding page and the pill's rounded corners interactive.
    const behind=await page.evaluate(()=>{
      const b=a.frame.layout.bar;
      const at=(x,y)=>document.elementFromPoint(x,y)?.id==="under";
      return [at(8,8),at(b.x+1,b.y+1),at(b.x+b.w/2,b.y+3)];
    });
    assert.deepEqual(behind,[true,true,false]);
    // An idle frame should still animate the next interaction. Sample
    // synchronously so an unusually slow test runner cannot hide a snap.
    await page.waitForTimeout(430);
    assert(await page.evaluate(()=>{
      document.querySelector('#one [data-action="play"]').click();
      return a.frame.moving&&a.frame.morph<.1;
    }));
    assert(await page.evaluate(()=>a.playback.playing&&!b.playback.playing));
    await page.waitForFunction(()=>!a.frame.moving);
    await page.waitForTimeout(380);
    assert(await page.evaluate(()=>{
      a.send("press","expand");
      return a.frame.moving&&a.frame.layout.progress<.12;
    }),"A host that pushes its own clock can idle between frames");
    await page.waitForFunction(()=>!a.frame.moving);
    await page.evaluate(()=>{a.report(0,23);b.update({style:{width:370}})});
    assert.equal(await page.evaluate(()=>a.playback.time),23);
    assert.equal(await page.evaluate(()=>b.playback.time),17);
    assert(await page.evaluate(()=>b.frame.layout.bar.w===354&&!b.frame.expanded));
    // Direction changes should mirror controls within the chosen pane.
    // The physical hinge itself does not move.
    assert(await page.evaluate(()=>{
      document.querySelector("#one").dir="rtl";
      return [250,430].every(x=>{
        const hinge={x,y:0,w:20,h:300};
        a.update({hinge});
        if(!a.frame.expanded)a.send('key','expand');
        const boxes=[a.frame.layout.bar,...a.frame.targets.map(t=>t.box)];
        a.send("down","time",.95);
        boxes.push(a.frame.layout.wave);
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
  const page=await browser.newPage({viewport:{width:402,height:720},offline:true});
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
    await page.keyboard.press("e");await page.keyboard.press(".");
    await page.locator('[data-action="b"]').click();
    await page.locator('[data-action="play"]').click();
    await page.locator("#retry").waitFor({timeout:9000});
    assert(await page.evaluate(()=>!player.playback.playing&&player.playback.time===32));
    await page.locator("#retry").click();
    await page.waitForFunction(()=>player.playback.time>32.1);
    const resumed=await page.evaluate(()=>player.playback);
    assert(resumed.playing&&resumed.rate===1.25&&resumed.source_b&&resumed.volume===0);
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
      window.starts=[];window.sources=[];
      window.AudioContext.prototype.createBufferSource=function(){
        const source=create.call(this),start=source.start.bind(source);
        source.start=(time,at)=>{
          const data=source.buffer.getChannelData(0);
          let energy=0;
          for(let i=0;i<data.length;i+=97)energy+=data[i]*data[i];
          starts.push({time,at,energy,duration:source.buffer.duration});sources.push(source);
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
    assert.equal(await button("expand").getAttribute("aria-expanded"),"false");
    assert(await button("time").isHidden());
    await key("s");
    assert.equal(await page.evaluate(()=>document.activeElement.dataset.action),"1×");
    await key("ArrowRight");await key("Enter");
    assert.equal((await state()).rate,1.25);
    await key("0");await key("Escape");
    assert(await button("time").isHidden());
    const [x,y]=await aim("handle",.2);
    await page.mouse.move(x,y);await page.mouse.down();await page.mouse.move(x,y-82,{steps:4});
    const half=await page.evaluate(()=>player.frame.layout);
    assert(half.progress>.3&&half.progress<.52);
    await page.mouse.move(x,y-175,{steps:4});await page.mouse.up();await settle();
    assert.equal(await button("expand").getAttribute("aria-expanded"),"true");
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
    await click("expand");await settle();
    assert((await state()).playing&&await button("time").isHidden());
    await page.touchscreen.tap(...await aim("handle"));await settle();
    assert(await button("time").isVisible());
    await click("speed");await click("1.5×");
    assert.equal((await state()).rate,1.5);
    // AudioParam changes are visible after the next render quantum.
    await page.waitForFunction(()=>sources.every(s=>s.playbackRate.value===1.5));
    assert.equal(await page.evaluate(()=>starts.length),2);
    const delta=await page.evaluate(async()=>{
      const first=deck.clock().time,t=sources[0].context.currentTime;
      await new Promise(resolve=>setTimeout(resolve,300));
      return (deck.clock().time-first)/(sources[0].context.currentTime-t);
    });
    assert(Math.abs(delta-1.5)<.1);
    await key(",");assert.equal((await state()).rate,1.25);
    await key(".");await key(".");assert.equal((await state()).rate,2);
    await key("0");assert.equal((await state()).rate,1);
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
    await button("speed").focus();await key("Enter");
    assert.equal(await page.evaluate(()=>document.activeElement.dataset.action),"1×");
    await key("ArrowRight");await key("Enter");assert.equal((await state()).rate,1.25);
    assert.equal(await page.evaluate(()=>document.activeElement.dataset.action),"speed");
    await key("s");
    // Pull back a few points. The rate labels and glass should still
    // be fading even after the hit regions have been disarmed.
    const [hx,hy]=await aim("handle",.2);
    await page.mouse.move(hx,hy);await page.mouse.down();await page.mouse.move(hx,hy+8);
    assert(await page.evaluate(()=>player.frame.rates.length===6&&
      player.frame.layout.footer_opacity>0&&!player.frame.targets.some(t=>t.id.endsWith("×"))));
    assert(await page.locator(".cadence-glass.selected").isVisible());
    await key("Escape");await page.mouse.up();await settle();
    await key("Escape");assert(await button("gain").isVisible());
    await page.mouse.move(...await aim("gain",.15));await page.mouse.down();
    await page.mouse.move(...await aim("gain",.35),{steps:4});
    assert(Math.abs((await state()).volume-.35)<.02);
    await key("Escape");await page.mouse.up();assert(Math.abs((await state()).volume-.65)<.001);
    await page.touchscreen.tap(...await aim("gain",.72));
    assert(Math.abs((await state()).volume-.72)<.02);
    await key("Escape");await settle();assert(await button("gain").isHidden());
    await key("e");await key("Space");await page.waitForFunction(()=>!!deck.clock());
    await page.mouse.move(...await aim("time",.5));await page.mouse.down();
    const held=await state();assert(!held.playing);
    await page.mouse.move(...await aim("time",.86),{steps:4});
    assert(await page.evaluate(()=>player.frame.scrubbing&&player.frame.chapter==="Homebound"));
    assert.match(await button("time").getAttribute("aria-valuetext"),/Homebound/);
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
    await page.waitForFunction(()=>player.frame.layout.bar.w<360);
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
    await page.setViewportSize({width:320,height:568});
    await button("mix").waitFor();
    await page.touchscreen.tap(...await aim("mix"));assert.equal((await state()).source_b,false);
    await key("Escape");assert(!await button("mix").isVisible());
    await click("expand");assert(await button("mix").isVisible());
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
    for(const name of ["Mini.html","Inline.html"])for(const gpu of [false,true])await exercise(browser,name,gpu);
  }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
