// Run after build.py web. The two packaged demos and the importable
// component must all work in a context without a network connection.
const {chromium}=require("playwright");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const base=resolve(__dirname,"../../../build/glass-sheet-dialog");
const file=name=>pathToFileURL(resolve(base,name)).href;
const tick=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));

async function verifyHost(browser){
  const p=await browser.newPage({offline:true,viewport:{width:940,height:780}});
  try{
    await p.setContent('<button id="outside">Start</button><div id="one"></div><div id="two"></div>');
    await p.addStyleTag({content:readFileSync(resolve(base,"Vesper.css"),"utf8")+
      "#one,#two{position:relative;width:810px;height:364px;background:#234}"});
    const code=readFileSync(resolve(base,"Vesper.mjs"),"utf8");
    assert(!code.includes("data:image/jpeg"));
    await p.evaluate(async data=>{
      const {mountModal}=await import(data);
      const model={sheet:{title:"Export",rows:[{id:"quality",title:"Quality",options:["Low","High"]}]},
        alert:{title:"Cancel export?",primary:"Pause",cancel:"Back"}};
      window.commands=[];
      window.first=mountModal(document.querySelector("#one"),{model,onCommand:c=>commands.push(c),reduced:true});
      window.second=mountModal(document.querySelector("#two"),{model,inline:true,rtl:true,style:{width:320}});
    },"data:text/javascript;base64,"+Buffer.from(code).toString("base64"));
    await p.waitForFunction(()=>window.second?.state&&window.first?.state);
    assert(await p.evaluate(()=>first.state.finish.panel.opaque));
    assert.equal(await p.evaluate(()=>second.state.frame.modal),"");
    await p.focus("#outside");
    await p.evaluate(()=>first.open());
    await p.waitForSelector("#one dialog:modal");
    await p.evaluate(()=>document.querySelector("#outside").focus());
    assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"submit");
    await p.locator("#one [data-id=choice-1-quality]").click();
    await p.locator("#one [data-id=submit]").click();
    await p.waitForFunction(()=>document.activeElement.id==="outside");
    assert.deepEqual(await p.evaluate(()=>commands.map(c=>c.action)),["open","change-quality","submit"]);
    assert.equal(await p.evaluate(()=>commands.at(-1).sheet.rows[0].number),1);
    await p.evaluate(()=>first.confirm());
    await p.waitForSelector("#one [role=alertdialog][open]");
    assert.equal(await p.locator("#one dialog button").count(),2);
    await p.keyboard.press("Escape");
    await p.waitForFunction(()=>document.activeElement.id==="outside");
    await p.evaluate(()=>second.open());
    await p.waitForFunction(()=>second.state.frame.modal==="sheet"&&!second.state.frame.moving);
    assert.equal(await p.evaluate(()=>second.state.frame.layout.body.w),320);
    assert.equal(await p.locator("#two [data-id=choice-0-quality]").getAttribute("aria-pressed"),"true");
    await p.evaluate(()=>second.update({model:{sheet:{title:"Replacement"}}}));
    await p.waitForFunction(()=>second.state.frame.title==="Replacement");
    assert.equal(await p.locator("#two [data-id=remove]").count(),0);
    await p.evaluate(()=>{first.close();first.close();second.close()});
    assert.equal(await p.locator(".vesper").count(),0);
    console.log("Independent module hosts, focus return, commands, replacement and teardown passed");
  }finally{await p.close()}
}

// Read back the glass alone so text shadows cannot inflate contrast.
async function checkWhitePhoto(p){
 await p.evaluate(()=>{
  const src=document.createElement("canvas");src.width=src.height=512;
  const g=src.getContext("2d");g.fillStyle="white";g.fillRect(0,0,512,512);
  window.white=src.toDataURL();
  app.update({images:{[app.state.file]:window.white}});
  document.querySelector(".vesper-ink").style.visibility="hidden"
 });
 await p.waitForFunction(()=>document.querySelector(".vesper-photo").src===window.white);
 await tick(p);
 const png=await p.screenshot();
 const analysis=await p.evaluate(async png=>{
   const bitmap=await createImageBitmap(await (await fetch("data:image/png;base64,"+png)).blob());
   const c=document.createElement("canvas");c.width=bitmap.width;c.height=bitmap.height;
   const g=c.getContext("2d");g.drawImage(bitmap,0,0);
   const luminance=rgb=>rgb.map(c=>(c<=.04045)?c/12.92:((c+.055)/1.055)**2.4).reduce((v,x,i)=>v+x*[.2126,.7152,.0722][i],0);
   const results=[];
   for(const t of app.state.frame.ink){
     if(!['text','icon'].includes(t.kind)||t.alpha<.5)continue;
     const {x,y,w,h}=t.box;
     const cx=t.align==="left"?x+Math.min(14,w/2):t.align==="right"?x+w-Math.min(14,w/2):x+w/2;
     const cy=y+h/2;
     let least=100;
     for(const dy of [-.3,0,.3]){
       const bg=[...g.getImageData(Math.round(cx),Math.round(cy+t.size*dy),1,1).data].slice(0,3).map(x=>x/255);
       const color=[16,8,0].map(s=>((t.color>>s)&255)/255);
       const ink=luminance(bg.map((x,i)=>x*(1-t.alpha)+color[i]*t.alpha));
       least=Math.min(least,(Math.max(ink,luminance(bg))+.05)/(Math.min(ink,luminance(bg))+.05));
     }
     results.push([t.text,least]);
   }
   return results;
 },png.toString("base64"));
 assert(analysis.length>=(await p.evaluate(()=>app.state.frame.modal==="sheet")?25:7));
 for(const [name,ratio] of analysis)assert(ratio>=4.5,name+" over white has ratio "+ratio.toFixed(2));
 console.log("Checked",analysis.length,"labels and symbols over white. Lowest sample",Math.min(...analysis.map(r=>r[1])).toFixed(2));
}

async function verify(browser,renderer,page){
  const p=await browser.newPage({viewport:{width:960,height:682},offline:true,hasTouch:true,deviceScaleFactor:1});
  const errors=[];
  p.setDefaultTimeout(8000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(!/^(data|file|blob):/.test(r.url()))errors.push(r.url())});
  const button=id=>p.locator(".vesper [data-id="+id+"]");
  const frame=()=>p.evaluate(()=>app.state.frame);
  const settled=async()=>{
    await tick(p);
    await p.waitForFunction(()=>!app.state.frame.moving);
    return frame();
  };
  const press=async id=>{await button(id).click();return settled()};
  const key=async name=>{await p.keyboard.press(name);return settled()};
  const focus=async id=>{
    assert.equal((await frame()).focus,id);
    assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),id);
  };
  try{
    await p.addInitScript(()=>Object.defineProperty(navigator,"clipboard",{
      value:{writeText:async text=>window.copied=text}
    }));
    await p.goto(file(page)+"?renderer="+renderer.toLowerCase());
    await p.waitForFunction(r=>typeof app!=="undefined"&&app.state&&app.root.dataset.renderer===r&&
      !app.state.finish.panel.opaque,renderer);
    assert.equal((await frame()).modal,"sheet");
    assert.equal(await p.locator(".vesper-dialog:modal").count(),page==="Sheet.html"?1:0);
    assert.equal(await p.locator(".vesper-dialog").getAttribute("aria-modal"),String(page==="Sheet.html"));
    await focus("submit");
    await key("Tab");await focus("style");
    await key("Shift+Tab");await focus("submit");
    await press("choice-2-time");await press("plus-guests");
    assert.equal(await button("choice-2-time").getAttribute("aria-pressed"),"true");
    const large=await press("more");
    assert(large.expanded&&large.description.includes("Check-in, 6:00 AM"));
    assert.equal(await button("more").getAttribute("aria-expanded"),"true");
    const alert=await press("remove");
    assert.equal(alert.modal,"alert");
    assert.equal(await p.getByRole("alertdialog",{name:"Remove this plan?"}).count(),1);
    assert.deepEqual(alert.targets.map(t=>t.id),["primary","destructive","cancel"]);
    assert.equal(await button("submit").count(),0);
    await focus("primary");
    await key("Shift+Tab");await focus("cancel");
    await key("Tab");await focus("primary");
    await p.mouse.click(41,48);assert.equal((await settled()).modal,"alert");
    assert.equal((await key("Escape")).modal,"sheet");await focus("remove");
    assert((await frame()).expanded);
    assert((await press("submit")).description.includes("3 guests"));
    await focus("open");await key("Enter");
    assert.equal(await button("choice-2-time").getAttribute("aria-pressed"),"true");
    await key("Delete");await focus("primary");
    assert.equal((await key("Enter")).title,"Restore plan");
    await press("open");await press("remove");
    assert.equal((await press("destructive")).title,"New flight plan");
    await press("open");
    assert.equal(await button("choice-1-time").getAttribute("aria-pressed"),"true");
    await press("style");
    assert(await p.locator("#glass:modal").isVisible());
    await p.locator("#radius").fill("19");
    await p.waitForFunction(()=>app.state.finish.style.radius===19);
    await p.locator("#copy").click();
    await p.waitForFunction(()=>window.copied?.includes("radius: 19.000"));
    await settled();await focus("style");
    await press("style");await p.locator("#reset").click();
    await p.waitForFunction(()=>app.state.finish.style.radius===18);
    await p.locator("#done").click();
    await settled();
    await p.setViewportSize({width:390,height:780});
    await p.waitForFunction(()=>app.state.frame.layout.drawer&&app.state.file==="Ascent");
    await p.waitForFunction(()=>document.querySelector(".vesper-photo").src===photos.Ascent);
    const grip=async()=>{
      const b=await button("grip").boundingBox();
      return [b.x+b.width/2,b.y+b.height/2];
    };
    const [x,y]=await grip();
    await p.mouse.move(x,y);await p.mouse.down();
    await p.mouse.move(x,y-117,{steps:6});
    await p.waitForFunction(()=>app.state.frame.dragging);
    const drag=await frame();
    assert.equal(drag.targets.length,0);
    assert(drag.layout.body.h>drag.layout.medium);
    await p.mouse.up();assert((await settled()).expanded);
    await button("grip").tap();assert(!(await settled()).expanded);
    await p.mouse.move(x,y);await p.mouse.down();await p.mouse.move(x,y+85,{steps:4});
    await p.waitForFunction(()=>app.state.frame.dragging);
    await p.evaluate(()=>window.dispatchEvent(new Event("blur")));
    await p.mouse.up();
    assert.equal((await settled()).modal,"sheet");
    await p.mouse.move(x,y);await p.mouse.down();await p.mouse.move(x,y+263,{steps:7});
    await p.mouse.up();assert.equal((await settled()).modal,"");
    await press("open");
    await p.emulateMedia({reducedMotion:"reduce",contrast:"more"});
    await p.waitForFunction(()=>app.state.finish.panel.opaque);
    await p.evaluate(()=>app.send("expand","",1));await tick(p);
    assert((await frame()).expanded&&!(await frame()).moving);
    await p.setViewportSize({width:950,height:674});
    await p.evaluate(()=>app.update({hinge:{x:466,y:0,w:14,h:674},rtl:true,scale:1.42}));
    await p.waitForFunction(()=>app.state.frame.layout.split);
    await settled();
    // Opening at the bottom of the screen must not scroll an embedded
    // container to an offscreen autofocus target during the entrance.
    await p.evaluate(()=>{app.root.scrollTop=35;app.root.scrollLeft=24});
    assert.deepEqual(await p.evaluate(()=>[app.root.scrollTop,app.root.scrollLeft]),[0,0]);
    const mirrored=await button("remove").boundingBox();
    const expected=(await frame()).targets.find(t=>t.id==="remove").box;
    assert(Math.abs(mirrored.y-expected.y)<1&&Math.abs(mirrored.x+expected.x+expected.w-950)<1);
    assert(mirrored.x+mirrored.width<=466);
    assert.equal((await press("remove")).modal,"alert");
    for(const t of (await frame()).targets){
      const b=await button(t.id).boundingBox();
      assert(b.x+b.width<=466&&b.height>=44);
    }
    await press("cancel");
    await p.evaluate(()=>app.update({hinge:null,rtl:false,scale:1,touch:true}));
    await p.setViewportSize({width:780,height:337});
    await settled();
    if(page==="Sheet.html"){
      await key("ArrowDown");const details=await press("more");
      assert(details.layout.page>0&&details.description.includes("Rose Valley"));
      assert((await press("back")).layout.page<details.layout.page);
      await p.setViewportSize({width:965,height:667});
      await p.evaluate(()=>app.update({opaque:false,touch:false}));
      await p.waitForFunction(()=>!app.state.finish.panel.opaque&&app.state.frame.layout.pages===1);
      await checkWhitePhoto(p);
      await press("remove");await checkWhitePhoto(p);
    }
    assert.deepEqual(errors,[]);
    console.log(page,renderer,"passed focus, actions, style, drag, motion, RTL and hinge tests");
  }catch(e){
    console.error(page,renderer,errors,await p.evaluate(()=>[document.activeElement?.dataset.id,
      document.querySelector(".vesper")?.dataset.renderer,document.querySelector(".vesper")?.dataset.modal]));
    throw e;
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try{
    await verifyHost(browser);
    for(const renderer of ["WebGPU","Canvas"])for(const page of ["Sheet.html","Inline.html"]){
      await verify(browser,renderer,page);
    }
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
