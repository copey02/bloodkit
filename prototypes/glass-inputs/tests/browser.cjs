// Offline integration tests for the importable module and both single-file demos.
const {chromium}=require("playwright");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const assert=require("node:assert/strict");
const base=resolve(__dirname,"../../../build/glass-inputs");
const file=name=>pathToFileURL(resolve(base,name)).href;
const tick=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));

async function pixels(p,points){
  const png=await p.screenshot();
  return p.evaluate(async ({data,points})=>{
    const bitmap=await createImageBitmap(await (await fetch("data:image/png;base64,"+data)).blob());
    const canvas=document.createElement("canvas");canvas.width=bitmap.width;canvas.height=bitmap.height;
    const ctx=canvas.getContext("2d");ctx.drawImage(bitmap,0,0);bitmap.close();
    return points.map(([x,y])=>[...ctx.getImageData(Math.floor(x),Math.floor(y),1,1).data].slice(0,3));
  },{data:png.toString("base64"),points});
}

async function hosts(browser){
  const p=await browser.newPage({offline:true,viewport:{width:900,height:640}});
  const errors=[];
  p.setDefaultTimeout(8000);
  p.on("pageerror",e=>errors.push(e.message));
  try{
    await p.goto(file("Quill.css"));
    await p.setContent('<button>Before</button><div id="one"></div><div id="two"></div><button>After</button>');
    await p.addStyleTag({content:readFileSync(resolve(base,"Quill.css"),"utf8")+
      "#one,#two{position:relative;width:420px;height:152px;background:#16302f}"});
    const code=readFileSync(resolve(base,"Quill.mjs"),"utf8");
    assert(!code.includes("data:image/jpeg"));
    await p.evaluate(async url=>{
      const {mountQuill}=await import(url);
      window.log=[];
      window.oneApp=mountQuill(document.getElementById("one"),{model:{label:"Artist",required:true},
        onChange:c=>log.push(c.action)});
      window.twoApp=mountQuill(document.getElementById("two"),{renderer:"canvas",
        model:{kind:"tokens",label:"Birds",tags:["Grey heron"],capacity:3}});
    },"data:text/javascript;base64,"+Buffer.from(code).toString("base64"));
    const field=p.getByRole("textbox",{name:"Artist"}),tags=p.getByRole("textbox",{name:"Birds"});
    await field.focus();await p.keyboard.press("Tab");await tick(p);
    assert.equal(await field.getAttribute("aria-invalid"),"true");
    assert.equal(await p.evaluate(()=>document.activeElement.getAttribute("aria-label")),"Birds");
    await paste(tags,"A;B\nC");
    assert.equal(await tags.getAttribute("aria-invalid"),"true");
    assert.equal(await tags.inputValue(),"A;B,C");
    await tags.blur();await tick(p);
    assert.equal(await tags.getAttribute("aria-invalid"),"true","Do not clear the failed batch on blur");
    await tags.fill("");await paste(tags,"Egret\nSwan, Egret");
    assert.deepEqual(await p.evaluate(()=>twoApp.state.model.tags),["Grey heron","Egret","Swan"]);
    await field.fill("Kingfisher");
    assert.equal(await field.getAttribute("aria-invalid"),"false");
    await field.evaluate(el=>el.setSelectionRange(1,5));
    await p.evaluate(()=>oneApp.configure({blur:8,accent:0xff4040}));await tick(p);
    assert.deepEqual(await field.evaluate(el=>[el.selectionStart,el.selectionEnd]),[1,5]);
    await p.keyboard.press("Enter");
    assert(await p.evaluate(()=>log.includes("submit")));
    await p.evaluate(()=>oneApp.update({kind:"search",label:"Find"}));await tick(p);
    await p.getByRole("button",{name:"Find"}).click();
    assert.equal(await p.evaluate(()=>document.activeElement.type),"search");
    await p.keyboard.type("Lake");await p.keyboard.press("Escape");await tick(p);
    assert.equal(await p.evaluate(()=>document.activeElement.getAttribute("aria-label")),"Find");
    await p.evaluate(()=>oneApp.update({kind:"area",label:"Notes",value:"a\nb"}));await tick(p);
    assert.equal(await p.getByRole("textbox",{name:"Notes"}).inputValue(),"a\nb");
    assert.deepEqual(await p.evaluate(()=>twoApp.state.model.tags),["Grey heron","Egret","Swan"]);
    await p.evaluate(()=>{oneApp.close();oneApp.close();twoApp.close()});
    assert.equal(await p.locator(".quill").count(),0);
    assert.deepEqual(errors,[]);
    console.log("Independent editors, input replacement, focus, validation, paste and teardown passed");
  }finally{await p.close()}
}

async function paste(input,text){
  await input.evaluate((el,value)=>{
    const clipboardData=new DataTransfer();
    clipboardData.setData("text/plain",value);
    el.dispatchEvent(new ClipboardEvent("paste",{bubbles:true,cancelable:true,clipboardData}));
  },text);
}

const samples=new Map();
async function optics(p,renderer){
  await p.evaluate(()=>{
    const tile=document.createElement("canvas");
    tile.width=920;tile.height=620;
    const g=tile.getContext("2d");
    g.fillStyle="#fff";g.fillRect(0,0,920,620);window.white=tile.toDataURL();
    g.fillStyle="#17253b";
    for(let x=0;x<920;x+=16)g.fillRect(x,0,8,620);
    window.stripes=tile.toDataURL();
    app.root.querySelector(".quill-ink").style.visibility="hidden";
    app.root.querySelector(".quill-inputs").style.visibility="hidden";
    app.viewport({image:stripes,rtl:false,scale:1,reduced:true,opaque:false,hinge:{}});
    app.configure({refraction:0});
  });
  await p.waitForFunction(()=>app.root.querySelector(".quill-photo").src===stripes&&!app.state.finish.plate.opaque);
  await tick(p);
  const b=await p.evaluate(()=>app.state.frame.lenses.find(l=>l.id==="title").box);
  const edge=Array.from({length:50},(_,i)=>[b.x+42+i*5.6,b.y+1]);
  const grid=Array.from({length:180},(_,i)=>[b.x+1+i%7,b.y+20+Math.floor(i/7)]);
  const still=await pixels(p,grid);
  await p.evaluate(()=>app.configure({refraction:1}));await tick(p);
  const bent=await pixels(p,grid);
  const changed=bent.filter((sample,i)=>Math.abs(sample[0]-still[i][0])>10).length;
  assert(changed>5,"Backdrop stayed fixed at the field edge");
  await p.evaluate(()=>app.viewport({image:white}));
  await p.waitForFunction(()=>app.root.querySelector(".quill-photo").src===white);
  await tick(p);
  const middle=await pixels(p,[[b.x+112,b.y+34]]);
  assert(Math.max(...middle[0])<130,"White background obscures the type");
  const idle=await pixels(p,edge);
  await p.evaluate(()=>app.send("focus","title"));await tick(p);
  const focused=await pixels(p,edge);
  assert(focused.some((rgb,i)=>rgb[1]-rgb[0]>idle[i][1]-idle[i][0]+45),"No colored focus rim");
  samples.set(renderer,[...middle,...idle,...focused].flat());
}

async function verify(browser,renderer,name){
  const p=await browser.newPage({offline:true,hasTouch:true,viewport:{width:920,height:620}});
  const errors=[];
  const el=id=>p.locator('[data-id="'+id+'"]');
  const focus=()=>p.evaluate(()=>document.activeElement?.dataset.id);
  const frame=()=>p.evaluate(()=>app.state.frame);
  const lens=async id=>(await frame()).lenses.find(l=>l.id===id);
  const action=async id=>{await el(id).tap();await tick(p)};
  const key=async k=>{await p.keyboard.press(k);await tick(p)};
  p.on("pageerror",e=>errors.push(e.message));
  p.on("request",r=>{if(!/^(file|data|blob):/.test(r.url()))errors.push(r.url())});
  p.setDefaultTimeout(10000);
  try{
    await p.goto(file(name)+(renderer==="Canvas"?"?renderer=canvas":""));
    await p.waitForFunction(r=>app.state&&!app.state.finish.plate.opaque&&app.root.dataset.renderer===r,renderer);
    await tick(p);
    const settled=()=>p.waitForFunction(()=>!app.state.frame.moving);
    assert.equal(await el("title").inputValue(),"Kingfisher at dawn");
    assert.equal(await p.getByRole("textbox").count(),3);
    await key("Tab");assert.equal(await focus(),"search:open");
    const small=await lens("search");
    await key("Enter");assert.equal(await focus(),"search");
    assert.equal(await p.getByRole("combobox").count(),1);
    await settled();
    assert((await lens("search")).box.w>small.box.w*3);
    await p.keyboard.type("river");await tick(p);
    assert.equal(await p.getByRole("option").count(),2);
    await key("ArrowDown");
    assert.equal(await el("search").getAttribute("aria-activedescendant"),await el("result:1").getAttribute("id"));
    await key("Enter");assert.equal(await el("title").inputValue(),"A flash of blue");
    await settled();assert.equal((await lens("search")).box.w,small.box.w);
    await action("search:open");assert.equal(await focus(),"search");
    await p.keyboard.type("tundra");await tick(p);await settled();
    assert.equal(await p.getByRole("option").count(),0);
    assert.equal(await el("search").getAttribute("aria-activedescendant"),null);
    await action("search:clear");assert.equal(await focus(),"search");assert.equal(await el("search").inputValue(),"");
    await action("search:close");await settled();assert.equal(await focus(),"search:open");
    await action("new");assert.equal(await focus(),"title");
    await key("Tab");assert.equal(await focus(),"note");
    assert.equal(await el("title").getAttribute("aria-invalid"),"true");
    await action("save");assert.equal(await focus(),"title");
    await el("title").fill("Egret on the bank");
    assert.equal(await el("title").getAttribute("aria-invalid"),"false");
    assert.equal(await el("title").getAttribute("enterkeyhint"),"next");
    await key("Enter");assert.equal(await focus(),"note");
    await p.keyboard.type("Two birds");
    await key("Enter");await p.keyboard.type("Sky blue");
    assert.equal(await el("note").inputValue(),"Two birds\nSky blue");
    await key("Tab");assert.equal(await focus(),"tags");
    await p.keyboard.type("Willow,");await tick(p);
    await paste(el("tags"),"Willow;Morning\nReed");
    assert.equal(await el("tags").inputValue(),"");
    await key("Backspace");
    assert.equal(await el("tags:remove:2").getAttribute("aria-pressed"),"true");
    await key("ArrowLeft");
    assert.equal(await el("tags:remove:1").getAttribute("aria-pressed"),"true");
    await key("Backspace");
    assert.equal(await el("tags:remove:1").getAttribute("aria-label"),"Remove Reed");
    await action("tags:remove:1");assert.equal(await focus(),"tags");
    await p.keyboard.type("Sky");
    await key("ArrowLeft");await p.keyboard.type("a");assert.equal(await el("tags").inputValue(),"Skay");
    await el("tags").fill("");
    // Intermediate composition must stay out of the model and must not submit.
    await el("tags").evaluate(el=>{
      el.dispatchEvent(new CompositionEvent("compositionstart",{bubbles:true}));
      el.value="水,";
      el.dispatchEvent(new InputEvent("input",{bubbles:true,isComposing:true}));
      el.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,isComposing:true}));
      app.configure({glow:.6});
    });
    await tick(p);
    assert.equal(await el("tags").inputValue(),"水,");
    assert.equal((await frame()).fields.find(f=>f.id==="tags").text,"");
    await el("tags").evaluate(el=>{
      el.value="水鳥";el.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true,data:el.value}));
    });
    await key("Enter");
    assert.equal(await el("tags:remove:1").getAttribute("aria-label"),"Remove 水鳥");
    await key("Control+Enter");assert.equal(await el("save").getAttribute("aria-label"),"Saved");
    await action("search:open");await el("search").fill("willow egret");await settled();
    assert.equal(await p.getByRole("option").count(),1);
    await action("result:0");assert.equal(await el("note").inputValue(),"Two birds\nSky blue");
    await action("style");assert(await p.getByRole("dialog").isVisible());
    await p.locator("#floating").uncheck();await tick(p);
    assert.match(await p.evaluate(()=>app.state.literal),/floating: false/);
    await p.locator("#reset").click();await tick(p);
    assert(await p.locator("#floating").isChecked());
    await p.locator("#done").click();await tick(p);assert.equal(await focus(),"style");
    await p.emulateMedia({reducedMotion:"reduce",contrast:"more"});
    await p.setViewportSize({width:375,height:698});await tick(p);
    await action("search:open");
    assert.equal((await frame()).moving,false);assert(await p.evaluate(()=>app.state.finish.plate.opaque));
    await key("Escape");assert.equal(await focus(),"search:open");
    await p.evaluate(()=>app.viewport({scale:1.45,rtl:true}));
    await tick(p);await action("tags");await key("ArrowRight");
    assert.equal((await frame()).fields.find(t=>t.id==="tags").selected,1);
    await key("Escape");
    assert.equal(await focus(),"tags");
    await key("Escape");assert.equal(await focus(),undefined);
    if(name==="Inputs.html"){
      await p.setViewportSize({width:852,height:172});await tick(p);
      await action("forward");await action("forward");
      assert.equal(await p.getByRole("textbox").count(),1);
      await p.setViewportSize({width:951,height:669});
      await p.evaluate(()=>app.viewport({scale:1,rtl:false,hinge:{x:469.5,w:12,y:0,h:669}}));await tick(p);
      assert((await frame()).fields.every(f=>f.hit.x>=481));
      await p.setViewportSize({width:920,height:620});
      await p.emulateMedia({contrast:"no-preference",reducedMotion:"no-preference"});
      await optics(p,renderer);
    }
    assert.equal(await p.locator(".quill").getAttribute("data-renderer"),renderer);
    assert.deepEqual(errors,[]);
    console.log(name,renderer,"passed search, form, tokens, IME, accessible keyboard and touch checks");
  }catch(e){
    console.error(name,renderer,errors,await p.evaluate(()=>[document.activeElement?.dataset.id,
      document.querySelector(".quill")?.dataset.renderer]));throw e;
  }finally{await p.close()}
}

(async()=>{
  const browser=await chromium.launch({channel:"chrome",headless:true});
  try{
    await hosts(browser);
    for(const renderer of ["WebGPU","Canvas"])for(const name of ["Inputs.html","Inline.html"])
      await verify(browser,renderer,name);
    const gpu=samples.get("WebGPU"),cpu=samples.get("Canvas");
    const delta=gpu.map((n,i)=>Math.abs(n-cpu[i]));
    const mean=delta.reduce((a,b)=>a+b,0)/delta.length;
    console.log(delta.length,"channel samples, renderer difference",mean.toFixed(2),"mean,",Math.max(...delta),"maximum");
    assert(mean<3&&Math.max(...delta)<=12);
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
