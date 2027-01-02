const assert=require("node:assert/strict");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {mkdirSync,readFileSync}=require("node:fs");
const {chromium}=require("playwright");
const {PNG}=require("pngjs");
const out=resolve(__dirname,"../../../build/glass-toast");
const folder=resolve(__dirname,"../captures");
mkdirSync(folder,{recursive:true});
const settle=p=>p.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));

const linear=c=>(c/=255)<=.04045?c/12.92:((c+.055)/1.055)**2.4;
const light=p=>.2126*linear(p[0])+.7152*linear(p[1])+.0722*linear(p[2]);
const ratio=(a,b)=>(Math.max(light(a),light(b))+.05)/(Math.min(light(a),light(b))+.05);
// Every line of text against the real pixels behind it, and each button against its own face.
async function legible(p,name){
  const words=await p.evaluate(()=>[...document.querySelectorAll(".toast[data-ready] :is(.label .current,small,time,.action span),.clear-all")]
    .filter(el=>el.offsetWidth&&el.textContent&&getComputedStyle(el).opacity>0).map(el=>{
      const range=document.createRange();range.selectNodeContents(el);
      const r=range.getBoundingClientRect(),b=el.getBoundingClientRect(),right=Math.min(r.right,b.right);
      return {text:el.textContent,ink:getComputedStyle(el).color.match(/\d+/g).slice(0,3).map(Number),x:r.x,y:r.y,w:right-r.x,h:r.height};
    }));
  const hide=await p.addStyleTag({content:".toast,.clear-all{color:transparent!important;text-shadow:none!important}.toast :is(.label,.action,span,small,time){color:transparent!important;text-shadow:none!important}"});
  await settle(p);
  const bare=PNG.sync.read(await p.screenshot());
  await hide.evaluate(el=>el.remove());await settle(p);
  let low=99,which="";
  for(const {text,ink,x,y,w,h} of words)for(let j=1;j<h-1;j+=2)for(let i=0;i<w;i+=2){
    const k=(Math.round(y+j)*bare.width+Math.round(x+i))*4,n=ratio(ink,bare.data.subarray(k,k+3));
    if(n<low){low=n;which=text}
  }
  if(process.env.PROBE)console.log(name,words.length,"texts",low.toFixed(2),which);
  else assert(words.length&&low>=4.5,name+" "+which+" "+low);
}
async function capture(browser,backend,scheme){
  const p=await browser.newPage({offline:true,viewport:{width:880,height:550},colorScheme:scheme,reducedMotion:"reduce"});
  const errors=[];
  p.on("pageerror",e=>errors.push(e.message));
  p.setDefaultTimeout(8000);
  const shot=name=>p.screenshot({path:resolve(folder,[backend,scheme,name].join("-")+".png")});
  await p.goto(pathToFileURL(resolve(out,"Toast.html")).href+(backend==="canvas"?"?canvas":""));
  await p.waitForSelector(backend==="canvas"?".toast[data-ready]":"[data-gpu] .toast[data-ready]");
  await p.evaluate(()=>play(0,true));
  let reference,regular,previous;
  for(const [i,name] of ["ultra-clear","regular","fully-tinted"].entries()){
    await p.evaluate(i=>{
      Object.assign(style,center.preset(i));
      if(i!==1)style.tint=i/2;
      sync();root.style.visibility="hidden";
    },i);
    await settle(p);
    const host=PNG.sync.read(await p.screenshot());
    reference??=host.data;
    assert(reference.equals(host.data),"opaque host changed");
    await p.evaluate(()=>root.style.visibility="visible");
    await settle(p);
    const {data,width,height}=PNG.sync.read(await shot(name));
    await legible(p,[backend,scheme,name].join(" "));
    const box=await p.locator(".toast[data-ready]").boundingBox();
    for(let y=0;y<height;y++)for(let x=0;x<width;x++){
      if(x>=box.x-48&&x<box.x+box.width+48&&y>=box.y-48&&y<box.y+box.height+48)continue;
      const k=(y*width+x)*4;
      assert.equal(data.readUInt32LE(k),reference.readUInt32LE(k));
    }
    if(previous)assert(!previous.equals(data));
    previous=data;
    if(i===1)regular=data.subarray((width*60+width-300)*4,(width*60+width-100)*4);
  }
  await p.evaluate(()=>{Object.assign(style,center.preset(1));sync();play(3,true)});
  await p.waitForFunction(()=>control.frame.count===3);
  await shot("stack");
  await p.keyboard.press("ArrowDown");
  await p.waitForSelector(".clear-all:visible");
  await shot("expanded");
  for(const i of [0,2,1]){
    await p.evaluate(i=>{Object.assign(style,center.preset(i));if(i!==1)style.tint=i/2;sync()},i);
    await settle(p);await legible(p,[backend,scheme,"stack",i].join(" "));
  }
  await p.keyboard.press("ArrowDown");
  await settle(p);
  assert(await p.locator(".dismiss:focus").count());
  await p.keyboard.press("Escape");
  await p.waitForFunction(()=>control.frame.count===2);
  await p.keyboard.press("ArrowDown");
  await p.locator(".clear-all").click();
  await p.waitForFunction(()=>control.frame.count===0);
  await p.mouse.move(0,0);
  await p.evaluate(()=>play(1,true));
  await p.waitForFunction(()=>control.frame.cards[0]?.fraction>.31);
  await legible(p,[backend,scheme,"progress"].join(" "));
  await shot("progress");
  await p.getByRole("button",{name:"Cancel",exact:true}).click();
  await p.waitForFunction(()=>control.frame.count===0);
  await p.locator("#photos").focus();await p.keyboard.press("Shift+Tab");await p.keyboard.press("Tab");
  assert(await p.locator("#tip").isVisible());
  await shot("name");
  await p.evaluate(()=>{document.documentElement.dir="rtl";play(0,true)});
  await settle(p);
  assert((await p.locator(".toast").boundingBox()).x<40);
  assert.deepEqual(errors,[]);
  await p.close();
  console.log(backend,scheme,"opaque pixels identical, stack, keys, progress, RTL passed");
  return regular;
}
async function embed(browser){
  const p=await browser.newPage({offline:true,reducedMotion:"reduce"});
  await p.setContent('<main style="position:relative;width:420px;height:520px"><img style="width:100%;height:100%;object-fit:cover"></main>');
  await p.addStyleTag({path:resolve(out,"Beacon.css")});
  const data=file=>readFileSync(file).toString("base64");
  await p.evaluate(async([js,photo])=>{
    const {mountBeacon}=await import("data:text/javascript;base64,"+js);
    const image=document.querySelector("img");
    image.src="data:image/jpeg;base64,"+photo;
    window.api=await mountBeacon(document.querySelector("main"),image,{canvas:true});
    api.show({id:7,title:"Exporting",kind:1,total_mb:64,fraction:0,action:"Cancel"});
    api.progress(7,.5);
  },[data(resolve(out,"Beacon.mjs")),data(resolve(__dirname,"../../composer/Headlands.jpg"))]);
  await p.waitForSelector("progress:visible",{timeout:3000});
  assert.equal(await p.locator("small").textContent(),"50% · 32 of 64 MB");
  await p.evaluate(()=>api.close());
  assert.equal(await p.locator(".beacon-host").count(),0);
  await p.close();
}
(async()=>{
  const browser=await chromium.launch({headless:true,channel:"chrome"});
  try{
    await embed(browser);
    const only=process.argv[2]?.toLowerCase();
    await Promise.all(["webgpu","canvas"].filter(b=>!only||b===only).map(async backend=>{
      const [light,dark]=await Promise.all([capture(browser,backend,"light"),capture(browser,backend,"dark")]);
      assert(!light.equals(dark),"Regular must adapt to the appearance");
    }));
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
