const assert=require("node:assert/strict");
const {mkdirSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const out=resolve(__dirname,"../../../build/glass-control-center");
const folder=resolve(__dirname,"../captures");
mkdirSync(folder,{recursive:true});

const channel=v=>(v/=255)<=.03928?v/12.92:((v+.055)/1.055)**2.4;
// The lowest contrast of the theme's ink over any pixel of an empty area.
function contrast(png,x,y,w,h,light){
  let low=21;
  for(let j=Math.ceil(y);j<y+h;j++)for(let i=Math.ceil(x);i<x+w;i++){
    const k=(j*png.width+i)*4,d=png.data;
    const l=.05+.2126*channel(d[k])+.7152*channel(d[k+1])+.0722*channel(d[k+2]);
    low=Math.min(low,light?l/.0584:1.05/l);
  }
  return low;
}
async function check(browser,backend,scheme){
  const p=await browser.newPage({offline:true,colorScheme:scheme,viewport:{width:920,height:640}});
  p.setDefaultTimeout(15000);
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  const page=name=>p.goto(pathToFileURL(resolve(out,name+".html")).href+"?renderer="+backend.toLowerCase());
  const idle=async()=>{
    // Let the last input reach a frame before asking whether it has settled.
    await p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
    await p.waitForFunction(name=>app.state&&!app.state.frame.moving&&app.root.dataset.renderer===name&&
      !app.state.finish.plate.opaque&&document.getElementById("cover").naturalWidth>0,backend);
    await p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
  };
  const shot=async name=>PNG.sync.read(await p.screenshot({path:resolve(folder,[backend.toLowerCase(),scheme,name].join("-")+".png")}));
  const button=id=>p.locator('[data-id="'+id+'"]');
  const hit=async id=>{await button(id).click();await idle()};
  const value=id=>p.evaluate(id=>app.state.frame.targets.find(t=>t.id===id),id);
  await page("Controls");await idle();
  assert.equal((await value("dark")).selected,scheme==="dark");
  const host=await p.locator("#host").boundingBox();
  const panel=await p.evaluate(()=>app.state.frame.layout.body);
  function crop(png,x,y,w,h){
    const parts=[];
    for(let i=0;i<h;i++){
      const start=(Math.floor(y+i)*png.width+Math.floor(x))*4;
      parts.push(png.data.subarray(start,start+w*4));
    }
    return Buffer.concat(parts);
  }
  let photo,card,regular,prior;
  for(const preset of ["regular","fully-tinted","ultra-clear"]){
    const png=await shot(preset);
    const opaque=crop(png,host.x+26,host.y+2,host.width-52,host.height-4);
    if(card)assert(card.equals(opaque),"opaque content changed");
    card=opaque;
    // Empty parts of the player, a slider and the Light and Dark tile.
    for(const [id,x,y,w,h] of [["previous",78,-100,90,18],["light",6,6,24,8],["dark",96,10,50,30]]){
      const b=(await value(id)).box,low=contrast(png,b.x+x,b.y+y,w,h,scheme==="light");
      assert(low>=4.5,[scheme,preset,id,"contrast",low].join(" "));
    }
    const patch=crop(png,panel.x+20,panel.y+20,140,120);
    if(prior)assert(!patch.equals(prior),"clarity did not affect the connectivity tile");
    prior=patch;
    if(preset==="regular")regular=patch;
    const style=await p.addStyleTag({content:"#stage canvas{visibility:hidden!important}"});
    const backdrop=PNG.sync.read(await p.screenshot()).data;
    if(photo)assert(backdrop.equals(photo),"photo or host changed");
    photo=backdrop;
    await style.evaluate(n=>n.remove());
    await hit("clarity");
  }
  for(const id of ["wifi","bluetooth","airdrop","hotspot","stage","mirror","dark"]){
    const before=(await value(id)).selected;await hit(id);
    assert.equal((await value(id)).selected,!before);
  }
  await hit("dark");
  // A press shows before release, lets go when it slides off and then does nothing. No ring for the mouse.
  const lit=a=>p.evaluate(a=>app.state.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-a)<.001).length,a);
  const drawn=()=>p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
  const ring=()=>p.evaluate(()=>app.state.frame.ink.filter(i=>i.kind==="focus").length);
  const mirror=await button("mirror").boundingBox(),was=(await value("mirror")).selected;
  await p.mouse.move(5,5);await drawn();assert.equal(await lit(.08),0);
  await p.mouse.move(mirror.x+30,mirror.y+30);await drawn();assert.equal(await lit(.08),1);
  await p.mouse.down();await drawn();assert.equal(await lit(.18),1);assert.equal(await ring(),0);await shot("pressed");
  await p.mouse.move(5,5);await drawn();assert.equal(await lit(.18),0);await p.mouse.up();await idle();
  assert.equal((await value("mirror")).selected,was);
  // The first name waits. Its neighbor's does not.
  const named=()=>p.evaluate(()=>app.state.frame.ink.findLast(i=>i.kind==="text").text);
  await p.mouse.move(mirror.x+30,mirror.y+30);await drawn();assert.notEqual(await named(),"Screen Mirroring");
  await p.waitForFunction(()=>app.state.frame.ink.findLast(i=>i.kind==="text").text==="Screen Mirroring");
  await idle();await shot("name");
  const stage=await button("stage").boundingBox();
  await p.mouse.move(stage.x+30,stage.y+30);await drawn();assert.equal(await named(),"Stage Manager");
  await p.mouse.move(5,5);await idle();
  // Keys move through the grid with a ring, and change things at once.
  await p.keyboard.press("Tab");await button("wifi").press("ArrowRight");await drawn();
  assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"bluetooth");assert.equal(await ring(),1);
  await button("bluetooth").press("ArrowDown");await button("hotspot").press("Enter");await drawn();
  assert.equal(await p.evaluate(()=>app.state.frame.moving),false);await button("hotspot").press("Enter");
  await button("choose").press("Enter");await drawn();assert.equal(await p.evaluate(()=>app.state.frame.moving),false);
  await p.keyboard.press("Escape");await drawn();assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"choose");
  await hit("play");await hit("next");
  assert.equal((await value("play")).label,"Pause, Lagoon by Inlet");
  assert(await p.evaluate(()=>app.state.frame.ink.some(m=>m.text==="Lagoon")));
  await shot("playing");await hit("previous");await hit("play");
  await hit("choose");await shot("picker");
  await button("work").press("Escape");await idle();
  for(const [id,label] of [["quiet","Do Not Disturb"],["work","Work"],["sleep","Sleep"]]){
    await hit("choose");await hit(id);assert.equal((await value("focus")).label,label);
  }
  await shot("sleep");await hit("focus");
  for(const id of ["light","sound"]){
    const lens=()=>p.evaluate(id=>app.state.frame.lenses.find(l=>l.id===id),id);
    const l=await lens(),b=l.box;
    const y=b.y+b.h/2;
    await p.mouse.move(b.x+b.w/2+l.center,y);await p.mouse.down();
    const x=b.x+b.w*(id==="light"?.23:.84);
    await p.mouse.move(x,y,{steps:7});
    await p.waitForFunction(id=>app.state.frame.lenses.find(l=>l.id===id).lift>.25,id);
    assert((await lens()).thumb_w>l.thumb_w);
    await shot(id==="light"?"brightness":"volume");
    await p.mouse.up();await idle();
    assert(id==="light"?(await value(id)).number<40:(await value(id)).number>67);
    await button(id).press("Home");await idle();assert.equal((await value(id)).number,0);
    if(id==="sound")assert(await p.evaluate(()=>app.state.frame.ink.some(i=>i.text==="speaker.slash")));
    await button(id).press("End");await idle();assert.equal((await value(id)).number,100);
  }
  for(const [width,height,name] of [[390,844,"phone"],[844,390,"landscape"],[768,1024,"tablet"],[820,720,"book"],[820,720,"tabletop"]]){
    await p.setViewportSize({width,height});
    await p.evaluate(name=>{
      const segments=name==="book"?[new DOMRect(0,0,404,720),new DOMRect(416,0,404,720)]:
        name==="tabletop"?[new DOMRect(0,0,820,354),new DOMRect(0,366,820,354)]:[];
      Object.defineProperty(window,"viewport",{configurable:true,value:{segments}});
      fold();
    },name);
    await idle();
    const b=await p.evaluate(()=>app.state.frame.layout.body);
    assert(b.w>0&&b.x+b.w<=width&&b.y+b.h<=height);
    if(name==="book")assert(b.x>=416);
    if(name==="tabletop")assert(b.y>=366);
    const card=await p.locator("#host").boundingBox();
    if(card)assert(card.x+card.width<=b.x||card.y+card.height<=b.y);
    if(name==="tabletop")assert(card&&card.y+card.height<=354);
    if(name==="book")assert(card&&card.x+card.width<=404);
    await shot(name);
  }
  await page("Inline");await idle();
  assert.equal(await p.locator("[data-id]").count(),15);
  await p.evaluate(()=>{document.dir="rtl";app.update({rtl:true,scale:1.4})});
  await idle();
  assert((await button("wifi").boundingBox()).x>(await button("bluetooth").boundingBox()).x);
  await button("focus").press("Space");await idle();
  assert((await value("focus")).selected);
  await p.emulateMedia({contrast:"more",reducedMotion:"reduce"});
  await p.waitForFunction(()=>app.state.finish.plate.opaque);
  assert.deepEqual(errors,[]);
  await p.close();console.log(backend,scheme,"passed");
  return regular;
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try{
    for(const backend of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"]){
      const light=await check(browser,backend,"light"),dark=await check(browser,backend,"dark");
      assert(!light.equals(dark));
    }
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
