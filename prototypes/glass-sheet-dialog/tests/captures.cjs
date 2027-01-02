// Compare final composited pixels outside the glass and its shadow, then
// compare the entire opaque host with the overlay layers hidden.
const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const assert=require("node:assert/strict");
const {mkdirSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const dir=resolve(__dirname,"../captures");
mkdirSync(dir,{recursive:true});
const url=pathToFileURL(resolve(__dirname,"../../../build/glass-sheet-dialog/Sheet.html"));
const settle=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
async function capture(browser,renderer,scheme){
  const p=await browser.newPage({offline:true,viewport:{width:900,height:610},colorScheme:scheme,reducedMotion:"reduce"});
  try {
    await p.goto(url+"?renderer="+renderer.toLowerCase());
    await p.waitForFunction(r=>app.root.dataset.renderer===r&&!app.state.finish.panel.opaque,renderer);
    let original,base;
    for(const [name,tint] of [["ultra",0],["regular",.45],["tinted",1]]){
      await p.evaluate(tint=>app.configure({tint}),tint);
      await settle(p);
      const body=await p.evaluate(()=>app.state.frame.layout.body);
      const shot=PNG.sync.read(await p.screenshot({path:resolve(dir,[renderer,scheme,name].join("-")+".png")}));
      const hidden=await p.addStyleTag({content:".vesper canvas,.vesper-shade{visibility:hidden!important}"});
      const photo=PNG.sync.read(await p.screenshot()).data;
      await hidden.evaluate(el=>el.remove());
      original??=photo;
      assert(photo.equals(original),"opaque source changed");
      for(let y=0;y<shot.height;y++){
        for(let x=0;x<shot.width;x++){
          if(x>=body.x-64&&x<=body.x+body.w+64&&y>=body.y-64&&y<=body.y+body.h+64)continue;
          const i=4*(y*shot.width+x);
          assert.equal(shot.data.readUInt32LE(i),original.readUInt32LE(i),"host pixel changed");
        }
      }
      if(base)assert(!base.equals(shot.data),"tint did not affect the glass");
      base=shot.data;
    }
    await p.evaluate(()=>{app.configure();app.send("press","plus-guests")});
    await settle(p);
    await p.keyboard.press("Escape");await settle(p);
    assert.equal(await p.evaluate(()=>app.state.frame.modal),"sheet");
    await p.mouse.click(24,34);await settle(p);
    assert.equal(await p.evaluate(()=>app.state.frame.modal),"sheet");
    await p.locator('[data-id="cancel"]').click();await settle(p);
    await p.locator('[data-id="inspect"]').click();await settle(p);
    assert.equal(await p.evaluate(()=>app.state.frame.modal),"popover");
    assert(await p.locator("#message").isHidden(),"stale guard notice");
    await p.screenshot({path:resolve(dir,renderer+"-"+scheme+"-popover.png")});
    await p.keyboard.press("Escape");await settle(p);
    assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"inspect");
    await p.evaluate(()=>app.confirm());await settle(p);
    await p.screenshot({path:resolve(dir,renderer+"-"+scheme+"-alert.png")});
    console.log(renderer,scheme,"host pixels identical, guard and inspector passed");
  } finally {await p.close()}
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try{for(const renderer of ["WebGPU","Canvas"])for(const scheme of ["light","dark"])await capture(browser,renderer,scheme)}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
