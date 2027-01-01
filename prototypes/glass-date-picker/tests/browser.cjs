// Run with a local Playwright install and Chrome. No network or server.
const {chromium}=require("playwright");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const base=resolve(__dirname,"../../../build/glass-date-picker");
const file=name=>pathToFileURL(resolve(base,name)).href;
const fixture={today:"2027-01-01",value:{range:true,start:"2027-01-05",end:"2027-01-09",start_time:1050,end_time:1125}};
const paint=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
const state=p=>p.evaluate(()=>app.snapshot());
const node=(p,id)=>p.locator('[data-id="'+id+'"]');
async function press(p,id,tap=false){
  const el=node(p,id);
  if(tap)await el.tap();else await el.click();
  await paint(p);
}
async function settle(p){
  await paint(p);
  await p.waitForFunction(()=>!app.state.frame.moving);
}
async function drag(p,a,b){
  const center=async id=>{
    const r=await node(p,id).boundingBox();
    return [r.x+r.width/2,r.y+r.height/2];
  };
  const start=await center(a);
  await p.mouse.move(...start);
  await p.mouse.down();
  await p.mouse.move(...(typeof b==="string"?await center(b):[start[0],start[1]+b]),{steps:6});
  await p.mouse.up();
  await settle(p);
}
async function calendar(p){
  const hit=id=>press(p,id);
  const keys=async(...keys)=>{
    for(const key of keys)await p.keyboard.press(key);
    await paint(p);
  };
  const grid=p.getByRole("grid");
  assert.equal(await grid.getByRole("gridcell").count(),42);
  assert.equal(await grid.locator("[aria-selected=true]").count(),5);
  assert.equal(await grid.locator("button[tabindex='0']").count(),1);
  assert.equal(await grid.locator("[aria-current=date]").getAttribute("data-id"),"day:2027-01-01");
  await drag(p,"day:2027-01-15","day:2027-01-12");
  assert.deepEqual((await state(p)).draft,{...fixture.value,start:"2027-01-12",end:"2027-01-15"});
  assert.deepEqual((await state(p)).value,fixture.value);
  await drag(p,"minute",-126);
  assert.equal((await state(p)).draft.end_time,1128);
  await hit("minute");
  await hit("minute:55");
  await node(p,"hour").focus();
  await keys("1","2","ArrowRight","0","7");
  assert.equal((await state(p)).draft.end_time,727);
  await keys("Enter","ArrowRight","ArrowDown");
  assert.equal((await state(p)).roving,"minute:25");
  assert.equal(await grid.locator("button[tabindex='0']").getAttribute("data-id"),"minute:25");
  await keys("Enter");
  assert.equal((await state(p)).draft.end_time,745);
  await hit("am");
  await hit("apply");
  const saved={...fixture.value,start:"2027-01-12",end:"2027-01-15",end_time:25};
  assert.deepEqual(await p.evaluate(()=>window.changes),[saved]);
  assert.match(await node(p,"open").getAttribute("aria-label"),/12:25 AM/);
  await hit("open");
  await hit("today");
  assert(await node(p,"apply").isDisabled());
  assert.match(await node(p,"end").getAttribute("aria-label"),/before start/);
  await hit("end");await hit("pm");await hit("hour");await hit("hour:6");
  assert(await node(p,"apply").isEnabled());
  await hit("tomorrow");assert.equal((await state(p)).draft.start,"2027-01-02");
  await hit("weekend");assert.equal((await state(p)).draft.end,"2027-01-03");
  await hit("week");assert.equal((await state(p)).draft.end,"2027-01-10");
  await hit("single");await hit("months");await hit("next");
  await hit("month:2028-02-01");await hit("day:2028-02-29");
  assert.equal((await state(p)).draft.start,"2028-02-29");
  await keys("Escape");
  assert.deepEqual((await state(p)).draft,saved);
  await keys("Enter");
  await node(p,"day:2027-01-12").focus();
  // Drive a burst of keydown events within one frame, before DOM reconciliation.
  await p.evaluate(()=>{
    for(const key of ["ArrowRight","ArrowRight","Enter","ArrowRight","Enter"])
      document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key,bubbles:true,cancelable:true}));
  });
  await paint(p);
  assert.deepEqual((await state(p)).draft,{...saved,start:"2027-01-14",end:"2027-01-15"});
  await keys("PageDown","Home","End");
  assert.match((await state(p)).title,/February 2027/);
  await hit("clear");await hit("day:2027-02-09");
  assert(await node(p,"apply").isDisabled());
  await keys("Control+Enter");
  assert((await state(p)).pending);
  await keys("ArrowRight","Enter","Control+Enter");
  assert.equal((await state(p)).value.end,"2027-02-10");
  assert.equal(await p.evaluate(()=>window.changes.length),2);
  assert.match(await p.getByRole("status").first().textContent(),/Applied/);
  await hit("open");
}
async function compact(p){
  const tap=id=>press(p,id,true);
  await p.setViewportSize({width:320,height:520});
  await p.evaluate(model=>{app.replace(model);app.update({touch:true})},fixture);
  await settle(p);
  assert.equal(await node(p,"minute").count(),0);
  await tap("end");await tap("minute");await tap("minute:15");
  assert.equal((await state(p)).draft.end_time,1095);
  await tap("back");
  if(await node(p,"quick").count())await tap("quick");
  await tap("week");
  assert.equal((await state(p)).draft.start,"2027-01-04");
  await tap("end");
  await p.setViewportSize({width:890,height:546});
  await p.evaluate(()=>app.update({hinge:{x:439,y:0,w:12,h:546},scale:1.55,rtl:true}));
  await settle(p);
  assert.equal(await p.locator('[data-lens="inspector"]').count(),1);
  assert.equal(await p.locator('[data-lens="calendar"]').evaluate(el=>getComputedStyle(el).zIndex),"0");
  const boxes=await p.locator("[data-id]").evaluateAll(items=>items.map(item=>{
    const {left,right,width,height}=item.getBoundingClientRect();
    return [item.dataset.id,left,right,width,height];
  }));
  assert(boxes.every(([,l,r,w,h])=>(l>=451||r<=439)&&w>=43.97&&h>=43.97));
  await tap("am");assert.equal((await state(p)).draft.end_time,375);
  await node(p,"day:2027-01-04").focus();
  await p.keyboard.press("ArrowLeft");await paint(p);
  assert.equal((await state(p)).focus,"day:2027-01-05");
  await p.evaluate(()=>app.update({hinge:null,scale:1,rtl:false,opaque:true,reduced:true}));
  await paint(p);
  assert(await p.evaluate(()=>app.state.finish.plate.opaque));
  await tap("next");
  assert(!(await p.evaluate(()=>app.state.frame.moving)));
  await p.evaluate(()=>app.update({opaque:false}));
  await settle(p);
}
async function styling(p){
  const hit=id=>press(p,id);
  await hit("style");
  await p.locator("#monday").uncheck();
  await paint(p);
  assert.equal(await p.evaluate(()=>app.state.style.monday),false);
  await p.keyboard.press("Escape");await paint(p);
  assert.equal(await p.evaluate(()=>app.state.style.monday),true);
  await hit("style");await p.locator("#daylight").uncheck();await p.locator("#copy").click();
  await p.waitForFunction(()=>window.copied?.includes("daylight: false"));
  assert.match(await p.evaluate(()=>window.copied),/^solsticekit.Style/);
  await p.evaluate(()=>window.denyCopy=true);
  await hit("style");await p.locator("#reset").click();await paint(p);await p.locator("#copy").click();
  const manual=p.locator("#manual textarea");
  await manual.waitFor();
  assert.match(await manual.inputValue(),/daylight: true/);
  assert(await manual.evaluate(el=>el.selectionStart===0&&el.selectionEnd===el.value.length));
  await p.locator("#manual button").click();
}
async function pixels(p){
  const box=await p.locator('[data-lens="calendar"]').boundingBox();
  const bytes=await p.screenshot({clip:box});
  return p.evaluate(async data=>{
    const img=new Image();
    img.src="data:image/png;base64,"+data;
    await img.decode();
    const c=document.createElement("canvas");
    c.width=120;c.height=84;
    const g=c.getContext("2d");g.drawImage(img,0,0,c.width,c.height);
    return Array.from(g.getImageData(0,0,c.width,c.height).data);
  },bytes.toString("base64"));
}
const samples=new Map();
const delta=(a,b)=>a.reduce((total,v,i)=>total+Math.abs(v-b[i]),0)/a.length;
async function optics(p,backend){
  const base=await pixels(p);
  samples.set(backend,base);
  await p.evaluate(()=>app.configure({...app.state.style,refraction:0}));await settle(p);
  const flat=await pixels(p);
  assert(delta(base,flat)>.05,"Refraction didn't move the artwork");
  await p.evaluate(()=>app.configure({...app.state.style,tint:.65}));await settle(p);
  assert(delta(flat,await pixels(p))>2,"Tint should change the plate");
  await p.evaluate(()=>app.configure());await settle(p);
}
async function run(browser,renderer,page){
  const p=await browser.newPage({offline:true,hasTouch:true,viewport:{width:928,height:690}});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(/^https?:/.test(r.url()))errors.push(r.url())});
  p.setDefaultTimeout(12000);
  try{
    await p.addInitScript(()=>{
      window.changes=[];
      document.addEventListener("datechange",e=>window.changes.push(e.detail));
      Object.defineProperty(navigator,"clipboard",{value:{async writeText(text){
        if(window.denyCopy)throw Error("No permission");
        window.copied=text;
      }}});
    });
    await p.goto(file(page)+(renderer==="Canvas"?"?renderer=canvas":""));
    await p.waitForFunction(target=>document.querySelector(".solstice")?.dataset.renderer===target&&app.state&&!app.state.finish.plate.opaque,renderer);
    await p.evaluate(model=>app.replace(model),fixture);
    await settle(p);
    if(page==="Solstice.html")await optics(p,renderer);
    await calendar(p);
    await compact(p);
    await styling(p);
    assert.equal(await p.locator(".solstice").getAttribute("data-renderer"),renderer);
    assert.deepEqual(errors,[]);
    console.log(page,renderer,"passed offline, including input, dates, time, styling and fold changes");
  }finally{await p.close()}
}
async function embed(browser){
  const p=await browser.newPage({offline:true,viewport:{width:920,height:775}});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  try{
    await p.setContent('<div id="one"></div><div id="two"></div>');
    await p.addStyleTag({path:resolve(base,"Solstice.css")});
    await p.addStyleTag({content:"body{display:flex}body>div{position:relative;width:434px;height:742px}"});
    const source=readFileSync(resolve(base,"Solstice.mjs"),"utf8");
    assert(!source.includes("data:image/jpeg"));
    await p.evaluate(async({url,model})=>{
      const {mountSolstice}=await import(url);
      window.actions=[];
      window.first=mountSolstice(document.getElementById("one"),{
        model,style:{monday:false},renderer:"canvas",onApply:value=>actions.push(value)
      });
      window.second=mountSolstice(document.getElementById("two"),{
        model:{today:"2028-02-29",low:"2028-02-29",high:"2028-03-01"},renderer:"canvas"
      });
    },{url:"data:text/javascript;base64,"+Buffer.from(source).toString("base64"),model:fixture});
    await paint(p);
    const a=p.locator("#one"),b=p.locator("#two");
    assert(await p.evaluate(()=>first.state.finish.plate.opaque));
    assert(await node(b,"day:2028-02-28").isDisabled());
    assert(await node(b,"weekend").isDisabled());
    await node(a,"week").click();
    await node(a,"apply").click();
    assert.equal(await p.evaluate(()=>actions[0].start),"2027-01-03");
    assert.equal(await p.evaluate(()=>second.snapshot().draft.start),"");
    await node(b,"today").evaluate(el=>el.click());
    await node(b,"minute").evaluate(el=>{
      el.value=42;el.dispatchEvent(new Event("change",{bubbles:true}));
    });
    await node(b,"apply").click();
    assert.equal(await p.evaluate(()=>second.snapshot().value.start_time),582);
    assert.equal(await p.evaluate(()=>first.snapshot().value.start_time),1050);
    await p.evaluate(()=>{first.close();first.close();second.close()});
    assert.equal(await p.locator(".solstice").count(),0);
    assert.deepEqual(errors,[]);
    console.log("Two independent embeds, bounded dates, assistive activation and teardown passed");
  }finally{await p.close()}
}
async function main(){
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    for(const backend of ["WebGPU","Canvas"])
      for(const page of ["Solstice.html","Inline.html"])await run(browser,backend,page);
    const difference=delta(samples.get("WebGPU"),samples.get("Canvas"));
    assert(difference<12,"Glass diverged by "+difference);
    console.log("Mean absolute renderer difference",difference.toFixed(2),"/ 255");
    await embed(browser);
  }finally{await browser.close()}
}
main().catch(e=>{console.error(e);process.exitCode=1});
