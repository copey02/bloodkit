const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {readFileSync,mkdirSync}=require("node:fs");
const {pathToFileURL}=require("node:url");
const out=resolve(__dirname,"../../../build/glass-context-menu");
const dir=resolve(__dirname,"../captures");
const file=pathToFileURL(resolve(out,"ContextMenu.html")).href;
const tick=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
mkdirSync(dir,{recursive:true});

const linear=c=>(c/=255)<=.04045?c/12.92:((c+.055)/1.055)**2.4;
const light=p=>.2126*linear(p[0])+.7152*linear(p[1])+.0722*linear(p[2]);
const ratio=(a,b)=>(Math.max(light(a),light(b))+.05)/(Math.min(light(a),light(b))+.05);
// Every line of text against the real pixels behind it. Disabled actions are exempt.
async function legible(p,name){
  const words=await p.evaluate(()=>[...document.querySelectorAll(".menu:not([hidden]) :is(button:not([aria-disabled=true])>:is(span,kbd),.section),#status")]
    .filter(el=>el.offsetWidth&&el.textContent&&getComputedStyle(el).visibility==="visible").map(el=>{
      const range=document.createRange();range.selectNodeContents(el);
      const r=range.getBoundingClientRect(),b=el.getBoundingClientRect(),right=Math.min(r.right,b.right);
      const ink=getComputedStyle(el).color.match(/[\d.]+/g).map(Number);
      return {text:el.textContent,ink,x:r.x,y:r.y,w:right-r.x,h:r.height};
    }));
  const hide=await p.addStyleTag({content:".menu :is(span,kbd,.section),#status{-webkit-text-fill-color:transparent!important;text-shadow:none!important}"});
  await tick(p);
  const bare=PNG.sync.read(await p.screenshot());
  await hide.evaluate(el=>el.remove());await tick(p);
  let low=99,which="";
  for(const {text,ink,x,y,w,h} of words)for(let j=2;j<h-2;j+=2)for(let i=0;i<w;i+=2){
    const k=(Math.round(y+j)*bare.width+Math.round(x+i))*4,under=[...bare.data.subarray(k,k+3)],a=ink[3]??1;
    const n=ratio(under.map((c,i)=>c+(ink[i]-c)*a),under);
    if(n<low){low=n;which=text}
  }
  if(process.env.PROBE)console.log(name,words.length,"texts",low.toFixed(2),which);
  else assert(words.length>8&&low>=4.5,name+" "+which+" "+low);
}

async function embed(browser,renderer){
  const p=await browser.newPage({offline:true,reducedMotion:"reduce"});
  try{
    const photo=readFileSync(resolve(__dirname,"../../composer/Headlands.jpg")).toString("base64");
    await p.setContent('<button id="pull">Actions</button><div id="host" style="position:relative;width:840px;height:550px"><img style="width:100%;height:100%;object-fit:cover" src="data:image/jpeg;base64,'+photo+'"></div>');
    await p.addStyleTag({path:resolve(out,"Loom.css")});
    const src=readFileSync(resolve(out,"Loom.mjs"),"utf8");
    assert(!src.includes(photo));
    await p.evaluate(async ([url,renderer])=>{
      const {mountLoom}=await import(url);
      const pages=[{id:"actions",heading:"Actions",items:[
        {id:"copy",label:"Copy",symbol:"doc.on.doc",quick:1,keys:"⌘C"},
        {id:"save",label:"Save As…",keys:"⇧⌘S"}]}];
      window.loom=await mountLoom(host,pull,host.querySelector("img"),pages,
        {renderer,onCommand:e=>window.command=e.id});
    },["data:text/javascript;base64,"+Buffer.from(src).toString("base64"),renderer]);
    await p.click("#pull");await tick(p);
    await p.locator('[data-quick="copy"]').click();await tick(p);
    assert.equal(await p.evaluate(()=>window.command),"copy");
    await p.evaluate(()=>loom.open(500,100));await tick(p);
    await p.keyboard.type("sa");await p.keyboard.press("Enter");await tick(p);
    assert.equal(await p.evaluate(()=>window.command),"save");
    await p.evaluate(()=>loom.close());
    assert.equal(await p.locator(".loom-stage").count(),0);
    console.log(renderer,"standalone embed, quick Copy, type-ahead and teardown passed");
  }finally{await p.close()}
}

async function capture(browser,renderer,scheme){
  const p=await browser.newPage({offline:true,colorScheme:scheme,reducedMotion:"reduce",viewport:{width:1000,height:660}});
  p.setDefaultTimeout(9000);
  try{
    await p.goto(file+(renderer==="canvas"?"?canvas":""));
    await p.waitForSelector(renderer==="canvas"?"#stage canvas:visible":"[data-gpu] #stage canvas:visible");
    const prefix=resolve(dir,renderer+"-"+scheme+"-");
    let original,base;
    for(const [name,material,tint,blur] of [["ultra",0,0,1.5],["regular",1,.2,9],["tinted",2,1,4]]){
      await p.evaluate(o=>{Object.assign(style,o);sync()}, {material,tint,blur});
      await tick(p);
      const b=await p.locator("#photoMenu").boundingBox();
      const shot=PNG.sync.read(await p.screenshot({path:prefix+name+".png"}));
      await legible(p,[renderer,scheme,name].join(" "));
      const hide=await p.addStyleTag({content:"#stage{visibility:hidden!important}"});
      const host=PNG.sync.read(await p.screenshot()).data;
      await hide.evaluate(el=>el.remove());
      original??=host;
      assert(host.equals(original),"host changed across tint settings");
      for(let y=0;y<shot.height;y++)for(let x=0;x<shot.width;x++){
        if(x>b.x-48&&x<b.x+b.width+48&&y>b.y-48&&y<b.y+b.height+48)continue;
        const i=(y*shot.width+x)*4;
        assert.equal(shot.data.readUInt32LE(i),host.readUInt32LE(i),"external pixel changed");
      }
      if(base)assert(!base.equals(shot.data));
      base=shot.data;
    }
    await p.evaluate(()=>{Object.assign(style,{material:1,tint:.2,blur:9});sync();present(1)});
    await p.waitForSelector("#childMenu:visible");await tick(p);
    assert.equal(await p.locator("[data-quick]").count(),4);
    await p.screenshot({path:prefix+"submenu.png"});
    for(const [name,material,tint,blur] of [["ultra",0,0,1.5],["tinted",2,1,4],["regular",1,.2,9]]){
      await p.evaluate(o=>{Object.assign(style,o);sync()},{material,tint,blur});await tick(p);
      await legible(p,[renderer,scheme,"submenu",name].join(" "));
    }
    await p.keyboard.press("Escape");await tick(p);
    await p.locator('[data-quick="favorite"]').click();await tick(p);
    assert(await p.evaluate(()=>photo.favorite));
    await p.locator("#dark").focus();await p.keyboard.press("Shift+Tab");await p.keyboard.press("Tab");
    assert(await p.locator("#tip").isVisible());await p.waitForTimeout(250);
    await p.screenshot({path:prefix+"name.png"});
    console.log(renderer,scheme,"host pixels unchanged, quick action and submenu passed");
  }finally{await p.close()}
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try{
    const only=process.argv[2]?.toLowerCase();
    await Promise.all(["canvas","webgpu"].filter(r=>!only||r===only).flatMap(renderer=>
      [embed(browser,renderer),capture(browser,renderer,"light"),capture(browser,renderer,"dark")]));
  }finally{await browser.close()}
})().catch(e=>{console.error(String(e).slice(0,900));process.exitCode=1});
