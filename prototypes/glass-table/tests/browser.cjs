// Offline integration tests for the importable module and both single-file demos.
const {chromium}=require("playwright");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const assert=require("node:assert/strict");
const base=resolve(__dirname,"../../../build/glass-table");
const file=name=>pathToFileURL(resolve(base,name)).href;
const tick=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));

const at=(p,id)=>p.locator('[data-id="'+id+'"]');
const snapshot=p=>p.evaluate(()=>app.snapshot());
const frame=p=>p.evaluate(()=>app.state.frame);
async function settle(p){
  await tick(p);
  await p.waitForFunction(()=>!app.state.frame.moving);
}

async function hosts(browser){
  const p=await browser.newPage({offline:true,viewport:{width:940,height:520}});
  const errors=[];
  p.setDefaultTimeout(8000);
  p.on("pageerror",e=>errors.push(e.message));
  try{
    await p.goto(file("Cairn.css"));
    await p.setContent('<button>Before</button><main><div id="one"></div><div id="two"></div></main><button>After</button>');
    await p.addStyleTag({content:readFileSync(resolve(base,"Cairn.css"),"utf8")+
      "main{display:flex}#one,#two{position:relative;width:442px;height:420px}"});
    const code=readFileSync(resolve(base,"Cairn.mjs"),"utf8");
    assert(!code.includes("data:image/jpeg"));
    await p.evaluate(async url=>{
      const {mountCairn}=await import(url);
      const model={title:"Stock",columns:[{label:"Name"},{label:"Cost",numeric:true,trailing:true}],
        rows:[{id:"a",cells:[{text:"Tea"},{text:"$11",number:11}]},{id:"b",cells:[{text:"Coffee"},{text:"$3",number:3}]}]};
      window.log=[];
      window.first=mountCairn(document.getElementById("one"),{model,renderer:"canvas",reduced:true,
        onChange:c=>log.push(c.action),onCopy:value=>log.push(value)});
      window.other=mountCairn(document.getElementById("two"),{model:{...model,title:"Drinks"},renderer:"canvas",reduced:true});
    },"data:text/javascript;base64,"+Buffer.from(code).toString("base64"));
    const a=p.locator("#one"),b=p.locator("#two");
    await at(a,"sort:1").click();
    await at(a,"check:b").click();await at(a,"copy").click();
    assert.deepEqual(await p.evaluate(()=>first.snapshot().visible),["b","a"]);
    assert.deepEqual(await p.evaluate(()=>other.snapshot().selected),[]);
    assert.deepEqual(await p.evaluate(()=>log),["sort","selection","Name\tCost\nCoffee\t$3","copy"]);
    await at(b,"mark:a").click();
    assert.deepEqual(await p.evaluate(()=>other.snapshot().saved),["a"]);
    await p.evaluate(()=>first.update({title:"Books",columns:[{label:"Title"}],rows:[{id:"b",cells:[{text:"Peter Pan"}]}]}));
    await tick(p);
    assert.equal(await at(a,"check:b").getAttribute("aria-checked"),"true");
    assert(await at(a,"row:b").getAttribute("aria-label").then(s=>s.includes("Peter Pan")));
    await p.evaluate(()=>{first.close();first.close();other.close()});
    assert.equal(await p.locator(".cairn").count(),0);
    assert.deepEqual(errors,[]);
    console.log("Two independent mounts, custom data, clipboard callback, update and teardown passed");
  }finally{await p.close()}
}

// Sample inside each lens, away from its glyphs. The photograph, controls,
// layout and camera stay still while the rows behind them move.
async function pixels(p,which){
  return p.evaluate(id=>{
    const canvas=document.querySelector("canvas");
    const g=canvas.getContext("2d",{willReadFrequently:true});
    const {box:b}=app.state.frame.lenses.find(l=>l.id===id);
    const pixels=[];
    for(const h of [4,7,12,b.h-5,b.h-9]){
      const line=g.getImageData(Math.ceil(b.x+17),Math.floor(b.y+h),Math.floor(b.w-34),1).data;
      for(let x=0;x<line.length;x+=12)pixels.push(...line.slice(x,x+3));
    }
    return pixels;
  },which);
}
const delta=(a,b)=>a.reduce((sum,n,i)=>sum+Math.abs(n-b[i]),0)/a.length;
const samples=new Map();
async function optics(p,renderer){
  await at(p,"check:blue").click();
  await p.mouse.move(2,2);await settle(p);
  const initial=await frame(p),ids=["columns","filters","batch"];
  const before=await Promise.all(ids.map(id=>pixels(p,id)));
  samples.set(renderer,before.flat());
  await p.evaluate(()=>app.element.scrollTop=131);
  await p.waitForFunction(()=>Math.abs(app.state.frame.offset-131)<1);
  await p.waitForFunction(()=>document.querySelector("canvas").dataset.sampling==="full");
  const scrolled=await frame(p);
  assert.deepEqual(scrolled.lenses,initial.lenses);
  const after=await Promise.all(ids.map(id=>pixels(p,id)));
  const difference=ids.map((_,i)=>delta(before[i],after[i]));
  console.log(renderer,"scroll deltas for header, filters and batch",difference.map(n=>n.toFixed(2)));
  assert(difference.every(n=>n>1));
  await p.evaluate(()=>app.configure({refraction:0}));await settle(p);
  assert(delta(after[0],await pixels(p,"columns"))>.1);
  await p.evaluate(()=>{app.configure();app.element.scrollTop=0});await settle(p);
  await at(p,"clear").click();await settle(p);
  await p.emulateMedia({contrast:"more",reducedMotion:"reduce"});
  await p.waitForFunction(()=>app.state.finish.plate.opaque);
  await at(p,"check:blue").click();await p.mouse.move(0,0);await settle(p);
  const solid=await pixels(p,"columns");
  await p.evaluate(()=>app.element.scrollTop=131);
  await p.waitForFunction(()=>Math.abs(app.state.frame.offset-131)<1);
  assert.equal(delta(solid,await pixels(p,"columns")),0,"Opaque header must not include any scrolling ink");
  await at(p,"clear").click();
  await p.evaluate(()=>app.element.scrollTop=0);await tick(p);
  await p.emulateMedia({contrast:"no-preference",reducedMotion:"no-preference"});
  await p.waitForFunction(()=>!app.state.finish.plate.opaque);
}

async function verify(browser,renderer,name){
  const p=await browser.newPage({offline:true,hasTouch:true,viewport:{width:910,height:660}});
  const errors=[];
  p.setDefaultTimeout(10000);
  p.on("pageerror",e=>errors.push(e.message));
  p.on("console",e=>{if(e.type()==="error")errors.push(e.text())});
  await p.addInitScript(()=>{
    window.copied=[];
    Object.defineProperty(navigator,"clipboard",{configurable:true,value:{writeText:async text=>copied.push(text)}});
  });
  const click=async (id,mods=[])=>{await at(p,id).click({modifiers:mods});await settle(p)};
  const key=async k=>{await p.keyboard.press(k);await settle(p)};
  const focus=()=>p.evaluate(()=>document.activeElement?.dataset?.id);
  try{
    await p.goto(file(name)+(renderer==="Canvas"?"?renderer=canvas":""));
    await p.waitForFunction(target=>document.querySelector("canvas")?.dataset.renderer===target,renderer);
    await p.waitForFunction(()=>performance.getEntriesByType("resource").every(e=>e.name.startsWith("data:")));
    await settle(p);
    assert.equal(await p.getByRole("grid",{name:"Trails"}).count(),1);
    assert.equal(await p.getByRole("checkbox",{name:"Select Blue Lake"}).count(),1);
    assert.equal(await p.locator(".cairn").evaluate(n=>n.clientHeight),name==="Inline.html"?556:660);
    if(name==="Table.html")await optics(p,renderer);
    const original=await snapshot(p);
    await click("sort:2");
    assert.equal((await snapshot(p)).visible[0],"fern");
    assert.equal(await at(p,"sort:2").evaluate(el=>el.parentElement.getAttribute("aria-sort")),"ascending");
    await click("sort:2");assert.equal((await snapshot(p)).visible[0],"ice");
    await click("sort:2");assert.deepEqual((await snapshot(p)).visible,original.visible);
    await click("row:blue");await click("row:moss",["Meta"]);
    assert.deepEqual((await snapshot(p)).selected,["blue","moss"]);
    assert.equal(await at(p,"all").getAttribute("aria-checked"),"mixed");
    await click("row:point",["Shift"]);
    assert.deepEqual((await snapshot(p)).selected,["moss","wire","point"]);
    await click("filter:3");
    assert.equal((await frame(p)).hidden,3);
    await click("all");assert.equal((await frame(p)).count,8);
    await click("all");assert.equal((await frame(p)).count,3);
    await click("copy");
    assert.equal(await p.evaluate(()=>copied[0].split("\n").length),4);
    await p.evaluate(()=>{
      navigator.clipboard.writeText=async()=>{throw new Error("No clipboard access")};
    });
    await click("copy");
    assert.equal(await p.locator("#manual textarea").inputValue(),await p.evaluate(()=>copied[0]));
    await p.locator("#manual button").click();await settle(p);
    assert.equal(await focus(),"copy");
    await p.evaluate(()=>{navigator.clipboard.writeText=async text=>copied.push(text)});
    await click("save");assert((await snapshot(p)).saved.includes("wire"));
    await click("undo");assert.deepEqual((await snapshot(p)).saved,original.saved);
    await click("filter:0");await click("saved");
    assert.deepEqual((await snapshot(p)).visible,original.saved);
    await click("all");await click("save");
    assert.equal((await frame(p)).total,0);
    await click("reset");await click("undo");
    assert.equal(await p.getByRole("columnheader").first().locator("button").getAttribute("data-id"),"all");
    assert.deepEqual((await snapshot(p)).saved,original.saved);
    await at(p,"row:blue").focus();await key("End");
    assert.equal(await focus(),"row:rainbow");
    assert((await frame(p)).offset>100);
    await key("Space");assert.equal(await focus(),"row:rainbow");
    await p.setViewportSize({width:390,height:620});await settle(p);
    assert.equal(await focus(),"row:rainbow");
    assert(await at(p,"row:rainbow").isVisible());
    await p.setViewportSize({width:910,height:660});await settle(p);
    assert.equal(await focus(),"row:rainbow");
    await key("Shift+ArrowUp");
    assert.deepEqual((await snapshot(p)).selected,["spire","rainbow"]);
    await key("Control+a");assert.equal((await frame(p)).count,16);
    await key("Control+c");assert.equal(await p.evaluate(()=>copied.at(-1).split("\n").length),17);
    await key("Escape");await key("Home");assert.equal(await focus(),"row:blue");
    await key("PageDown");assert.notEqual(await focus(),"row:blue");
    await key("Home");
    await at(p,"filter:0").focus();await key("ArrowRight");
    assert.equal(await focus(),"filter:1");assert.equal((await frame(p)).total,5);
    await key("ArrowLeft");
    await click("style");
    assert(await p.locator("#glass").isVisible());
    await p.locator("#compact").check();
    await p.locator("#blur").fill("9");await tick(p);
    assert.equal((await frame(p)).step,56);
    await p.locator("#copy").click();await settle(p);
    assert.match(await p.evaluate(()=>copied.at(-1)),/cairnkit\.Style .*[\s\S]*blur: 9\.000[\s\S]*compact: true/);
    assert.equal(await focus(),"style");
    await click("style");await p.locator("#reset").click();await tick(p);
    await p.locator("#done").click();await settle(p);
    assert.equal((await frame(p)).step,73);
    await p.evaluate(()=>app.element.scrollTop=292);
    await p.waitForFunction(()=>Math.abs(app.state.frame.offset-292)<1);
    await p.setViewportSize({width:390,height:844});await settle(p);
    const cards=await frame(p);
    assert(cards.compact);
    assert(Math.abs(cards.offset-4*cards.step)<1,"retain the first visible row through reflow");
    await p.evaluate(()=>app.element.scrollTop=0);
    await p.waitForFunction(()=>app.state.frame.offset===0);
    const box=await at(p,"row:blue").boundingBox();
    const x=box.x+box.width*.5,y=box.y+box.height*.5;
    await p.mouse.move(x,y);await p.mouse.down();await p.mouse.move(x+24,y);await p.mouse.up();
    assert.equal((await snapshot(p)).selected.length,0,"dragging within a row cancels the click");
    await p.mouse.move(x,y);await p.mouse.down();await p.mouse.move(0,0);await p.mouse.up();
    await at(p,"style").focus();await key("Tab");
    assert.equal(await focus(),"all");assert.equal((await frame(p)).focus,"all");
    // A card's lower metrics are part of the row, even underneath the
    // accessory column. Its bookmark still gets a separate hit above.
    await p.touchscreen.tap(Math.round(box.x+box.width-23),Math.round(box.y+box.height-16));
    await settle(p);
    assert.deepEqual((await snapshot(p)).selected,["blue"]);
    assert.deepEqual((await snapshot(p)).saved,original.saved);
    await at(p,"clear").tap();await settle(p);
    await at(p,"mark:blue").tap();await settle(p);
    assert(!(await snapshot(p)).saved.includes("blue"));
    await at(p,"mark:blue").tap();await settle(p);
    await at(p,"check:blue").tap();await settle(p);
    await at(p,"check:sawtooth").tap();await settle(p);
    assert.equal((await frame(p)).count,2);
    await at(p,"clear").tap();await settle(p);
    const session=await p.context().newCDPSession(p);
    const swipe=async (type,y)=>session.send("Input.dispatchTouchEvent",{type,touchPoints:y?[{x:185,y}]:[]});
    await swipe("touchStart",470);
    for(let i=1;i<=8;i++){await swipe("touchMove",470-i*24);await tick(p)}
    await swipe("touchEnd");
    await p.waitForFunction(()=>app.state.frame.offset>60);
    assert.equal((await frame(p)).count,0,"scrolling the cards must not select one");
    await p.setViewportSize({width:320,height:664});
    await p.evaluate(()=>{
      document.documentElement.style.fontSize="24px";document.documentElement.dir="rtl";
      window.dispatchEvent(new Event("resize"));
    });
    await settle(p);
    assert((await frame(p)).step>140);
    assert((await at(p,"saved").boundingBox()).x<108);
    await click("filter:0");await at(p,"filter:0").focus();await key("ArrowLeft");
    assert.equal(await focus(),"filter:1");
    const rtl=await at(p,"check:moss").boundingBox();
    assert(rtl.x>235);
    assert.equal(await p.locator("canvas").getAttribute("data-renderer"),renderer);
    assert.deepEqual(errors,[]);
    console.log(name,renderer,"sorts, range, save/undo, scroll cancellation, keyboard, RTL, large text and style passed");
  }catch(error){
    console.error(name,renderer,errors,await p.evaluate(()=>[document.activeElement?.dataset?.id,
      document.querySelector("canvas")?.dataset.renderer,typeof app!=="undefined"&&app?.state?.frame?.offset]));
    throw error;
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    await hosts(browser);
    for(const renderer of ["WebGPU","Canvas"])for(const name of ["Table.html","Inline.html"])await verify(browser,renderer,name);
    const a=samples.get("WebGPU"),b=samples.get("Canvas");
    console.log(a.length,"glass channel samples, mean renderer difference",delta(a,b).toFixed(2));
    assert(delta(a,b)<4);
  }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
