// Run both saved pages offline. No dev server or external images.
const {chromium}=require("playwright");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/glass-split-inspector");
const node=(p,id)=>p.locator('[data-id="'+id+'"]');
const snapshot=p=>p.evaluate(()=>app.snapshot());
const focus=p=>p.evaluate(()=>document.activeElement.dataset.id);
const width=async(p,id)=>+await node(p,id).getAttribute("aria-valuenow");

async function settle(p){
  await p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
  await p.waitForFunction(()=>app.state&&!app.state.frame.moving);
}
async function hit(p,id,touch=false){
  if(touch)await node(p,id).tap();else await node(p,id).click();
  await settle(p);
}
async function key(p,name){
  await p.keyboard.press(name);
  await settle(p);
}
async function start(p,id,delta){
  const b=await node(p,id).boundingBox();
  assert(b,id);
  const x=b.x+b.width/2,y=b.y+b.height/2;
  await p.mouse.move(x,y);
  await p.mouse.down();
  await p.mouse.move(x+delta,y,{steps:5});
  await settle(p);
}
async function drag(p,id,delta){
  await start(p,id,delta);await p.mouse.up();await settle(p);
}
async function desktop(p){
  assert.equal(await p.getByRole("separator").count(),2);
  assert.equal(await node(p,"leading").getAttribute("aria-orientation"),"vertical");
  await node(p,"dial-light").focus();await key(p,"ArrowUp");
  assert.equal(await width(p,"dial-light"),1);
  await hit(p,"next");
  assert.equal(await width(p,"dial-light"),0);
  await node(p,"dial-light").focus();await key(p,"ArrowUp");
  assert.equal(await width(p,"dial-light"),1);
  await hit(p,"action");await hit(p,"previous");
  assert.equal(await width(p,"dial-light"),1);
  await hit(p,"action");
  await drag(p,"leading",62);
  await drag(p,"trailing",-37);
  assert.deepEqual([await width(p,"leading"),await width(p,"trailing")],[278,265]);
  await start(p,"leading",-35);
  await key(p,"Escape");await p.mouse.up();
  assert.equal(await width(p,"leading"),278);
  await node(p,"trailing").focus();
  await key(p,"ArrowLeft");
  assert.equal(await width(p,"trailing"),273);
  await key(p,"Home");
  assert.equal(await width(p,"trailing"),182);
  await key(p,"]");await key(p,"Shift+]");
  assert.deepEqual([await width(p,"leading"),await width(p,"trailing")],[286,190]);
  await key(p,"s");assert.equal(await node(p,"leading").count(),0);
  await key(p,"v");assert.equal(await p.getByRole("separator").count(),0);
  await key(p,"v");assert.equal(await p.getByRole("separator").count(),1);
  await key(p,"Control+Meta+s");
  assert.equal(await width(p,"leading"),286);
  await key(p,"Alt+Meta+i");assert.equal(await node(p,"trailing").count(),0);
  await key(p,"i");
  await key(p,"F6");assert.equal(await focus(p),"group-water");
  await key(p,"ArrowLeft");assert.equal(await node(p,"item-print0").count(),0);
  await key(p,"ArrowRight");assert.equal(await node(p,"group-water").getAttribute("aria-expanded"),"true");
  await key(p,"Tab");await key(p,"ArrowDown");await key(p,"Enter");
  assert.equal((await snapshot(p)).file,"Coast");
  await drag(p,"dial-light",35);
  const exposure=await width(p,"dial-light");
  assert(exposure>0);
  await hit(p,"tool-favorite");
  assert.equal(await node(p,"tool-favorite").getAttribute("aria-pressed"),"true");
  await hit(p,"item-print2");assert.equal((await snapshot(p)).file,"Pond");
  assert.equal(await width(p,"dial-light"),0);
  await hit(p,"previous");assert.equal(await width(p,"dial-light"),exposure);
  assert((await snapshot(p)).favorite);
  await hit(p,"action");assert.equal(await width(p,"dial-light"),0);
  await key(p,"f");assert(!(await snapshot(p)).favorite);
  await hit(p,"focus");assert.equal(await p.getByRole("separator").count(),0);
  await hit(p,"focus");assert.equal(await p.getByRole("separator").count(),2);
  await start(p,"leading",30);
  await p.setViewportSize({width:400,height:780});await settle(p);
  await p.mouse.up();await settle(p);
  assert.equal(await p.getByRole("separator").count(),0);
  await key(p,"i");
  assert.equal(await focus(p),"close");
  await key(p,"Shift+Tab");assert.equal(await focus(p),"action");
  await key(p,"Tab");assert.equal(await focus(p),"close");
  await key(p,"Escape");assert.equal(await focus(p),"inspector");
  await p.setViewportSize({width:1040,height:662});await settle(p);
  assert.equal(await width(p,"leading"),286);
  await p.evaluate(()=>app.update({rtl:true}));await settle(p);
  const a=await node(p,"leading").boundingBox(),b=await node(p,"trailing").boundingBox();
  assert(a.x>b.x);
  await drag(p,"leading",-22);assert.equal(await width(p,"leading"),308);
  await node(p,"trailing").focus();await key(p,"ArrowRight");assert.equal(await width(p,"trailing"),198);
  await p.evaluate(()=>app.update({rtl:false}));await settle(p);
}

async function swipe(p,from,to){
  const dev=await p.context().newCDPSession(p);
  const touch=(type,points)=>dev.send("Input.dispatchTouchEvent",{type,touchPoints:points});
  await touch("touchStart",[from]);
  for(let i=1;i<=6;i++){
    await touch("touchMove",[{x:from.x+(to.x-from.x)*i/6,y:from.y+(to.y-from.y)*i/6}]);
  }
  await touch("touchEnd",[]);await dev.detach();await settle(p);
}
async function mobile(p){
  assert((await snapshot(p)).layout.compact);
  await hit(p,"sidebar",true);
  assert.equal((await snapshot(p)).focus,"");
  assert.equal(await p.getByRole("dialog",{name:"Library"}).count(),1);
  assert.equal(await node(p,"next").count(),0);
  await hit(p,"item-print3",true);
  assert.equal((await snapshot(p)).file,"Lift");
  await hit(p,"sidebar",true);
  await swipe(p,{x:210,y:200},{x:15,y:200});
  assert.equal((await snapshot(p)).modal,"");
  await hit(p,"inspector",true);
  assert.equal(await node(p,"sidebar").count(),0);
  await hit(p,"expand",true);
  assert.equal(await node(p,"expand").getAttribute("aria-label"),"Reduce inspector");
  await node(p,"dial-color").evaluate(el=>{el.value=27;el.dispatchEvent(new Event("input",{bubbles:true}))});
  await settle(p);assert.equal(await width(p,"dial-color"),27);
  const box=await node(p,"dial-warmth").boundingBox();
  await swipe(p,{x:box.x+box.width/2,y:box.y+40},{x:box.x+box.width-24,y:box.y+40});
  assert(await width(p,"dial-warmth")>25);
  await hit(p,"expand",true);
  const h=await node(p,"expand").boundingBox();
  await swipe(p,{x:150,y:h.y+22},{x:150,y:545});
  assert.equal((await snapshot(p)).modal,"");
  await hit(p,"sidebar",true);
  await p.touchscreen.tap(355,270);await settle(p);
  assert.equal((await snapshot(p)).file,"Lift");
  assert.equal((await snapshot(p)).modal,"");
  await hit(p,"inspector",true);
  await p.setViewportSize({width:960,height:656});
  await p.evaluate(()=>app.update({hinge:{x:474,y:0,w:12,h:556}}));await settle(p);
  const open=await snapshot(p);
  assert(!open.modal&&open.layout.folded_out&&open.layout.canvas.x>486);
  assert.equal(await width(p,"dial-color"),27);
  assert.equal(await p.getByRole("separator").count(),2);
  await p.evaluate(()=>app.update({hinge:{x:0,y:272,w:960,h:12}}));await settle(p);
  assert((await snapshot(p)).layout.stacked);
  await p.evaluate(()=>app.update({hinge:null}));await p.setViewportSize({width:375,height:755});await settle(p);
  assert.equal((await snapshot(p)).file,"Lift");
}

async function style(p,touch){
  const style=p.locator("#glass");
  await hit(p,"style",touch);assert(await style.isVisible());
  const before=await p.evaluate(()=>app.state.style);
  await p.locator("#tint").fill("0.35");await settle(p);
  assert(Math.abs((await p.evaluate(()=>app.state.style.tint))-.35)<.001);
  await key(p,"Escape");assert(!await style.isVisible());
  assert.deepEqual(await p.evaluate(()=>app.state.style),before);
  assert.equal(await focus(p),"style");
  await key(p,"g");
  await p.locator("#reset").click();await settle(p);
  await p.locator("#copy").click();await settle(p);
  if(touch){
    await p.locator("#manual[open]").waitFor();
    assert.match(await p.locator("#manual textarea").inputValue(),/loomkit.Style/);
    await p.locator("#manual button").click();
  }else assert.match(await p.evaluate(()=>window.copied),/sidebar: 216.000, inspector: 228.000/);
  await p.emulateMedia({reducedMotion:"reduce",contrast:"more"});await settle(p);
  await p.waitForFunction(()=>app.state.finish.plate.opaque);
  await hit(p,"sidebar",touch);
  assert(!(await p.evaluate(()=>app.state.frame.moving)));
}

async function run(browser,renderer,page){
  const touch=page==="Inline.html";
  const p=await browser.newPage({offline:true,viewport:touch?{width:375,height:755}:{width:1040,height:662},
    isMobile:touch,hasTouch:touch});
  p.setDefaultTimeout(8000);
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  try{
    await p.addInitScript(deny=>{
      window.actions=[];
      document.addEventListener("loomaction",e=>window.actions.push(e.detail.action));
      Object.defineProperty(navigator,"clipboard",{value:{async writeText(text){
        if(deny)throw Error("denied");window.copied=text;
      }}});
    },touch);
    await p.goto(pathToFileURL(resolve(out,page)).href+(renderer==="Canvas"?"?renderer=canvas":""));
    const ready=()=>p.waitForFunction(r=>document.querySelector(".loom")?.dataset.renderer===r&&
      app.state&&!app.state.finish.plate.opaque,renderer);
    await ready();await settle(p);
    if(touch)await mobile(p);else await desktop(p);
    await ready();
    await style(p,touch);
    const actions=await p.evaluate(()=>window.actions);
    assert(actions.includes("select")&&actions.includes("style"));
    assert.deepEqual(errors,[]);
    await p.evaluate(()=>app.close());
    console.log(renderer,page,"passed offline");
  }finally{await p.close()}
}

async function embeds(browser){
  const p=await browser.newPage({offline:true,viewport:{width:980,height:660}});
  const errors=[];
  p.setDefaultTimeout(5000);
  p.on("pageerror",e=>errors.push(e.message));
  try{
    await p.setContent('<input id="outside" aria-label="Host"><main><section></section><section></section></main>'+
      '<style>section{position:relative;display:inline-block;width:446px;height:510px}</style>');
    await p.addStyleTag({path:resolve(out,"Loom.css")});
    await p.evaluate(async src=>{
      const url=URL.createObjectURL(new Blob([src],{type:"text/javascript"}));
      const {mountLoom}=await import(url);
      URL.revokeObjectURL(url);
      const [a,b]=document.querySelectorAll("section");
      window.actions=[];
      const model={library:{navigation:{title:"Workspace",sections:[
        {id:"g",title:"Projects",items:[{id:"file",title:"Documents"},{id:"draft",title:"Drafts"}]}]},
        content:{title:"Files",tools:[{id:"folder",label:"New folder",symbol:"folder"}]},
        details:{heading:"Details",action:"Save"}},dials:[{id:"amount",label:"Size",value:15}]};
      window.first=mountLoom(a,{model,reduced:true,onAction({action,snapshot}){actions.push([action,snapshot.selected])}});
      window.second=mountLoom(b,{model,reduced:true});
    },readFileSync(resolve(out,"Loom.mjs"),"utf8"));
    await p.waitForFunction(()=>first.state&&second.state);
    const a=p.locator("section").first(),b=p.locator("section").last();
    assert(await p.evaluate(()=>first.state.finish.plate.opaque));
    await node(a,"sidebar").click();
    await node(a,"item-draft").click();
    await node(a,"tool-folder").click();
    await node(a,"inspector").click();
    await node(a,"dial-amount").focus();
    await p.keyboard.press("ArrowUp");
    await node(a,"action").click();
    assert.deepEqual(await p.evaluate(()=>actions),[["select","draft"],["tool-folder","draft"],["dial-amount","draft"],["action","draft"]]);
    assert.deepEqual(await p.evaluate(()=>[first.snapshot().dials[0].value,second.snapshot().dials[0].value]),[16,15]);
    await p.locator("#outside").click();
    await p.waitForFunction(()=>!first.state.snapshot.modal);
    assert.equal(await p.evaluate(()=>document.activeElement.id),"outside");
    await node(b,"sidebar").click();
    await node(b,"item-file").waitFor();
    assert.equal(await node(b,"item-file").getAttribute("aria-current"),"true");
    await p.keyboard.press("Escape");
    await node(b,"sidebar").waitFor();
    await p.evaluate(()=>first.update({globalKeys:true}));
    await node(a,"sidebar").hover();await p.mouse.down();
    await p.evaluate(()=>{first.root.parentElement.style.display="none";first.update({})});
    await p.mouse.up();await p.keyboard.press("s");
    await p.evaluate(()=>{first.root.parentElement.style.display="";first.update({})});
    await node(a,"sidebar").waitFor();
    assert.equal((await p.evaluate(()=>first.snapshot())).modal,"");
    await p.evaluate(()=>first.replace({library:{content:{title:"Empty"}}}));
    await p.waitForFunction(()=>!first.root.querySelector('[data-id="inspector"]'));
    assert.equal(await node(b,"inspector").count(),1);
    await p.evaluate(()=>{first.close();first.close();second.close()});
    assert.equal(await p.locator(".loom").count(),0);
    assert.deepEqual(errors,[]);
    console.log("Separate mounts, host actions, hidden pointer cancellation, focus and disposal passed");
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const renderer of ["WebGPU","Canvas"])for(const page of ["Loom.html","Inline.html"])await run(browser,renderer,page);
    await embeds(browser);
  }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
