// Offline integration tests for the importable module and both single-file demos.
const {chromium}=require("playwright");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const assert=require("node:assert/strict");
const base=resolve(__dirname,"../../../build/progress-gauge");
const file=name=>pathToFileURL(resolve(base,name)).href;
const tick=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));

async function pixels(p,points){
  const png=await p.screenshot();
  return p.evaluate(async ({data,points})=>{
    const bitmap=await createImageBitmap(await (await fetch("data:image/png;base64,"+data)).blob());
    const canvas=document.createElement("canvas");canvas.width=bitmap.width;canvas.height=bitmap.height;
    const ctx=canvas.getContext("2d");ctx.drawImage(bitmap,0,0);bitmap.close();
    return points.map(([x,y])=>[...ctx.getImageData(Math.floor(x),Math.floor(y),1,1).data].slice(0,3));
  },{data:png.toString("base64"),points});
}

async function hosts(browser){
  const p=await browser.newPage({offline:true,viewport:{width:920,height:570}});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  try{
    // Give the standalone import the same secure context as the file demos.
    await p.goto(file("Halo.css"));
    await p.setContent('<button>Before</button><div id="one"></div><div id="two"></div><button>After</button>');
    await p.addStyleTag({content:readFileSync(resolve(base,"Halo.css"),"utf8")+
      "#one,#two{position:relative;width:520px;height:185px;background:#fff}"});
    const module=readFileSync(resolve(base,"Halo.mjs"),"utf8");
    assert(!module.includes("data:image/jpeg"));
    await p.evaluate(async url=>{
      const {mountHalo}=await import(url);
      window.changes=[];
      window.first=mountHalo(document.querySelector("#one"),{model:{kind:"ring",label:"Upload",value:.17},
        onRenderer:(name,e)=>changes.push([name,e?.message])});
      window.second=mountHalo(document.querySelector("#two"),{model:{kind:"spinner",label:"Loading"},renderer:"canvas"});
    },"data:text/javascript;base64,"+Buffer.from(module).toString("base64"));
    await p.waitForFunction(()=>first.state&&second.state&&!first.state.finish.plate.opaque&&!second.state.finish.plate.opaque);
    await p.evaluate(()=>{document.getElementById("two").hidden=true});
    await tick(p);await tick(p);
    const parked=await p.evaluate(()=>second.state.frame.lenses[0].start);
    await tick(p);
    assert.equal(await p.evaluate(()=>second.state.frame.lenses[0].start),parked);
    await p.evaluate(()=>{document.getElementById("two").hidden=false});
    await p.waitForFunction(a=>second.state.frame.lenses[0].start!==a,parked);
    const upload=p.getByRole("progressbar",{name:"Upload"});
    const loading=p.getByRole("progressbar",{name:"Loading"});
    assert.equal(await upload.getAttribute("aria-valuenow"),"17");
    assert.equal(await loading.getAttribute("aria-valuenow"),null);
    await p.locator("button").first().focus();await p.keyboard.press("Tab");
    assert.equal(await p.evaluate(()=>document.activeElement.textContent),"After");
    await p.evaluate(()=>first.set(.76));await tick(p);
    assert.equal(await upload.getAttribute("aria-valuenow"),"76");
    assert.equal(await p.locator("#one [role=status]").textContent(),"Upload, 76%");
    await p.evaluate(()=>first.set(.77));await tick(p);
    assert.equal(await p.locator("#one [role=status]").textContent(),"Upload, 76%");
    await p.evaluate(()=>{second.set(.25,"complete");first.configure({accent:0xFB508B})});
    await tick(p);
    assert.equal(await loading.getAttribute("aria-valuetext"),"Complete");
    assert.equal(await loading.getAttribute("aria-valuenow"),"100");
    await p.waitForFunction(()=>!second.state.frame.moving);
    assert.equal(await p.evaluate(()=>second.state.finish.style.accent),0x4DD7FF);
    await p.evaluate(()=>first.update({label:"Batch",kind:"activity",bands:[
      {label:"Audio",value:1,color:0x12CC62},{label:"Video",value:.44}]}));
    await tick(p);
    const group=p.getByRole("progressbar",{name:"Batch"});
    assert.equal(await group.getAttribute("aria-valuetext"),"72%, Audio 100%, Video 44%");
    assert.equal(await p.locator("#one .halo-glass").count(),2);
    await p.evaluate(()=>{first.update({label:"Volume",kind:"gauge",value:.53});second.close();second.close()});
    await tick(p);
    assert.equal(await p.locator(".halo").count(),1);
    assert.equal(await p.locator("#one .halo-glass").count(),1);
    await p.waitForFunction(()=>first.root.dataset.renderer==="WebGPU",null,{timeout:6000});
    await p.evaluate(()=>first.close());
    assert.equal(await p.locator(".halo").count(),0);
    assert.deepEqual(errors,[]);
    console.log("Standalone indicators passed isolation, live status, model changes, tab order and teardown");
  }finally{await p.close()}
}

// Read the composed result, including WebGPU canvases. A bright horizon
// should move through the wall of the glass without washing out the text.
const samples=new Map();
async function optics(p,renderer){
  await p.evaluate(()=>{
    const tile=document.createElement("canvas");
    tile.width=920;tile.height=620;
    const g=tile.getContext("2d");
    g.fillStyle="#fff";g.fillRect(0,0,920,620);
    window.white=tile.toDataURL();
    g.fillStyle="#17253b";
    for(let x=0;x<920;x+=16)g.fillRect(x,0,8,620);
    window.stripes=tile.toDataURL();
    app.root.querySelector(".halo-ink").style.visibility="hidden";
    app.viewport({image:stripes,rtl:false,scale:1,reduced:true,opaque:false,hinge:{}});
    app.send("set","progress",.5);
    app.send("press","view:0");app.configure({refraction:0});
  });
  await p.waitForFunction(()=>app.root.querySelector(".halo-photo").src===stripes&&!app.state.finish.plate.opaque);
  await tick(p);
  const points=await p.evaluate(()=>{
    const lens=id=>app.state.frame.lenses.find(l=>l.id===id);
    const {box,width}=lens("dial:0"),r=(box.w-width)/2;
    const sample=[];
    for(let j=0;j<35;j++){
      const a=-Math.PI*(.08+.84*j/35);
      sample.push([box.x+box.w/2+Math.sin(a)*(r+width*.35),box.y+box.h/2-Math.cos(a)*(r+width*.35)]);
    }
    return sample;
  });
  const still=await pixels(p,points);
  await p.evaluate(()=>app.configure({refraction:1}));await tick(p);
  const bent=await pixels(p,points);
  const changed=bent.filter((sample,j)=>Math.abs(sample[0]-still[j][0])>=18).length;
  assert(changed>5,"Backdrop stayed fixed under the ring wall");
  await p.evaluate(()=>{app.viewport({image:white});app.configure({accent:0xFFFFFF});app.send("press","view:1")});
  await p.waitForFunction(()=>app.root.querySelector(".halo-photo").src===white);
  await tick(p);
  const center=await p.evaluate(()=>{
    const b=app.state.frame.lenses.find(l=>l.kind==="gauge").box;
    return [b.x+b.w*.5,b.y+b.h*.5];
  });
  const patch=[];
  for(let x=-50;x<=50;x+=10)for(let y=-28;y<=28;y+=7)patch.push([center[0]+x,center[1]+y]);
  const ink=await pixels(p,patch);
  assert(ink.every(rgb=>Math.max(...rgb)<=119),"Center is too bright for white text");
  await p.evaluate(()=>{app.configure();app.send("set","progress",.68)});
  await tick(p);
  const probes=await p.evaluate(()=>{
    const points=[];
    for(const l of app.state.frame.lenses){
      const b=l.box;
      if(l.kind==="gauge")for(const x of [.12,.32,.50,.81])for(const y of [.25,.37,.52,.78]){
        points.push([b.x+b.w*x,b.y+b.h*y]);
      }
      if(l.kind==="bar")for(const x of [.11,.38,.51,.74,.96])points.push([b.x+b.w*x,b.y+b.h/2]);
    }
    return points;
  });
  const colors=await pixels(p,probes);
  assert(colors[16][2]>colors[16][0]+60&&colors[21][1]>colors[21][0]+60&&colors[26][0]>colors[26][2]+60);
  samples.set(renderer,colors.flat());
  console.log(renderer,"optics:",changed,"of 35 wall samples bent,",ink.length,"readout samples stayed legible");
}

async function verify(browser,renderer,name){
  const p=await browser.newPage({offline:true,hasTouch:true,viewport:{width:920,height:620}});
  const errors=[];
  const el=id=>p.locator('[data-id="'+id+'"]');
  const focus=()=>p.evaluate(()=>document.activeElement?.dataset.id);
  const frame=()=>p.evaluate(()=>app.state.frame);
  const lens=async id=>(await frame()).lenses.find(l=>l.id===id);
  const action=async id=>{await el(id).tap();await tick(p)};
  const key=async k=>{await p.keyboard.press(k);await tick(p)};
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(!/^(file|data|blob):/.test(r.url()))errors.push(r.url())});
  p.setDefaultTimeout(10000);
  try{
    await p.goto(file(name)+(renderer==="Canvas"?"?renderer=canvas":""));
    await p.waitForFunction(r=>app.state&&!app.state.finish.plate.opaque&&app.root.dataset.renderer===r,renderer);
    await tick(p);
    assert.equal(await p.getByRole("progressbar").count(),4);
    assert.equal(await el("total").getAttribute("aria-valuetext"),"Paused, 68%");
    assert.equal(await el("channel0").getAttribute("aria-valuenow"),"91");
    assert.equal(await el("channel2").getAttribute("aria-valuenow"),"45");
    assert(await el("view:0").isChecked());
    assert.equal((await frame()).moving,false);
    await key("Tab");assert.equal(await focus(),"view:0");
    await key("ArrowRight");assert.equal(await focus(),"view:1");
    assert(await el("view:1").isChecked());
    assert.equal((await lens("dial:0")).kind,"gauge");
    await key("End");assert.equal(await focus(),"view:2");
    const a=await lens("dial:0");await tick(p);
    assert.notEqual((await lens("dial:0")).start,a.start);
    await p.emulateMedia({reducedMotion:"reduce"});
    await p.waitForFunction(()=>!app.state.frame.moving);
    const frozen=await frame();await tick(p);
    assert.deepEqual(await frame(),frozen);
    await key("Home");await key("Tab");assert.equal(await focus(),"style");
    await key("Tab");await key("Space");
    assert.equal(await el("total").getAttribute("aria-valuenow"),null);
    await p.waitForFunction(()=>app.state.frame.targets[0].value.startsWith("Receiving"));
    await action("main");
    const amount=await el("total").getAttribute("aria-valuenow");
    assert(+amount>=68);
    await action("loss");
    assert(await el("loss").isDisabled());
    assert.equal(await el("total").getAttribute("aria-valuenow"),amount);
    assert.match(await p.locator(".halo-live").textContent(),/Signal lost/);
    await el("main").evaluate(el=>el.click());await tick(p);
    assert.equal(await el("main").getAttribute("aria-label"),"Pause transfer");
    await action("finish");
    assert.equal(await el("total").getAttribute("aria-valuenow"),"100");
    assert.equal(await el("main").getAttribute("aria-label"),"Replay transfer");
    assert((await frame()).ink.some(i=>i.text==="checkmark"));
    await action("reset");
    assert.equal((await lens("dial:0")).amount,0);
    await p.evaluate(()=>app.send("set","progress",.68));await tick(p);
    // A canceled drag must neither select another mode nor leak a press.
    const x=await el("view:0").boundingBox(),y=await el("view:2").boundingBox();
    await p.mouse.move(x.x+20,x.y+20);await p.mouse.down();
    await p.mouse.move(y.x+20,y.y+20,{steps:4});await p.mouse.up();await tick(p);
    assert(await el("view:2").isChecked());
    const m=await el("main").boundingBox();
    await p.mouse.move(m.x+24,m.y+20);await p.mouse.down();
    await p.evaluate(()=>window.dispatchEvent(new Event("blur")));
    await p.mouse.up();await tick(p);
    assert.equal(await el("main").getAttribute("aria-label"),"Resume transfer");
    await action("style");
    await p.waitForSelector("#glass:modal");
    await p.touchscreen.tap(864,126);
    await p.waitForFunction(()=>!document.querySelector("#glass").open);
    await tick(p);assert.equal(await focus(),"style");
    await key("Space");
    await p.waitForSelector("#glass:modal");
    await p.locator("#width").focus();await key("End");
    assert.equal((await lens("dial:0")).width,36);
    await p.locator("#reset").click();await tick(p);
    assert.equal((await lens("dial:0")).width,18);
    await p.locator("#period").focus();await key("End");
    await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{value:{writeText:async text=>window.copied=text}}));
    await p.locator("#copy").click();
    await p.waitForFunction(()=>window.copied?.includes("period: 4.000")&&!document.querySelector("#glass").open);
    await tick(p);assert.equal(await focus(),"style");
    await p.evaluate(()=>app.viewport({rtl:true}));
    await tick(p);
    await p.evaluate(()=>app.focus("view:2"));
    await key("ArrowRight");assert(await el("view:1").isChecked());
    await action("view:0");assert(await el("view:0").isChecked());
    await p.emulateMedia({contrast:"more",colorScheme:"dark"});
    await p.setViewportSize({width:375,height:720});
    await p.evaluate(()=>app.viewport({rtl:false,scale:1.6}));
    await p.waitForFunction(()=>app.state.file==="Twilight"&&app.state.finish.plate.opaque);
    assert.equal((await frame()).targets.length,12);
    await p.evaluate(()=>app.viewport({hinge:{x:0,y:260,w:375,h:12}}));await tick(p);
    assert((await lens("panel")).box.y>=272);
    const dial=(await lens("dial:0")).box;
    assert(dial.y+dial.h<=260);
    if(name==="Progress.html"){
      await p.setViewportSize({width:320,height:305});
      await p.evaluate(()=>app.viewport({hinge:{}}));await tick(p);
      await action("details");assert.equal(await p.getByRole("progressbar").count(),1);
      await key("ArrowRight");assert(await el("view:1").isChecked());
      await action("details");assert.equal(await p.getByRole("progressbar").count(),4);
      await p.setViewportSize({width:920,height:620});
      await p.emulateMedia({contrast:"no-preference",reducedMotion:"no-preference"});
      await optics(p,renderer);
    }
    assert.equal(await p.locator(".halo").getAttribute("data-renderer"),renderer);
    assert.deepEqual(errors,[]);
    console.log(name,renderer,"passed touch, keyboard, assistive input, transfer states, style, RTL and fold tests");
  }catch(e){
    console.error(name,renderer,errors,await p.evaluate(()=>[document.activeElement?.dataset.id,
      document.querySelector(".halo")?.dataset.renderer]));throw e;
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    await hosts(browser);
    for(const renderer of ["WebGPU","Canvas"])for(const name of ["Progress.html","Inline.html"])
      await verify(browser,renderer,name);
    const gpu=samples.get("WebGPU"),cpu=samples.get("Canvas");
    const delta=gpu.map((n,i)=>Math.abs(n-cpu[i]));
    const mean=delta.reduce((a,b)=>a+b,0)/delta.length;
    console.log(delta.length,"channel samples, renderer difference",mean.toFixed(2),"mean,",Math.max(...delta),"maximum");
    assert(mean<3&&Math.max(...delta)<=12);
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
