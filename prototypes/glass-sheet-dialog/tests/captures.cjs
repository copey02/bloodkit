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
const linear=c=>(c/=255)<=.04045?c/12.92:((c+.055)/1.055)**2.4;
const light=p=>.2126*linear(p[0])+.7152*linear(p[1])+.0722*linear(p[2]);
const ratio=(a,b)=>(Math.max(light(a),light(b))+.05)/(Math.min(light(a),light(b))+.05);
// Every label and symbol against the real pixels behind it, and the outline
// of the chosen option against what surrounds it.
async function legible(p,name){
  const ink=await p.evaluate(()=>app.state.frame.ink.map((i,n)=>({...i,n})).filter(i=>i.alpha>.5&&["text","icon","ring"].includes(i.kind)));
  const hide=await p.addStyleTag({content:".vesper-ink,.vesper-name{visibility:hidden!important}"});
  const g=await p.evaluate(()=>{
    // The washes under the text stay. Only the marks themselves go.
    const c=document.querySelector(".vesper-ink").cloneNode();c.className="proof";c.style.cssText="position:absolute;inset:0;width:100%;height:100%;z-index:2";
    const x=c.getContext("2d");x.scale(c.width/innerWidth,c.height/innerHeight);
    for(const i of app.state.frame.ink)if(i.kind==="fill"){x.globalAlpha=i.alpha;x.fillStyle="#"+i.color.toString(16).padStart(6,"0");x.beginPath();x.roundRect(i.box.x,i.box.y,i.box.w,i.box.h,i.size);x.fill()}
    document.querySelector(".vesper").append(c);
  });
  await settle(p);
  const bare=PNG.sync.read(await p.screenshot());
  await p.evaluate(()=>document.querySelector(".proof").remove());await hide.evaluate(el=>el.remove());await settle(p);
  let low=99,which="",edge=99;
  for(const i of ink){
    const c=[16,8,0].map(s=>i.color>>s&255),at=(x,y)=>{const k=(Math.round(y)*bare.width+Math.round(x))*4;return [...bare.data.subarray(k,k+3)]};
    const test=(x,y)=>{const under=at(x,y);return ratio(under.map((v,k)=>v+(c[k]-v)*i.alpha),under)};
    const {x,y,w,h}=i.box;
    if(i.kind==="ring"){for(let k=x+h/2;k<x+w-h/2;k+=3)for(const d of [y-3,y+h+3])edge=Math.min(edge,test(k,d));continue}
    const wide=i.kind==="text"?Math.min(w,i.text.length*i.size*.56):w;
    const start=i.align==="center"?x+(w-wide)/2:i.align==="right"?x+w-wide:x;
    for(let j=h*.2;j<h*.8;j+=2)for(let k=1;k<wide;k+=3){
      const n=test(start+k,y+j)*(i.kind==="icon"?1.5:1);
      if(n<low){low=n;which=i.text}
    }
  }
  if(process.env.PROBE)console.log(name,ink.length,"marks",low.toFixed(2),which,"ring",edge.toFixed(2));
  else assert(ink.length>=7&&low>=4.5&&edge>=3,name+" "+which+" "+low+" "+edge);
}
async function capture(browser,renderer,scheme){
  const p=await browser.newPage({offline:true,viewport:{width:900,height:610},colorScheme:scheme,reducedMotion:"reduce"});
  try {
    await p.goto(url+"?renderer="+renderer.toLowerCase());
    await p.waitForFunction(r=>app.root.dataset.renderer===r&&!app.state.finish.panel.opaque,renderer);
    let original,base;
    for(const [name,tint] of [["ultra",0],["regular",.45],["tinted",1]]){
      await p.evaluate(tint=>app.configure({tint}),tint);
      await settle(p);
      await legible(p,[renderer,scheme,name].join(" "));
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
    await p.locator("#message").waitFor({state:"hidden",timeout:400});
    await p.screenshot({path:resolve(dir,renderer+"-"+scheme+"-popover.png")});
    const each=async what=>{
      for(const [name,tint] of [["ultra",0],["tinted",1],["regular",.45]]){
        await p.evaluate(tint=>app.configure({tint}),tint);await settle(p);
        await legible(p,[renderer,scheme,what,name].join(" "));
      }
    };
    await each("popover");
    await p.keyboard.press("Escape");await settle(p);
    assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"inspect");
    await p.evaluate(()=>app.confirm());await settle(p);
    await p.screenshot({path:resolve(dir,renderer+"-"+scheme+"-alert.png")});
    await each("alert");
    await p.keyboard.press("Escape");await settle(p);
    await p.evaluate(()=>{app.open();app.send("expand","",1)});await settle(p);
    await each("large");
    await p.keyboard.press("Tab");await settle(p);
    assert(await p.locator(".vesper-name").isVisible());
    await p.screenshot({path:resolve(dir,renderer+"-"+scheme+"-name.png")});
    console.log(renderer,scheme,"host pixels identical, guard and inspector passed");
  } finally {await p.close()}
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  const only=process.argv[2];
  try{await Promise.all(["WebGPU","Canvas"].filter(r=>!only||r===only).flatMap(renderer=>["light","dark"].map(scheme=>capture(browser,renderer,scheme))))}
  finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
