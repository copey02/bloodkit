// Offline integration tests for the importable module and both single-file demos.
const {chromium}=require("playwright");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const assert=require("node:assert/strict");
const base=resolve(__dirname,"../../../build/glass-controls");
const file=name=>pathToFileURL(resolve(base,name)).href;
const tick=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));

async function hosts(browser){
  const p=await browser.newPage({offline:true,viewport:{width:935,height:620}});
  try{
    await p.setContent('<button>Before</button><div id="one"></div><div id="two"></div><button>After</button>');
    await p.addStyleTag({content:readFileSync(resolve(base,"Glint.css"),"utf8")+
      "#one,#two{position:relative;width:620px;height:250px;background:#1b414f}"});
    const module=readFileSync(resolve(base,"Glint.mjs"),"utf8");
    assert(!module.includes("data:image/jpeg"));
    await p.evaluate(async url=>{
      const {mountGlint}=await import(url);
      const model={title:"Sound",fields:[{id:"source",label:"Source",kind:"radio",choices:[
        {label:"Mic"},{label:"System",disabled:true},{label:"Line"}]},
        {id:"input",label:"Gain",kind:"slider",min:-8,max:8,steps:16}]};
      window.events=[];
      window.first=mountGlint(document.getElementById("one"),{model,onChange:e=>events.push(e)});
      window.second=mountGlint(document.getElementById("two"),{model});
    },"data:text/javascript;base64,"+Buffer.from(module).toString("base64"));
    await p.waitForFunction(()=>first.state&&second.state);
    assert(await p.evaluate(()=>first.state.finish.plate.opaque));
    const tab=()=>p.keyboard.press("Tab");
    await p.locator("button").first().focus();await tab();
    assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"source:0");
    await p.keyboard.press("ArrowRight");await tick(p);
    assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"source:2");
    assert(await p.locator("#two input").first().isChecked());
    assert.equal(await p.locator("#one input").nth(1).isDisabled(),true);
    await tab();await p.keyboard.press("ArrowUp");await tick(p);
    assert.equal(await p.locator("#one [data-id=input]").inputValue(),"1");
    await tab();await tab();await tab();
    assert.equal(await p.evaluate(()=>document.activeElement.textContent),"After");
    assert.deepEqual(await p.evaluate(()=>events.map(x=>[x.action,x.number])),[["source",2],["input",1]]);
    await p.evaluate(()=>{first.enable("input",false);first.set("input",-3)});await tick(p);
    assert(await p.locator("#one [data-id=input]").isDisabled());
    assert.equal(await p.locator("#one [data-id=input]").inputValue(),"-3");
    assert.equal(await p.evaluate(()=>events.length),2);
    await p.evaluate(()=>first.replace({fields:[{kind:"checkbox",id:"input",label:"Play"}]}));await tick(p);
    await p.getByRole("checkbox",{name:"Play"}).click();await tick(p);
    assert(await p.getByRole("checkbox",{name:"Play"}).isChecked());
    assert.equal(await p.locator("#two [data-id=input]").inputValue(),"0");
    await p.evaluate(()=>{
      first.replace({fields:[{kind:"radio",id:"children",label:"Stars",choices:[1,2,3,4,5].map(n=>({label:String(n)}))}]});
      document.getElementById("one").style.width="240px";
    });await tick(p);
    await p.getByRole("radio",{name:"5",exact:true}).click();await tick(p);
    assert.equal(await p.evaluate(()=>events.at(-1).number),4);
    assert.equal(await p.evaluate(()=>events.at(-1).action),"children");
    await p.evaluate(()=>{first.close();first.close();second.close()});
    assert.equal(await p.locator(".glint").count(),0);
    console.log("Embedded controls passed isolation, tab order, replacement, callback and teardown tests");
  }finally{await p.close()}
}

async function pixels(p,points){
  const png=await p.screenshot();
  return p.evaluate(async ({data,points})=>{
    const bitmap=await createImageBitmap(await (await fetch("data:image/png;base64,"+data)).blob());
    const canvas=document.createElement("canvas");canvas.width=bitmap.width;canvas.height=bitmap.height;
    const ctx=canvas.getContext("2d");ctx.drawImage(bitmap,0,0);bitmap.close();
    return points.map(([x,y])=>[...ctx.getImageData(Math.floor(x),Math.floor(y),1,1).data].slice(0,3));
  },{data:png.toString("base64"),points});
}

async function optics(p){
  // White is the worst backdrop for white ink. Read the glass without
  // shadows or text and retain the fills that the check mark sits on.
  await p.evaluate(()=>{
    const c=document.createElement("canvas");c.width=c.height=256;
    const g=c.getContext("2d");g.fillStyle="white";g.fillRect(0,0,256,256);
    window.white=c.toDataURL();app.update({image:white});
    document.querySelector(".glint-ink").style.visibility="hidden";
  });
  await p.waitForFunction(()=>document.querySelector(".glint-photo").src===white);
  await tick(p);
  const marks=await p.evaluate(()=>app.state.frame.ink.filter(t=>["text","icon"].includes(t.kind)&&t.color===0xffffff&&t.alpha>.9));
  const pts=marks.flatMap(t=>{
    const {x,y,w,h}=t.box;
    const cx=t.align==="left"?x+Math.min(14,w/2):t.align==="right"?x+w-Math.min(14,w/2):x+w/2;
    return [-.32,0,.32].map(d=>[cx,y+h/2+d*t.size]);
  });
  const colors=await pixels(p,pts);
  assert(marks.length>=14);
  let least=100;
  for(const [index,rgb] of colors.entries()){
    const y=rgb.map(v=>v/255).map(v=>v<=.04045?v/12.92:((v+.055)/1.055)**2.4)
      .reduce((v,x,i)=>v+x*[.2126,.7152,.0722][i],0);
    const contrast=1.05/(.05+y);
    assert(contrast>=4.5,marks[Math.floor(index/3)].text+" contrast "+contrast.toFixed(2));
    least=Math.min(least,contrast);
  }
  // Compare the same column with refraction on/off. The analytic
  // seven-point rail must visibly widen underneath the curved lens.
  const l=await p.evaluate(()=>app.state.frame.lenses.find(l=>l.id==="color"));
  const x=l.box.x+l.box.w/2+l.center-6,y=l.box.y+l.box.h/2;
  const scan=Array.from({length:17},(_,i)=>[x,y+i-8]);
  const height=async()=> (await pixels(p,scan)).filter(([r,g,b])=>r-b>55&&r-g>20).length;
  const curved=await height();
  await p.evaluate(()=>app.configure({refraction:0}));await tick(p);
  const flat=await height();
  assert(curved>flat,"Expected a wider magnified rail, got "+curved+" vs "+flat);
  console.log(marks.length,"white label samples ≥",least.toFixed(2),"and rail magnified from",flat,"to",curved,"px");
}

async function verify(browser,renderer,name){
  const p=await browser.newPage({offline:true,viewport:{width:960,height:630},deviceScaleFactor:1,hasTouch:true});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(!/^(data|file|blob):/.test(r.url()))errors.push(r.url())});
  p.setDefaultTimeout(7500);
  const node=id=>p.locator('.glint [data-id="'+id+'"]');
  const frame=()=>p.evaluate(()=>app.state.frame);
  const settled=async()=>{
    await tick(p);await p.waitForFunction(()=>!app.state.frame.moving);
    return frame();
  };
  const click=async id=>{await node(id).click();return settled()};
  const key=async code=>{await p.keyboard.press(code);return settled()};
  const drag=async(id,offset)=>{
    const l=(await frame()).lenses.find(l=>l.id===id);
    const x=l.box.x+l.box.w/2+l.center,y=l.box.y+l.box.h/2;
    await p.mouse.move(x,y);await p.mouse.down();await p.mouse.move(x+offset,y,{steps:4});await tick(p);
    assert.equal((await frame()).pressed,id);
  };
  try{
    await p.addInitScript(()=>Object.defineProperty(navigator,"clipboard",{value:{writeText:async t=>window.copied=t}}));
    await p.goto(file(name)+"?renderer="+renderer.toLowerCase());
    await p.waitForFunction(r=>typeof app!=="undefined"&&app.state&&!app.state.finish.plate.opaque&&app.root.dataset.renderer===r,renderer);
    await settled();
    assert.equal(await p.getByRole("switch",{name:"Enhance"}).isChecked(),true);
    assert.equal(await p.getByRole("slider").count(),2);
    assert.equal(await p.getByRole("radio").count(),3);
    assert.equal(await p.getByRole("checkbox").count(),2);
    assert.equal(await node("compare").getAttribute("aria-pressed"),"false");
    const compare=await click("compare");
    assert.equal(await node("compare").getAttribute("aria-pressed"),"true");
    assert.equal(compare.revision,1);
    assert.deepEqual(await p.evaluate(()=>app.state.grade),{saturation:1,gain:1,offset:0,warmth:0});
    await click("compare");
    await drag("enhance",-23);
    await p.mouse.up();await settled();assert(!await node("enhance").isChecked());
    await click("enhance");assert(await node("enhance").isChecked());
    await click("tone:2");assert(await node("tone:2").isChecked());
    await key("ArrowRight");assert(await node("tone:0").isChecked());
    await key("ArrowRight");assert(await node("tone:1").isChecked());
    await drag("color",-77);
    assert(+await node("color").inputValue()<55);
    await key("Escape");await p.mouse.up();await settled();
    assert.equal(await node("color").getAttribute("aria-valuetext"),"62%");
    await drag("light",65);await p.mouse.up();await settled();
    assert.equal(await node("light").getAttribute("aria-valuetext"),"+0.5");
    await key("Home");assert.equal(await node("light").inputValue(),"-2");
    await key("End");assert.equal(await node("light").inputValue(),"2");
    await key("ArrowLeft");assert.equal(await node("light").inputValue(),"1.5");
    await click("fade");assert(!await node("fade").isChecked());
    await click("mono");assert(await node("color").isDisabled());
    const [gray]=await pixels(p,[[175,177]]);
    assert(Math.max(...gray)-Math.min(...gray)<=2,"Mono did not reach the photo "+gray);
    await key("Space");assert(!await node("mono").isChecked());
    await click("undo");assert.equal(await node("color").inputValue(),"50");
    await click("style");await p.waitForSelector("#glass:modal");
    await p.locator("#thumb").fill("28");await p.waitForFunction(()=>app.state.finish.style.thumb===28);
    await p.locator("#copy").click();await p.waitForFunction(()=>window.copied?.includes("thumb: 28.000"));
    await settled();assert.equal(await p.evaluate(()=>document.activeElement.dataset.id),"style");
    await click("style");await p.locator("#reset").click();
    await p.waitForFunction(()=>app.state.finish.style.thumb===25);
    await p.locator("#done").click();await settled();
    await p.setViewportSize({width:390,height:770});
    await p.waitForFunction(()=>app.state.file==="Drift"&&document.querySelector(".glint-photo").src===photos.Drift);
    await node("fade").tap();await settled();assert(await node("fade").isChecked());
    await p.emulateMedia({reducedMotion:"reduce",contrast:"more"});await tick(p);
    await p.waitForFunction(()=>app.state.finish.plate.opaque);
    await node("enhance").tap();await tick(p);
    assert(!(await frame()).moving);
    await p.evaluate(()=>app.update({scale:1.6,rtl:true}));await tick(p);
    await node("light").focus();await key("ArrowRight");
    assert.equal(await node("light").inputValue(),"-0.5");
    await p.setViewportSize({width:840,height:470});
    await p.evaluate(()=>app.update({rtl:false,scale:1.3,hinge:{x:414,y:0,w:12,h:470}}));
    await p.waitForFunction(()=>app.state.frame.layout.body.x>=426);
    await p.setViewportSize({width:374,height:574});
    await p.evaluate(()=>app.update({scale:1.55,hinge:{x:0,y:235,w:374,h:12}}));await tick(p);
    const folded=await frame();assert(folded.layout.body.y>=247&&folded.layout.pages>1);
    assert.equal((await click(":next")).layout.page,1);
    assert.equal((await click(":back")).layout.page,0);
    if(name==="Controls.html"){
      await p.emulateMedia({reducedMotion:"no-preference",contrast:"no-preference"});
      await p.setViewportSize({width:960,height:630});
      await p.evaluate(()=>app.update({hinge:{},scale:1}));
      await p.waitForFunction(()=>app.state.file==="Nettle"&&!app.state.finish.plate.opaque);
      await click("undo");await optics(p);
    }
    assert.deepEqual(errors,[]);
    console.log(name,renderer,"passed controls, keyboard, touch, image edits, style, accessibility and posture changes");
  }catch(e){
    console.error(name,renderer,errors,await p.evaluate(()=>[document.activeElement?.dataset.id,
      document.querySelector(".glint")?.dataset.renderer]));throw e;
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    await hosts(browser);
    for(const renderer of ["WebGPU","Canvas"])for(const name of ["Controls.html","Inline.html"]){
      await verify(browser,renderer,name);
    }
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
