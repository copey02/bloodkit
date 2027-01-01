const assert=require("node:assert/strict");
const fs=require("node:fs"),path=require("node:path"),vm=require("node:vm");
const base=path.resolve(__dirname,".."), out=path.resolve(base,"../../build/date-picker");
const wasm=fs.readFileSync(path.join(out,"calendar.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)),[]);
vm.runInThisContext(fs.readFileSync(path.join(base,"web/bridge.js"),"utf8"));
const make=pickerEngine(wasm);
const today=Date.UTC(2024,1,29)/86400000;
const p=make(today),range=make(today,true);
const v={width:410,height:640,reduced:true};
assert(!p.value(today,today+1) && !p.value(NaN) && !p.value(2**32+1));
assert(p.value(today) && p.act("open"));
assert(range.act("open"));
assert.throws(()=>p.act("random"),TypeError);
assert.throws(()=>p.input("random",v,0,0),TypeError);
assert.equal(p.frame(v).focus,today);
assert.equal(range.frame(v).value.start,noDate);
let dates=0,targets=0;
// 400 years cover every leap-year, month length and weekday combination.
for (const monday of [false,true]) {
  p.configure({monday});
  assert(p.value(Date.UTC(1800,0,31)/86400000));
  for(let i=0;i<400*12;i++){
    const month=new Date(Date.UTC(1800,i,1));
    const n=month.getTime()/86400000;
    const start=n-(month.getUTCDay()+7-Number(monday))%7;
    const f=p.frame(v);
    assert.equal(f.page.month,n);
    assert.equal(f.focus,Date.UTC(1800,i+1,0)/86400000);
    assert.equal(f.page.cells.length,42);
    for(const [j,c] of f.page.cells.entries()){
      assert.equal(c.date,start+j);
      assert.equal(!!(c.flags&128),c.date===f.focus);
      assert.equal(!!(c.flags&2),c.date<n || c.date>f.focus);
      assert.equal(!!(c.flags&4),c.date===today);
      assert(c.flags&1);
      dates++;
    }
    assert(p.act("page",1,true));
  }
}
for(const edge of [-719162,2932896]){
  assert(p.value(edge));
  const f=p.frame(v);
  assert.equal(f.focus,edge);
  assert(!p.act("page",Math.sign(edge)));
  for (const c of f.page.cells) assert.equal(!!(c.flags&1),c.date>=-719162 && c.date<=2932896);
}
assert(p.value(today) && p.limit(today-2,today+8));
assert(!p.limit(today+1,today+8) && !p.act("choose",today+9));
assert(p.act("months"));
assert.equal(p.frame(v).page.cells.filter(c=>c.flags&1).length,2);
assert(p.act("cancel") && p.frame(v).opened);
assert(p.act("move",2147483647,true) && p.frame(v).focus===today+8);
assert(p.act("move",-2147483648,true) && p.frame(v).focus===today-2);
assert(p.act("cancel") && p.act("open") && p.frame(v).value.start===today);

const center=b=>[b.x+b.w/2,b.y+b.h/2];
const within=(b,r)=>b.x>=-.001 && b.y>=-.001 && b.w>0 && b.h>0 && b.x+b.w<=r.w+.001 && b.y+b.h<=r.h+.001;
for(const width of [256,300,320,350,382,402,505,506,594,669,750,867,1200]){
  for(const height of [208,275,296,304,390,396,408,427,428,500,835]){
    for(const scale of [.95,1,1.3,2]){
      for(const requested of [300,354,460]){
        range.configure({width:requested,monday:scale>1});
        const view={width,height,scale,reduced:true};
        assert(range.value(today));
        for(const months of [false,true]){
          if (months) assert(range.act("months"));
          const f=range.frame(view);
          assert(within(f.body,{w:width,h:height}));
          assert.equal(f.page.months,months);
          for(const b of [f.heading,f.prev,f.next,f.clear,f.todayButton,f.apply,f.grid,f.weekdays]) assert(within(b,f.body));
          for(const [i,c] of f.page.cells.entries()){
            assert(within(c.rect,f.body));
            if(width>=320 && (height>=396 || (f.wide && height>=296))) {
              assert(c.rect.w>=43.999 && c.rect.h>=43.999,"touch size "+[width,height,scale,requested]);
            }
            range.input("down",view,...center(c.rect));
            const snapshot=range.frame(view);
            assert(snapshot.held && (snapshot.page.cells[i].flags&256));
            range.input("cancel",view,0,0);
            targets++;
          }
        }
      }
    }
  }
}
assert(range.value(today,today+1));
const a=range.frame(v),start=a.page.cells[20],end=a.page.cells[8];
range.input("down",v,...center(start.rect));
range.input("move",v,...center(end.rect));
const dragging=range.frame(v);
assert(dragging.dragging && dragging.page.cells.some(c=>c.flags&512));
assert.deepEqual(dragging.shown,{start:end.date,end:start.date});
assert(range.input("up",v,...center(end.rect)));
assert.deepEqual(range.frame(v).draft,dragging.shown);
assert(range.act("apply") && range.act("open"));
assert.deepEqual(range.frame(v).value,dragging.shown);
assert(range.act("clear") && range.act("choose",today));
assert(!range.act("apply"));
assert(range.act("page",1));
const moving=range.frame({...v,reduced:false},16);
assert(moving.moving && moving.previous && moving.progress>0 && moving.progress<1);
assert(!range.frame(v).moving);
assert(range.act("choose",today+30) && range.act("apply"));
assert.deepEqual(range.frame(v).value,{start:today,end:today+30});
range.configure({material:1,roundness:.6,liquid:.425,radius:21,blur:7.5,monday:true,width:353});
fs.writeFileSync(path.join(out,"copied-style.txt"),range.literal());
assert.equal(range.glass(.9,false,false).tint,.2);
range.configure({tint:0,blur:0,accent:0xffffff});
assert.equal(range.glass(.2,false,false).tint,0);
assert(range.glass(.2,false,false).darkAccentInk);
assert.equal(range.glass(.2,false,true).uniforms[7],1);
assert.equal(p.frame(v).value.start,today);
range.close();range.close();
assert.throws(()=>range.frame(v),/closed/);
p.close();
console.log("Wasm passed •",dates,"day cells across 400 years •",targets,"hit targets • 2 independent pickers");
