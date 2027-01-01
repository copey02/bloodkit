// Exercise the actual bridge and optimized Wasm, including handle lifetime
// and a response too large for the first shared buffer.
const assert=require("node:assert/strict");
const {readFileSync,writeFileSync}=require("node:fs");
const {resolve}=require("node:path");
const out=resolve(__dirname,"../../../build/command-palette");
const source=readFileSync(resolve(__dirname,"../web/bridge.js"),"utf8");
const engine=Function(source+";return paletteEngine")()(readFileSync(resolve(out,"palette.wasm")));
const p=engine();
const send=(kind,value)=>p.send(kind,{value});
p.view({width:728,height:540});
send("show","nt");
let f=p.frame(0,true);
assert.deepEqual(f.rows.map(r=>r.item.id),["open","night"]);
assert.deepEqual(f.rows[1].runs.filter(r=>r.matched).map(r=>r.text),["N","t"]);
send("key","tab");
assert.equal(send("key","enter").photo.file,"night");
assert.equal(send("key","enter").id,"");
assert.equal(send("shortcut","favorite").message,"Added to favorites");
send("show","");
assert(p.frame().rows.some(r=>r.item.checked && r.item.detail==="Favorite"));
assert.equal(send("pick","favorite").message,"Removed from favorites");
send("show","");
const invalid=[{id:"a",label:"First"},{id:"a",label:"Second"}];
assert.throws(()=>p.set(invalid));
assert.equal(p.frame().count,7);
const label="a".repeat(8100)+"👩‍💻";
const other=engine([{id:"emoji",label},{id:"locked",label:"Lock",disabled:true}]);
other.view({width:375,height:450});
other.send("show",{value:"👩"});
const giant=other.frame(0,true);
assert.equal(giant.rows[0].item.label,label);
assert.deepEqual(giant.rows[0].runs.at(-1),{text:"👩‍💻",matched:true});
assert.equal(other.send("key",{value:"enter"}).id,"emoji");
assert.equal(other.send("key",{value:"enter"}).id,"");
assert(p.frame().opened);
other.close();other.close();
assert.throws(()=>other.frame());
p.configure({material:1,refraction:.86,liquid:.425,tint:.2,blur:7.5,width:483,row:53,radius:21,icons:false});
writeFileSync(resolve(out,"copied-style.txt"),p.literal());
assert.equal(p.glass(.8,false,true).uniforms[7],1);
p.configure();
assert.equal(p.glass(.5,false,false).uniforms[3],0);
assert.equal(p.glass(.93,false,false).uniforms[3],1);

let layouts=0,hits=0;
const sizes=[180,240,320,374,390,430,736,840,1152];
const heights=[0,42,82,100,115,138,162,207,270,319,425,518,540,690,848];
for(const width of sizes) for(const height of heights) for(const scale of [1,1.15,1.4,2.6]) {
  const folds=[{}, {x:width/2-6,y:0,w:12,h:height}, {x:0,y:height/2-6,w:width,h:12}];
  for(const hinge of folds) for(const row of [29,44,64]) {
    p.view({width,height,scale,hinge,touch:true});
    p.configure({width:650,row,radius:44});
    send("show","");
    for(const key of ["home","tab","end","up","down","backtab"]) {
      send("key",key);
      const f=p.frame(0,true),b=f.body;
      layouts++;
      assert(b.x>=0 && b.y>=0 && b.w>=0 && b.h>=0);
      assert(b.x+b.w<=width+.01 && b.y+b.h<=height+.01);
      if(hinge.x && height>=12) assert(b.x+b.w<=hinge.x+.01);
      if(hinge.y && height>12) assert(b.y+b.h<=hinge.y+.01);
      if(!b.h) continue;
      assert(f.header>=44 && f.row>=44 && b.w>=96);
      assert(f.radius*2<=Math.min(b.w,b.h)+.01);
      let last=f.header;
      for(const r of f.rows){
        assert(r.y>=last+r.heading-.01);
        last=r.y+f.row;
        assert(last<=b.h-f.footer+.01);
        hits++;
      }
      if(f.rows.length) {
        const choice=f.rows.find(r=>r.index===f.active);
        assert(choice && choice.y===f.pill,JSON.stringify({width,height,row,scale,key,hinge,f}));
      }
    }
  }
}
p.close();
const entries=Array.from({length:5000},(_,i)=>({id:String(i),group:"Files",label:"Sunrise "+i+".jpg"}));
const large=engine(entries);
large.view({width:420,height:350});
large.send("show");
large.send("key",{value:"end"});
assert.equal(large.frame(0,true).rows.at(-1).item.id,"4999");
large.send("query",{value:"sun 4137"});
assert.equal(large.frame(0,true).rows[0].item.id,"4137");
large.close();
console.log("Passed "+layouts+" layouts and "+hits+" row targets, independent mounts and a 5,000-item catalog.");
