const {chromium}=require("playwright"),{PNG}=require("pngjs");
const assert=require("node:assert/strict"),path=require("node:path"),fs=require("node:fs");
const {pathToFileURL}=require("node:url");
const build=path.resolve(__dirname,"../../../build/glass-mission-control"),out=path.join(build,"captures");
fs.mkdirSync(out,{recursive:true});
function crop(img,{x,y,w,h}){
  const result=new PNG({width:Math.floor(w),height:Math.floor(h)});
  PNG.bitblt(img,result,Math.floor(x),Math.floor(y),result.width,result.height,0,0);
  return result.data;
}
async function open(browser,renderer){
  const page=await browser.newPage({offline:true,viewport:{width:1280,height:924}});
  page.setDefaultTimeout(9000);
  const errors=[];
  page.on("pageerror",e=>{console.error(e);errors.push(e)});
  const target=id=>page.locator('[data-id="'+id+'"]');
  const click=id=>target(id).click();
  const status=()=>page.locator("output").textContent();
  const away=()=>page.mouse.move(640,846);
  const settled=()=>page.evaluate(async()=>{
    // Glides last under half a second. Confirmations stay for longer and do not move.
    await new Promise(done=>setTimeout(done,460));
    await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
  });
  async function load(query="",file="Vantage.html"){
    await page.goto(pathToFileURL(path.join(build,file)).href+"?renderer="+renderer.toLowerCase()+query);
    await page.waitForSelector('[data-renderer="'+renderer+'"]');
    await page.evaluate(async list=>{await Promise.all(Object.values(prints).map(src=>{const i=new Image();i.src=src;return i.decode()}))});
    await settled();
  }
  async function shot(name){
    await settled();
    assert.equal(await page.locator(".spaces").getAttribute("data-renderer"),renderer);
    return PNG.sync.read(await page.screenshot({path:path.join(out,renderer.toLowerCase()+"-"+name+".png")}));
  }
  // Everything that is not glass must stay byte for byte the same across clarity.
  async function clarity(mode,sample){
    for(const theme of ["dark","light"]){
      let original;const samples=[];
      for(const step of ["regular","tinted","clear"]){
        await page.evaluate(()=>document.activeElement?.blur());await away();
        const img=await shot((mode?mode+"-":"")+theme+"-"+step);
        const boxes=await page.evaluate(()=>({card:app.frame.ink.find(i=>i.color===0x142333).box,glass:app.frame.lenses.map(l=>l.box),
          windows:app.frame.targets.filter(t=>t.id.startsWith("win")).map(t=>t.box)}));
        const parts=[crop(img,boxes.card),...boxes.windows.map(b=>crop(img,b))];
        // Uncovered wallpaper: the whole view with the glass and its shadow cut out.
        const wall=Buffer.from(img.data);
        for(const b of boxes.glass)for(let y=Math.max(0,b.y-44|0);y<Math.min(img.height,b.y+b.h+44);y++)
          wall.fill(0,(y*img.width+Math.max(0,b.x-44|0))*4,(y*img.width+Math.min(img.width,b.x+b.w+44|0))*4);
        const host=Buffer.concat([...parts,wall]);
        const glass=crop(img,sample);
        if(original){
          assert(host.equals(original),mode+" "+theme+" "+step+": opaque host or uncovered wallpaper changed");
          assert(samples.every(other=>!glass.equals(other)),"glass did not change");
        }
        original=host;samples.push(glass);
        await click("clarity");
      }
      await click("theme");
    }
  }
  return {page,target,click,status,away,settled,load,shot,clarity,async done(){assert.deepEqual(errors,[]);await page.close()}};
}
// Each part has its own page, so they run side by side.
const parts={
  async clarity(t){await t.load();await t.clarity("",{x:30,y:30,w:360,h:90})},
  async glass(t){await t.load();await t.click("mode1");await t.clarity("switcher",{x:300,y:440,w:200,h:80})},
  async moving({page,target,click,status,away,settled,load,shot}){
  // Move a window by choosing it, then by dragging it.
  await load();
  await click("win1");assert.equal(await status(),"Choose a Space for Tide Tables");
  await away();await shot("chosen");
  await click("space2");assert.equal(await status(),"Moved Tide Tables to Desktop 2");
  await target("win1").waitFor({state:"detached"});await settled();
  const from=await target("win2").boundingBox(),to=await target("space3").boundingBox();
  await page.mouse.move(from.x+90,from.y+60);await page.mouse.down();
  await page.mouse.move(to.x+to.width/2,to.y+to.height/2+20,{steps:6});
  assert.equal(await page.locator(".spaces").getAttribute("data-drag"),"window");
  await shot("dragging");await page.mouse.up();
  assert.equal(await status(),"Moved Field Notes to Studio");
  for(let i=0;i<3;i++)await click("add");
  assert.equal(await target("add").count(),0);
  await target("space6").hover();await shot("six-spaces");
  await click("close6");assert.equal(await status(),"Closed Desktop 5");

  },
  async keyboard({page,target,click,status,away,settled,load,shot}){
  // The switcher from the keyboard, with real focus staying inside it.
  await load();await click("mode1");await away();
  await page.keyboard.press("Tab");await page.keyboard.press("ArrowRight");
  assert.equal(await target("app2").getAttribute("aria-pressed"),"true");
  await page.keyboard.press("h");assert.equal(await status(),"Notes is hidden");await shot("switcher-hidden");
  await page.keyboard.press("q");assert.equal(await target("app2").count(),0);
  await click("reopen");await target("app2").waitFor();
  await page.keyboard.press("Enter");assert.equal(await status(),"2 open, 1 minimized");
  await away();await shot("windows-notes");
  await click("mini13");assert.equal(await status(),"Restored Ideas");
  await page.keyboard.press("ArrowDown");await settled();
  assert.match(await page.locator(".spaces").getAttribute("aria-label"),/^Aperture windows/);
  await page.keyboard.press("Escape");await target("space1").waitFor();

  // Keyboard users reach and choose a window without a pointer.
  await load();await target("win0").focus();await page.keyboard.press("ArrowRight");
  assert.equal(await page.evaluate(()=>document.activeElement.dataset.id),"win1");
  await page.keyboard.press("Enter");assert.equal(await status(),"Choose a Space for Tide Tables");

  await load("&scene=windows");await away();await shot("windows");
  },
  async touch({page,target,click,settled,load,shot}){
  for(const [name,width,height] of [["tablet",1024,768],["tablet-portrait",768,1024],["phone",390,844],["landscape",844,390]]){
    await page.setViewportSize({width,height});await load("&touch");await page.mouse.move(width/2,height-1);await shot(name);
    await click("mode1");await page.mouse.move(width/2,height-1);await shot(name+"-switcher");
    await click("mode2");await page.mouse.move(width/2,height-1);await shot(name+"-windows");
  }
  await page.setViewportSize({width:390,height:844});await load("&touch");
  const card=await target("win0").boundingBox();
  await page.mouse.move(card.x+200,card.y+300);await page.mouse.down();await page.mouse.move(card.x+90,card.y+304,{steps:4});await page.mouse.up();
  await settled();assert.equal(await page.evaluate(()=>app.frame.targets.find(t=>t.id==="win1").box.w>200),true);
  },
  async folds({page,click,status,load,shot}){
  for(const fold of ["book","tabletop"]){
    await page.setViewportSize({width:820,height:820});await load("&fold="+fold);await page.mouse.move(410,410);await shot(fold);
    await click("mode1");await page.mouse.move(410,410);await shot(fold+"-switcher");
    await click("mode2");await page.mouse.move(410,410);await shot(fold+"-windows");
  }
  await page.setViewportSize({width:1280,height:924});
  await load("","Inline.html");await click("win0");assert.equal(await status(),"Choose a Space for Projects");
  }
};
async function verify(browser,renderer){
  await Promise.all(Object.values(parts).map(async part=>{const t=await open(browser,renderer);await part(t);await t.done()}));
  console.log(renderer,"offline interactions and pixel comparisons passed");
}
// Pass WebGPU or Canvas to run one renderer.
(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{for(const name of process.argv[2]?[process.argv[2]]:["WebGPU","Canvas"])await verify(browser,name)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
