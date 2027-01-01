// Run with a local Playwright install and Chrome. No network or server.
const {chromium}=require("playwright");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const base=resolve(__dirname,"../../../build/glass-color-picker");
const file=name=>pathToFileURL(resolve(base,name)).href;
const view={width:880,height:636};
const node=(p,id)=>p.locator('[data-id="'+id+'"]');
const state=p=>p.evaluate(()=>app.snapshot());
async function settle(p){
  await p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
  await p.waitForFunction(()=>app.state&&!app.state.frame.moving);
}
async function hit(p,id,tap=false){
  if(tap)await node(p,id).tap();else await node(p,id).click();
  await settle(p);
}
const ramp=(p,id)=>p.evaluate(k=>{
  const r=app.state.ramps.find(item=>item.id===k);
  const parent=app.root.getBoundingClientRect();
  return {...r.box,x:r.box.x+parent.x,y:r.box.y+parent.y,radius:r.radius};
},id);
const samples=[];
async function pixels(p,points){
  const shot=await p.screenshot();
  return p.evaluate(async ({data,points})=>{
    const img=new Image();img.src="data:image/png;base64,"+data;await img.decode();
    const c=document.createElement("canvas");
    c.width=img.width;c.height=img.height;
    const g=c.getContext("2d");g.drawImage(img,0,0);
    return points.map(([x,y])=>[...g.getImageData(Math.floor(x),Math.floor(y),1,1).data].slice(0,3));
  },{data:shot.toString("base64"),points});
}
function closeColor(actual,expected,slack=2){
  assert(actual.every((n,i)=>Math.abs(n-expected[i])<=slack),JSON.stringify({actual,expected,slack}));
}
async function optics(p){
  const well=await ramp(p,"current"),field=await ramp(p,"plane"),a=await ramp(p,"alpha");
  const mid=b=>[b.x+b.w*.5,b.y+b.h*.5];
  const list=[mid(well),[a.x+6,a.y+2],[a.x+11,a.y+2]];
  for(let y=1;y<10;y++)for(let x=1;x<16;x++)list.push([field.x+field.w*x/16,field.y+field.h*y/10]);
  const before=await pixels(p,list);
  closeColor(before[0],[216,90,141]);
  assert(Math.abs(before[1][0]-before[2][0])>35,"checkerboard must be visible");
  const x=Math.floor(field.x+field.w*.4),y=Math.floor(field.y+field.h*.55);
  await p.mouse.move(x,y);await p.mouse.down();await settle(p);
  assert((await ramp(p,"plane")).radius>30);
  const [center,left,right]=await pixels(p,[[x,y],[x-8,y],[x+8,y]]);
  const rgba=(await state(p)).model.rgba;
  closeColor(center,[rgba>>>24,rgba>>>16&255,rgba>>>8&255],3);
  assert(left[1]>right[1]&&left[1]-right[1]<6,"magnifier must sample a narrower area of the gradient");
  await p.mouse.up();await settle(p);
  assert((await ramp(p,"plane")).radius<16);
  await hit(p,"undo");
  await p.evaluate(()=>app.configure({tint:.8,blur:20}));await settle(p);
  const glass=await p.locator("[data-lens=body]").boundingBox();
  const high=await p.screenshot({clip:glass});
  await p.evaluate(()=>app.configure());await settle(p);
  assert(!(await p.screenshot({clip:glass})).equals(high));
  samples.push(before.flat());
}
async function gestures(p){
  const r=await ramp(p,"plane");
  const start=(await state(p)).model.rgba;
  await p.mouse.move(r.x+40,r.y+40);await p.mouse.down();
  await p.mouse.move(r.x+r.w*.8,r.y+r.h*.65,{steps:9});
  assert.notEqual((await state(p)).model.rgba,start);
  await p.keyboard.press("Escape");await p.mouse.up();await settle(p);
  assert.equal((await state(p)).model.rgba,start);
  await p.evaluate(()=>{window.changes.length=window.inputs.length=0});
  await p.mouse.move(r.x+65,r.y+66);await p.mouse.down();
  await p.mouse.move(r.x+r.w+42,r.y+r.h+38,{steps:9});
  await p.mouse.up();await settle(p);
  assert.equal((await state(p)).css,"#000000");
  assert.deepEqual(await p.evaluate(()=>window.changes),[255]);
  assert(await p.evaluate(()=>window.inputs.length>3));
  await hit(p,"undo");
  assert.equal((await state(p)).model.rgba,start);
  const a=await ramp(p,"alpha");
  await p.touchscreen.tap(a.x+a.w*.5,a.y+a.h*.5);await settle(p);
  assert(Math.abs(((await state(p)).model.rgba&255)-128)<=1);
  await hit(p,"undo",true);
  await node(p,"saturation").focus();
  const sat=(await state(p)).sample.saturation;
  await p.keyboard.press("ArrowLeft");await p.keyboard.press("ArrowUp");
  assert(Math.abs((await state(p)).sample.saturation-sat+.01)<.0001);
  await node(p,"brightness").focus();
  await p.keyboard.press("End");assert.equal((await state(p)).sample.value,1);
}
async function entry(p){
  const field=node(p,"value");
  await field.fill("#ABCDEFAA");await settle(p);
  assert.equal((await state(p)).css,"#ABCDEFAA");
  await field.press("Enter");await settle(p);
  assert.equal((await state(p)).editing,false);
  await field.fill("oops");await settle(p);
  assert.equal(await field.getAttribute("aria-invalid"),"true");
  assert.equal((await state(p)).css,"#ABCDEFAA");
  await field.press("Escape");await settle(p);
  assert.equal(await field.inputValue(),"#ABCDEFAA");
  await hit(p,"sliders");
  assert.equal((await state(p)).model.rgb,true);
  await field.fill("rgb(18 52 86 / 50%)");await settle(p);
  assert.equal((await state(p)).model.rgba,0x12345680);
  assert.equal(await field.inputValue(),"rgb(18 52 86 / 50%)");
  await hit(p,"done");assert(!(await state(p)).editing);
  await node(p,"red").evaluate(el=>{el.value=255;el.dispatchEvent(new Event("change",{bubbles:true}))});
  await settle(p);assert.equal((await state(p)).model.rgba,0xff345680);
  await node(p,"green").focus();await p.keyboard.press("ArrowUp");await settle(p);
  assert.equal((await state(p)).model.rgba,0xff355680);
  await p.keyboard.press("Control+z");await settle(p);
  assert.equal((await state(p)).model.rgba,0xff345680);
  await hit(p,"format");assert.equal(await field.inputValue(),"#FF345680");
  await field.fill("#fff0");await field.press("Enter");await settle(p);
  await hit(p,"white");assert((await state(p)).light.ratio>=4.5);
  await hit(p,"white");assert((await state(p)).light.ratio>=7);
  await node(p,"black").evaluate(el=>el.click());await settle(p);
  assert((await state(p)).dark.ratio>=4.5);
}
async function saved(p){
  const field=node(p,"value");
  await field.fill("#AB129970");await field.press("Enter");await settle(p);
  const before=(await state(p)).model.swatches;
  await hit(p,"save",true);assert.deepEqual((await state(p)).model.swatches,[0xab129970,...before]);
  await hit(p,"swatches");await hit(p,"next");
  await hit(p,"prev");await hit(p,"swatch-1");
  assert.equal((await state(p)).model.rgba,before[0]);
  await hit(p,"swatch-0");await hit(p,"save");assert.deepEqual((await state(p)).model.swatches,before);
  await hit(p,"undo");assert.equal((await state(p)).model.swatches[0],0xab129970);
  await p.reload();await p.waitForFunction(()=>app.state&&!app.state.finish.plate.opaque);await settle(p);
  assert.deepEqual((await state(p)).model.swatches,[0xab129970,...before]);
  await hit(p,"swatch-0");assert.equal((await state(p)).model.rgba,0xab129970);
  await p.evaluate(()=>{Storage.prototype.setItem=()=>{throw new DOMException("Storage denied")}});
  await node(p,"save").focus();await p.keyboard.press("Control+s");await settle(p);
  assert.deepEqual((await state(p)).model.swatches,before);
  assert.match(await p.locator("#message").textContent(),/this session only/);
  await p.keyboard.press("Control+z");await settle(p);
  assert.equal((await state(p)).model.swatches[0],0xab129970);
  await hit(p,"swatches");
  await node(p,"swatch-0").focus();await p.keyboard.press("End");await settle(p);
  assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"swatch-24");
  await p.setViewportSize({width:299,height:394});await settle(p);
  assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"swatch-24");
  await p.setViewportSize(view);await settle(p);
  assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"swatch-24");
}
async function settings(p){
  await hit(p,"copy");assert.equal(await p.evaluate(()=>window.copied),(await state(p)).css);
  await p.evaluate(()=>window.denyCopy=true);
  await hit(p,"copy");assert.equal(await p.locator("#manual textarea").inputValue(),(await state(p)).css);
  await p.keyboard.press("Escape");await p.evaluate(()=>window.denyCopy=false);
  await hit(p,"style");
  assert(await p.locator("#glass").isVisible());
  await p.locator("#loupe").fill("82");await settle(p);
  assert.equal(await p.evaluate(()=>app.state.style.loupe),82);
  await p.keyboard.press("Escape");await settle(p);
  assert.equal(await p.evaluate(()=>app.state.style.loupe),64);
  await hit(p,"style");await p.locator("#copy").click();await settle(p);
  assert.match(await p.evaluate(()=>window.copied),/^opalkit\.Style/);
}
async function adapt(p){
  const rgba=(await state(p)).model.rgba;
  await p.setViewportSize({width:390,height:780});await settle(p);
  await hit(p,"sliders",true);await hit(p,"spectrum",true);
  const r=await ramp(p,"plane");
  await p.mouse.move(r.x+22,r.y+39);await p.mouse.down();
  await p.setViewportSize({width:744,height:390});await settle(p);await p.mouse.up();
  assert.equal((await state(p)).model.rgba,rgba);
  await p.evaluate(()=>app.update({hinge:{x:360,y:0,w:24,h:390},scale:2.5,rtl:true,reduced:true}));
  await settle(p);
  assert(await p.locator("[data-lens=other]").count());
  await hit(p,"sliders");
  const b=await node(p,"red").boundingBox();
  await p.touchscreen.tap(b.x+4,b.y+22);await settle(p);
  assert.equal((await state(p)).model.rgba>>>24,255);
  await p.emulateMedia({contrast:"more",reducedMotion:"reduce"});await settle(p);
  assert(await p.evaluate(()=>app.state.finish.plate.opaque));
  await hit(p,"swatches");assert(!await p.evaluate(()=>app.state.frame.moving));
}
async function run(browser,renderer,page){
  const p=await browser.newPage({offline:true,hasTouch:true,viewport:view});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  p.setDefaultTimeout(9000);
  try{
    await p.addInitScript(()=>{
      window.changes=[];window.inputs=[];
      document.addEventListener("colorchange",e=>window.changes.push(e.detail));
      document.addEventListener("colorinput",e=>window.inputs.push(e.detail));
      Object.defineProperty(navigator,"clipboard",{value:{async writeText(text){
        if(window.denyCopy)throw Error("No permission");
        window.copied=text;
      }}});
    });
    await p.goto(file(page)+(renderer==="Canvas"?"?renderer=canvas":""));
    await p.waitForFunction(target=>document.querySelector(".opal")?.dataset.renderer===target&&app.state&&!app.state.finish.plate.opaque,renderer);
    await settle(p);
    if(page==="Opal.html")await optics(p);
    await gestures(p);await entry(p);await saved(p);await settings(p);await adapt(p);
    assert.equal(await p.locator(".opal").getAttribute("data-renderer"),renderer);
    assert.deepEqual(errors,[]);
    console.log(page,renderer,"passed offline including saved colors, gestures, typing, contrast, accessibility and style export");
  }finally{await p.close()}
}
async function embeds(browser){
  const p=await browser.newPage({offline:true,viewport:view});
  try{
    await p.setContent('<section></section><section></section><style>section{position:relative;display:inline-block;width:410px;height:600px}</style>');
    await p.addStyleTag({path:resolve(base,"Opal.css")});
    await p.evaluate(async src=>{
      const url=URL.createObjectURL(new Blob([src],{type:"text/javascript"}));
      const api=await import(url);URL.revokeObjectURL(url);
      const [a,b]=document.querySelectorAll("section");
      window.first=api.mountOpal(a,{model:{rgba:0xff0000ff,swatches:[]}});
      window.second=api.mountOpal(b,{model:{rgba:0xffffffff}});
    },readFileSync(resolve(base,"Opal.mjs"),"utf8"));
    await p.waitForFunction(()=>first.state&&second.state);
    assert(await p.evaluate(()=>first.state.finish.plate.opaque));
    await p.locator("[data-id=save]").first().click();
    assert.deepEqual(await p.evaluate(()=>first.snapshot().model.swatches),[0xff0000ff]);
    assert.deepEqual(await p.evaluate(()=>second.snapshot().model.swatches),[]);
    await p.evaluate(()=>{first.close();first.close();second.close()});
    assert.equal(await p.locator(".opal").count(),0);
    console.log("Two independent image-free mounts and disposal passed");
  }finally{await p.close()}
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const renderer of ["WebGPU","Canvas"])for(const page of ["Opal.html","Inline.html"])await run(browser,renderer,page);
    const delta=samples[0].reduce((n,v,i)=>n+Math.abs(v-samples[1][i]),0)/samples[0].length;
    assert(delta<3);console.log("Mean absolute spectrum difference",delta.toFixed(2),"/ 255");
    await embeds(browser);
  }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
