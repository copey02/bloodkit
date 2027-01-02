const assert=require("node:assert/strict");
const {mkdirSync,readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const out=resolve(__dirname,"../../../build/glass-composer");
const folder=resolve(__dirname,"../captures");
mkdirSync(folder,{recursive:true});
async function check(browser,backend,scheme){
  const p=await browser.newPage({offline:true,colorScheme:scheme,viewport:{width:860,height:560},reducedMotion:"reduce"});
  p.setDefaultTimeout(6000);
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  const idle=()=>p.waitForFunction(()=>frame&&!raf&&!frame.moving&&art.naturalWidth);
  const shot=async name=>{
    await idle();
    return PNG.sync.read(await p.screenshot({path:resolve(folder,[backend,scheme,name].join("-")+".png"),caret:"hide"}));
  };
  await p.goto(pathToFileURL(resolve(out,"Composer.html")).href+(backend==="canvas"?"?canvas":""));
  await p.waitForSelector(backend==="canvas"?"#software":"[data-gpu] #metal");
  await idle();
  const input=p.locator("#text"),send=p.locator("#send");
  assert(await send.isDisabled());
  let host,previous,regular;
  for(const [i,name] of ["ultra-clear","regular","fully-tinted"].entries()){
    await p.selectOption("#clarity",{index:i},{force:true});
    await idle();
    await p.evaluate(()=>area.style.visibility="hidden");
    const photo=PNG.sync.read(await p.screenshot());
    host??=photo.data;assert(host.equals(photo.data));
    await p.evaluate(()=>area.style.visibility="visible");
    const card=await shot(name);
    const box=await p.locator("#composer").boundingBox();
    assert.equal(box.height,48);
    const row=Math.floor(box.y+24)*card.width;
    const face=card.data.subarray((row+420)*4,(row+480)*4);
    if(previous)assert(!face.equals(previous));
    if(i===1)regular=face;
    previous=face;
    for(let y=0;y<card.height;y++)for(let x=0;x<card.width;x++){
      if(y>box.y-46&&x>box.x-46&&x<box.x+box.width+46)continue;
      const k=(y*card.width+x)*4;
      assert.equal(card.data.readUInt32LE(k),host.readUInt32LE(k));
    }
  }
  await p.selectOption("#clarity",{index:1},{force:true});
  await input.focus();
  await input.dispatchEvent("compositionstart");
  await input.fill("東京");
  await input.press("Enter");
  assert.equal(await input.inputValue(),"東京");
  await input.dispatchEvent("compositionend");
  await input.fill("Ask @");
  await input.press("ArrowDown");await input.press("Enter");
  assert.equal(await input.inputValue(),"Ask @Alex ");
  await input.press("Shift+Enter");assert((await input.inputValue()).includes("\n"));
  await input.fill("Keep the lighthouse in focus.\nLeave more space above the birds.\nTry a warmer sunset.");
  await shot("multiline");
  assert((await p.locator("#composer").boundingBox()).height>80);
  await p.locator("#add").click();await p.getByRole("button",{name:"Attach this print"}).click();
  await shot("attachment");
  await input.fill("/");await input.press("ArrowDown");await shot("commands");
  await input.press("Escape");assert(await p.locator("#choices").isHidden());
  await input.fill("/su");await input.press("Enter");assert.equal(await input.inputValue(),"/summarize ");
  await p.locator("#voice").click();await shot("voice");await p.locator("#voice").click();
  await input.press("Enter");await p.waitForSelector("#send[data-stop]");
  await p.waitForFunction(()=>document.querySelector(".reply")?.textContent.length>8);
  await shot("stream");await send.click();await idle();
  assert(await send.isDisabled());
  await p.evaluate(()=>{document.documentElement.dir="rtl";showChat(false);resize()});
  await idle();
  assert((await send.boundingBox()).x<(await p.locator("#add").boundingBox()).x);
  // Exercise both fold axes without a physical display feature.
  for(const horizontal of [false,true]){
    await p.evaluate(horizontal=>{
      const segments=horizontal
        ? [{x:0,y:0,width:860,height:274},{x:0,y:286,width:860,height:274}]
        : [{x:0,y:0,width:424,height:560},{x:436,y:0,width:424,height:560}];
      Object.defineProperty(window,"viewport",{configurable:true,value:{segments}});
      resize();
    },horizontal);
    await idle();
    const box=await p.locator("#composer").boundingBox();
    assert(horizontal ? box.y>=286 && box.y+box.height<=560 : box.x>=0 && box.x+box.width<=424);
  }
  await p.emulateMedia({contrast:"more"});
  await p.waitForFunction(()=>contrast.matches);
  await p.evaluate(()=>requestPaint());
  await p.waitForFunction(()=>contrast.matches&&!raf&&form.style.getPropertyValue("--alpha")==="1");
  assert.equal(await p.evaluate(()=>form.style.getPropertyValue("--alpha")),"1");
  assert.deepEqual(errors,[]);
  await p.close();
  console.log(backend,scheme,"host identical, completion, IME, RTL, contrast, voice and stop passed");
  return regular;
}
async function embed(browser){
  const p=await browser.newPage({offline:true});
  await p.setContent('<main style="height:480px"></main>');
  await p.evaluate(async js=>{
    const {mountQuill}=await import("data:text/javascript;base64,"+js);
    window.q=await mountQuill(document.querySelector("main"),{canvas:true,text:"Host draft",onSend:m=>window.sent=m});
  },readFileSync(resolve(out,"Quill.mjs")).toString("base64"));
  await p.frameLocator("iframe").locator("#send").click({timeout:5000});
  assert.equal(await p.evaluate(()=>sent.text),"Host draft");
  await p.evaluate(()=>q.close());
  await p.close();
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try{
    await embed(browser);
    for(const backend of ["webgpu","canvas"]){
      const light=await check(browser,backend,"light"),dark=await check(browser,backend,"dark");
      assert(!light.equals(dark));
    }
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
