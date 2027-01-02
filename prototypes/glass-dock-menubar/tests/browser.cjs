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
// The lowest contrast of white over any pixel of an area.
function white(img,{x,y,w,h}){
  let low=21;const d=crop(img,{x,y,w,h});
  for(let i=0;i<d.length;i+=4)low=Math.min(low,1.05/(.05+.2126*channel(d[i])+.7152*channel(d[i+1])+.0722*channel(d[i+2])));
  return low;
}
async function verify(browser,renderer){
  const page=await browser.newPage({offline:true,viewport:{width:1280,height:924}});
  page.setDefaultTimeout(9000);
  const errors=[];
  page.on("pageerror",e=>{console.error(e);errors.push(e)});
  const target=id=>page.locator('[data-id="'+id+'"]');

  async function load(fold=""){
    await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-dock-menubar/Harbor.html")).href+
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
      const host=crop(img,box),glass=crop(img,{x:335,y:834,w:600,h:68});
      if(original){
        assert(host.equals(original),"opaque host changed");
        assert(samples.every(other=>!glass.equals(other)),"glass did not change");
      }
      // The shade keeps the menu bar legible over the sunset, measured where it has no text.
      const low=white(img,{x:420,y:2,w:700,h:40});
      assert(low>=4.5,"menu bar contrast "+low);
      original=host;samples.push(glass);
      await target("clarity").click();await page.mouse.move(200,200);
    }
    await target("theme").click();await page.mouse.move(200,200);
  }
  const still=()=>page.waitForFunction(()=>!app.frame.moving);
  const tip=()=>page.evaluate(()=>app.frame.lenses.some(l=>l.id==="tooltip"));
  // Passing over the Dock names nothing. Resting does, and the neighbors then answer at once.
  const mail=await target("dock1").boundingBox();
  await page.mouse.move(mail.x+30,mail.y+40);await page.waitForTimeout(150);assert.equal(await tip(),false);
  await target("dock3").hover();
  await page.waitForSelector('[data-lens="tooltip"]');await still();
  await shot("wave");
  await target("dock4").hover();assert.equal(await page.evaluate(()=>app.frame.lenses.find(l=>l.id==="tooltip")?.opacity),1);
  // A press darkens the icon before release, lets go when it slides off, and then does nothing.
  const held=()=>page.evaluate(()=>app.frame.ink.filter(i=>i.kind==="fill"&&Math.abs(i.alpha-.26)<.001).length);
  await page.mouse.move(mail.x+30,mail.y+40);await page.mouse.down();assert.equal(await held(),1);await shot("pressed");
  await page.mouse.move(60,300);assert.equal(await held(),0);await page.mouse.up();
  assert.equal(await target("App").getAttribute("aria-label"),"Harbor");
  // Menus open on the press. Dragging to a command and letting go picks it.
  const file=await target("File").boundingBox();
  await page.mouse.move(file.x+20,file.y+20);await page.mouse.down();await target("New Note").waitFor();
  const note=await target("New Note").boundingBox();
  await page.mouse.move(note.x+40,note.y+20);await page.mouse.up();
  assert.equal(await target("App").getAttribute("aria-label"),"Notes");await still();
  // An open menu follows the pointer along the bar, and a second click closes it.
  await target("File").click();await target("New Note").waitFor();
  await target("View").hover();await target("clarity").waitFor();
  assert.match(await target("clarity").getAttribute("aria-label"),/Regular/);await still();await shot("view");
  await target("View").click();await target("Magnification").waitFor({state:"detached"});await still();
  // From the keyboard menus open without motion, and the arrows lead through them and back.
  const at=()=>page.evaluate(()=>document.activeElement.dataset.id);
  await target("File").focus();await page.keyboard.press("Enter");
  assert.equal(await at(),"New Note");assert.equal(await page.evaluate(()=>app.frame.moving),false);
  await page.keyboard.press("ArrowDown");await page.keyboard.press("ArrowRight");assert.equal(await at(),"North Pier");
  await page.keyboard.press("ArrowLeft");assert.equal(await at(),"Recent");
  await page.keyboard.press("ArrowLeft");assert.equal(await at(),"About");
  await page.keyboard.press("Shift+Tab");assert.equal(await at(),"Quit");
  await page.keyboard.press("Escape");assert.equal(await at(),"App");
  await page.evaluate(()=>document.activeElement.blur());
  await target("dock1").click();
  assert.equal(await target("App").getAttribute("aria-label"),"Mail");
  await page.waitForFunction(()=>!app.frame.moving);
  await target("File").click();await still();
  await shot("file");
  await target("Recent").hover();
  await target("North Pier").waitFor();await still();
  await shot("submenu");
  await target("North Pier").click();
  assert.equal(await target("App").getAttribute("aria-label"),"Photos");
  await target("View").click();await target("Magnification").click();
  await target("dock7").focus();await page.keyboard.press("Shift+Tab");assert.equal(await at(),"dock6");await page.waitForSelector('[data-lens="tooltip"]');
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load(fold);
    await target("File").click();await still();await shot(fold);
  }
  await page.setViewportSize({width:390,height:844});await load();
  await target("dock2").hover();
  await page.waitForSelector('[data-lens="tooltip"]');await still();await shot("phone");
  await target("File").click();await target("Recent").click();
  await target("Voyage log").click();
  assert.equal(await target("App").getAttribute("aria-label"),"Notes");
  await page.goto(pathToFileURL(path.resolve(__dirname,"../../../build/glass-dock-menubar/Inline.html")).href+
    "?renderer="+renderer.toLowerCase());
  await page.waitForSelector('[data-renderer="'+renderer+'"]');
  await target("App").click();await target("About").click();await still();
  assert.equal(await page.locator("output").textContent(),"Harbor  •  Desktop study");await shot("about");
  await target("dock7").click();
  assert.equal(await target("App").getAttribute("aria-label"),"Trash");
  assert.deepEqual(errors,[]);
  console.log(renderer,"offline interactions and pixel comparisons passed");
  await page.close();
}
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
