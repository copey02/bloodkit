// Run after build.py web with Playwright and Chrome available.
const {chromium}=require("playwright");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const base=resolve(__dirname,"../../../build/sidebar-inspector");
const file=name=>pathToFileURL(resolve(base,name)).href;

async function verifyHost(browser){
  const p=await browser.newPage({offline:true,viewport:{width:860,height:930}});
  try{
    await p.setContent('<div id="one"></div><div id="two"></div>');
    await p.addStyleTag({content:readFileSync(resolve(base,"Vantage.css"),"utf8")+
      "#one,#two{position:relative;width:820px;height:450px;background:#234}"});
    const code=readFileSync(resolve(base,"Vantage.mjs"),"utf8");
    assert(!code.includes("data:image/jpeg"));
    await p.evaluate(async data=>{
      const {mountSidebar}=await import(data);
      const navigation={title:"Mail",sections:[{title:"Inbox",id:"folders",items:[
        {id:"read",title:"Read"},{id:"unread",title:"Unread",unread:23},{id:"draft",title:"Drafts",disabled:true}]}]};
      const model={navigation,selected:"read",details:{title:"Inspector",fields:[{label:"From",value:"Sam"}],action:"Reply"}};
      window.changes=[];
      window.first=mountSidebar(document.querySelector("#one"),{model,onSelect:id=>changes.push(id),reduced:true});
      window.second=mountSidebar(document.querySelector("#two"),{model,style:{width:315},rtl:true});
    },"data:text/javascript;base64,"+Buffer.from(code).toString("base64"));
    await p.waitForFunction(()=>window.second?.state&&window.first?.state);
    assert.equal(await p.locator("#one [data-id=item-draft]").count(),0);
    await p.locator("#one [data-id=item-unread]").click();
    await p.waitForFunction(()=>first.state.frame.selected==="unread");
    assert.deepEqual(await p.evaluate(()=>changes),["unread"]);
    assert.equal(await p.evaluate(()=>second.state.frame.selected),"read");
    assert.equal(await p.evaluate(()=>second.state.frame.layout.sidebar.w),315);
    assert(await p.evaluate(()=>first.state.finish.panel.opaque));
    await p.evaluate(()=>first.update({model:{navigation:{title:"Empty"}}}));
    await p.waitForFunction(()=>first.state.frame.selected==="");
    assert.equal(await p.locator("#one [data-id=info]").count(),0);
    await p.evaluate(()=>{first.close();second.close()});
    assert.equal(await p.locator(".vantage").count(),0);
    console.log("Two independent standalone components passed replacement, custom events and teardown");
  }finally{await p.close()}
}

// Read back the glass alone so text shadows cannot inflate contrast.
async function checkWhitePhoto(p){
 await p.evaluate(()=>{
  const src=document.createElement("canvas");src.width=src.height=512;
  const g=src.getContext("2d");g.fillStyle="white";g.fillRect(0,0,512,512);
  window.white=src.toDataURL();
  app.update({images:{[app.state.file]:window.white}});
  document.querySelector(".vantage-ink").style.visibility="hidden"
 });
 await p.waitForFunction(()=>document.querySelector(".vantage-photo").src===window.white);
 await p.evaluate(()=>new Promise(res=>requestAnimationFrame(()=>requestAnimationFrame(res))));
 const png=await p.screenshot();
 const analysis=await p.evaluate(async png=>{
   const bitmap=await createImageBitmap(await (await fetch("data:image/png;base64,"+png)).blob());
   const c=document.createElement("canvas");c.width=bitmap.width;c.height=bitmap.height;
   const g=c.getContext("2d");g.drawImage(bitmap,0,0);
   const luminance=rgb=>rgb.map(c=>(c<=.04045)?c/12.92:((c+.055)/1.055)**2.4).reduce((v,x,i)=>v+x*[.2126,.7152,.0722][i],0);
   const results=[];
   for(const t of app.state.frame.ink){
     if(t.color!==0xffffff||!['text','icon'].includes(t.kind))continue;
     const {x,y,w,h}=t.box;
     const cx=t.align==="left"?x+Math.min(14,w/2):t.align==="right"?x+w-Math.min(14,w/2):x+w/2;
     const cy=y+h/2;
     let least=100;
     for(const dy of [-.3,0,.3]){
       const bg=[...g.getImageData(Math.round(cx),Math.round(cy+t.size*dy),1,1).data].slice(0,3).map(x=>x/255);
       least=Math.min(least,(luminance(bg.map(x=>x*(1-t.alpha)+t.alpha))+.05)/(luminance(bg)+.05));
     }
     results.push([t.text,least]);
   }
   return results;
 },png.toString("base64"));
 assert(analysis.length>=30);
 for(const [name,ratio] of analysis)assert(ratio>=4.5,name+" over white has ratio "+ratio.toFixed(2));
 console.log("Checked",analysis.length,"labels and symbols over white. Lowest sample",Math.min(...analysis.map(r=>r[1])).toFixed(2));
}

async function verify(browser,renderer,page){
  const p=await browser.newPage({viewport:{width:992,height:640},offline:true,hasTouch:true,deviceScaleFactor:1});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(!/^(data|file|blob):/.test(r.url()))errors.push(r.url())});
  p.setDefaultTimeout(6800);
  const canvas=p.locator(".vantage");
  const target=id=>p.locator('.vantage [data-id="'+id+'"]');
  const center=async id=>{
    const b=await target(id).boundingBox();assert(b,id);
    return [b.x+b.width/2,b.y+b.height/2];
  };
  const settle=async()=>{
    await p.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
    await p.waitForFunction(r=>!app.state.frame.moving&&!app.state.finish.panel.opaque&&app.root.dataset.renderer===r,renderer);
  };
  const click=async id=>{await p.mouse.click(...await center(id));await settle()};
  const key=async value=>{await p.keyboard.press(value);await settle()};
  const state=()=>p.evaluate(()=>app.state.frame);
  const resize=async(width,height)=>{await p.setViewportSize({width,height});await settle()};
  const drag=async(from,to)=>{
    await p.mouse.move(...from);await p.mouse.down();await p.mouse.move(...to,{steps:4});await p.mouse.up();
    await settle();
  };
  try{
    await p.goto(file(page)+ "?renderer="+renderer.toLowerCase());
    await p.waitForFunction(()=>typeof app!=="undefined"&&app.state);
    await settle();
    assert.equal((await state()).selected,"all");
    assert.equal(await target("item-all").getAttribute("aria-current"),"page");
    assert.equal(await target("section-library").getAttribute("aria-expanded"),"true");
    assert.equal(await target("width").getAttribute("aria-valuetext"),"226 points");
    assert.match(await p.locator(".vantage-description").innerText(),/Stillwater/);
    const pixels=await p.locator('[data-lens="sidebar"]').screenshot();
    await click("item-shared");
    assert.equal(await canvas.getAttribute("data-file"),"Tide");
    assert.equal(await target("item-shared").getAttribute("aria-label"),"Shared");
    assert(!pixels.equals(await p.locator('[data-lens="sidebar"]').screenshot()));
    await click("next");assert.equal(await canvas.getAttribute("data-file"),"BlueHour");
    await click("tool-favorite");assert.equal(await target("tool-favorite").getAttribute("aria-pressed"),"true");
    await click("previous");await click("section-library");
    assert.equal(await target("item-favorites").count(),0);
    await click("section-library");
    await key("End");assert.equal((await state()).focus,"item-road");
    await key("Enter");assert.equal((await state()).selected,"road");
    await key("ArrowLeft");assert.equal((await state()).focus,"section-albums");
    await key("ArrowLeft");assert.equal(await target("item-road").count(),0);
    await key("ArrowRight");assert.equal(await target("item-road").count(),1);
    const [x,y]=await center("width");await drag([x,y],[x+80,y]);
    assert.equal((await state()).layout.sidebar.w,306);
    await p.mouse.move(x+80,y);await p.mouse.down();await p.mouse.move(x+14,y);
    await key("Escape");await p.mouse.up();
    assert.equal((await state()).layout.sidebar.w,306);
    await key("[");assert.equal((await state()).layout.sidebar.w,294);
    await key("ArrowRight");assert.equal((await state()).layout.sidebar.w,306);
    await click("tool-style");assert(await p.locator("dialog#glass").isVisible());
    for(const input of await p.locator("#glass input, #glass button").all()){
      const box=await input.boundingBox();assert(box.width>=44&&box.height>=44);
    }
    await p.locator("#blur").focus();await key("End");
    assert.equal(await p.evaluate(()=>app.state.finish.style.blur),24);
    await p.locator("#reset").click();await settle();assert.equal((await state()).layout.sidebar.w,226);
    await p.locator("#done").click();await settle();
    await key("Enter");assert(await p.locator("dialog#glass").isVisible());
    await p.keyboard.press("Escape");await settle();assert(!(await p.locator("dialog#glass").isVisible()));
    await p.evaluate(()=>{Object.defineProperty(navigator,"clipboard",{value:{writeText:s=>window.copied=s},configurable:true})});
    await click("action");assert.match(await p.evaluate(()=>window.copied),/^#[A-F0-9]{6} /);
    await click("tool-style");await p.locator("#copy").click();
    assert.match(await p.evaluate(()=>window.copied),/^sidebar\.Style/);
    await resize(390,780);
    assert(!(await state()).sidebar_open);
    await p.touchscreen.tap(...await center("toggle"));await settle();
    assert.equal((await state()).modal,"sidebar");assert.equal(await target("info").count(),0);
    assert.equal(await canvas.getAttribute("aria-modal"),"true");
    await key("Tab");assert(await p.evaluate(()=>app.root.contains(document.activeElement)));
    await p.touchscreen.tap(368,30);await settle();
    assert.equal((await state()).modal,"");assert(!(await state()).inspector_open);
    await drag([8,230],[215,231]);assert.equal((await state()).modal,"sidebar");
    await p.touchscreen.tap(...await center("item-all"));await settle();
    assert.equal((await state()).selected,"all");assert.equal((await state()).modal,"");
    await drag([384,230],[180,230]);assert.equal((await state()).modal,"info");
    await key("Escape");assert.equal((await state()).focus,"info");
    await key("s");await key("End");await key("Enter");assert.equal((await state()).selected,"road");
    await p.emulateMedia({reducedMotion:"reduce",contrast:"more"});
    await p.waitForFunction(()=>app.state.finish.panel.opaque);
    await p.keyboard.press("i");await p.waitForFunction(()=>app.state.frame.inspector_open);
    assert(!(await state()).moving);
    await p.emulateMedia({reducedMotion:"no-preference",contrast:"no-preference"});await settle();
    await resize(800,600);
    await p.evaluate(()=>app.update({rtl:true,hinge:{x:394,y:0,w:12,h:600}}));await settle();
    assert((await state()).layout.split);
    assert((await center("item-road"))[0]>405);
    await click("info");assert.equal((await state()).modal,"");
    await click("item-coast");assert.equal((await state()).selected,"coast");
    assert.match((await state()).description,/High Tide/);
    assert((await center("close-info"))[0]<394);
    await p.evaluate(()=>app.update({rtl:false,hinge:{x:0,y:294,w:800,h:12}}));await settle();
    assert((await center("item-coast"))[1]<294);
    assert((await center("close-info"))[1]>306);
    if(page==="Sidebar.html"){
      await p.evaluate(()=>app.update({hinge:null,touch:false,rtl:false,reduced:true}));
      await resize(1000,636);
      if(!(await state()).inspector_open)await key("i");
      await checkWhitePhoto(p);
    }
    assert.deepEqual(errors,[]);
    await p.evaluate(()=>app.close());
    assert.equal(await canvas.count(),0);
    console.log(page,renderer,"offline, keyboard, pointer, touch, settings, RTL and split checks passed");
  }catch(e){
    console.error(page,renderer,errors,await p.evaluate(()=>[document.activeElement?.dataset.id,
      document.querySelector(".vantage")?.getAttribute("data-renderer"),app?.state?.frame.modal,app?.state?.file]).catch(()=>null));
    throw e;
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try{
    await verifyHost(browser);
    for(const renderer of ["WebGPU","Canvas"])for(const page of ["Sidebar.html","Inline.html"])
      await verify(browser,renderer,page);
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
