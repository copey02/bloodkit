const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const {mkdirSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const assert=require("node:assert/strict");
const out=resolve(__dirname,"../../../build/glass-segmented-control");
const captures=resolve(__dirname,"../captures");
mkdirSync(captures,{recursive:true});

async function verify(browser,backend,scheme){
  const p=await browser.newPage({offline:true,colorScheme:scheme,viewport:{width:920,height:590}});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.setDefaultTimeout(10000);
  const idle=async()=>{
    await p.waitForFunction(r=>[...document.querySelectorAll("#rail,#formats>div")].every(n=>n.dataset.backend===r)
      &&!rail.frame.lens.moving&&image.complete&&image.naturalWidth>0,backend);
    await p.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
  };
  const shot=async name=>{
    const path=resolve(captures,[backend.toLowerCase(),scheme,name].join("-")+".png");
    return PNG.sync.read(await p.screenshot({path}));
  };
  const open=async name=>p.goto(pathToFileURL(resolve(out,name+".html")).href+"?renderer="+backend.toLowerCase());
  const choice=()=>p.evaluate(()=>rail.value);
  const options=p.locator("#rail button");
  await open("Segments");await idle();
  let original,photo,card,regular,last;
  const host=await p.locator("#host").boundingBox();
  // Exclude antialiased corners. Include the thumbnail and all opaque controls except the changing selector.
  const sample=(png,x,y,w,h)=>{
    const rows=[];
    for(let j=0;j<h;j++){
      const start=((Math.floor(y)+j)*png.width+Math.floor(x))*4;
      rows.push(png.data.subarray(start,start+w*4));
    }
    return Buffer.concat(rows);
  };
  const box=await p.locator("#rail .prism-clear").boundingBox();
  for(const [i,name] of ["ultra-clear","regular","fully-tinted"].entries()){
    await p.selectOption("#clarity",{index:i});await idle();
    const png=await shot(name);
    const surface=sample(png,box.x,box.y,Math.floor(box.width),Math.floor(box.height));
    if(last)assert(!surface.equals(last));
    if(i===1)regular=surface;
    last=surface;
    const content=sample(png,host.x+24,host.y+13,Math.floor(host.width)-48,44);
    if(card)assert(content.equals(card),"Collection header changed");
    card=content;
    // Leave the entire opaque card and image visible, masking only the selector whose text changes.
    const covered=await p.addStyleTag({content:"#pane,#clarity{visibility:hidden!important}"});
    const composite=sample(PNG.sync.read(await p.screenshot()),host.x+26,host.y+1,host.width-52,host.height-2);
    if(original)assert(original.equals(composite),"Opaque card changed outside the selector");
    original=composite;
    await covered.evaluate(n=>n.remove());
    const hidden=await p.addStyleTag({content:"#pane,#host{visibility:hidden!important}"});
    const pixels=PNG.sync.read(await p.screenshot()).data;
    await hidden.evaluate(n=>n.remove());
    if(photo)assert(photo.equals(pixels),"Photo changed");
    photo=pixels;
  }
  // Repeat on the orbital photo with the glass still visible. Only the
  // selector text changes, so compare the thumbnail, metadata and theme button.
  await p.locator("#scene").click();await idle();
  let header,exterior;
  for(const index of [0,2,1]){
    await p.selectOption("#clarity",{index});await idle();
    const pixels=PNG.sync.read(await p.screenshot());
    const area=sample(pixels,host.x+24,host.y+13,host.width-48,44);
    const strip=sample(pixels,0,0,100,590);
    if(header)assert(header.equals(area)&&exterior.equals(strip));
    header=area;exterior=strip;
  }
  await p.locator("#scene").click();await idle();
  await p.locator("#theme").click();
  assert.equal(await p.locator("#theme").getAttribute("aria-pressed"),String(scheme==="light"));
  await p.locator("#theme").click();
  await p.locator("#lock").check();
  await options.first().focus();await p.keyboard.press("ArrowRight");assert.equal(await choice(),2);
  await p.keyboard.press("Home");assert.equal(await choice(),0);
  await options.nth(1).click({force:true});assert.equal(await choice(),0);
  await p.locator("#lock").uncheck();
  const center=async i=>{const b=await options.nth(i).boundingBox();return [b.x+b.width/2,b.y+b.height/2]};
  await p.mouse.move(...await center(0));await p.mouse.down();
  await p.mouse.move(...await center(1),{steps:6});
  assert(await p.evaluate(()=>rail.frame.held&&rail.frame.preview===1&&rail.value===0));
  const [x,y]=await center(1);
  await p.mouse.move(x+36,y,{steps:3});
  await shot("drag");
  await p.keyboard.press("Escape");await p.mouse.up();assert.equal(await choice(),0);
  await p.mouse.move(...await center(0));await p.mouse.down();
  await p.mouse.move(...await center(2),{steps:8});await p.mouse.up();
  assert.equal(await choice(),2);
  await options.nth(1).click();assert.equal(await choice(),1);
  for(const [n,mode,size] of [[2,"Labels","Compact"],[4,"Icons","Regular"],[5,"Both","Large"]]){
    await p.selectOption("#number",String(n));await p.selectOption("#format",mode);await p.selectOption("#size",size);
    await idle();assert.equal(await options.count(),n);
    await options.first().focus();await p.keyboard.press("End");assert.equal(await choice(),n-1);
    await idle();await shot(mode.toLowerCase());
  }
  await p.locator("#raw button").click();await p.locator("#heif button").click();
  assert.equal(await p.locator("#formats [aria-pressed=true]").count(),2);
  assert.match(await p.locator("#meta").textContent(),/^23 photos/);
  await p.locator("#scene").click();await idle();await shot("scopes");
  await p.setViewportSize({width:390,height:844});await idle();await shot("phone");
  for(const [width,height] of [[844,390],[1024,768],[768,1024],[320,568]]){
    await p.setViewportSize({width,height});await idle();
    const bottom=await p.locator("#host").boundingBox();
    const body=await p.locator("#rail .prism-clear").boundingBox();
    assert(body&&body.x>=0&&body.y>=0&&body.x+body.width<=width&&body.y+body.height<=bottom.y);
    assert(bottom.y+bottom.height<=height);
  }
  for(const book of [true,false]){
    await p.setViewportSize({width:820,height:720});
    await p.evaluate(book=>{
      const segments=book?[new DOMRect(0,0,404,720),new DOMRect(416,0,404,720)]:
        [new DOMRect(0,0,820,354),new DOMRect(0,366,820,354)];
      Object.defineProperty(window,"viewport",{configurable:true,value:{segments}});
      layout();
    },book);
    await idle();
    for(const b of await p.locator("#work button,#work select").all()){
      const r=await b.boundingBox();assert(r&&r.width>=43.99&&r.height>=43.99,JSON.stringify(r));
      assert(book?r.x+r.width<=404||r.x>=416:r.y+r.height<=354||r.y>=366);
    }
    await shot(book?"book":"tabletop");
  }
  await open("Inline");await idle();
  assert.equal(await options.count(),3);
  assert.deepEqual(errors,[]);
  await p.close();console.log(backend,scheme,"passed");
  return regular;
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const backend of ["WebGPU","Canvas"]){
      const a=await verify(browser,backend,"light"),b=await verify(browser,backend,"dark");
      assert(!a.equals(b),"Regular must adapt to appearance");
    }
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
