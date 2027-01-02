const desktop=document.getElementById("desktop"),card=document.getElementById("host");
const cone="M3 9H7L12 5V19L7 15H3Z";
const waves=["M15 9Q18 12 15 15","M17.5 6Q23 12 17.5 18","M20 3Q27 12 20 21"];
const symbols={
  wifi:"M1 8Q12 -1 23 8M5 12Q12 6 19 12M8 16Q12 12 16 16M12 20v.2",
  "antenna.radiowaves.left.and.right":"M6 6L18 17L12 22V2L18 7L6 18",
  airplayaudio:"M6 19A10 10 0 1 1 18 19M8.5 15.5A6 6 0 1 1 15.5 15.5M8 22L12 16L16 22ZM12 11v.5",
  personalhotspot:"M13 8L15 6A5 5 0 0 1 22 13L18 17A5 5 0 0 1 11 17L9 15M11 16L9 18A5 5 0 0 1 2 11L6 7A5 5 0 0 1 13 7L15 9",
  "backward.fill":"M22 4L12 12V4L1 12L12 20V12L22 20Z",
  "forward.fill":"M2 4L12 12V4L23 12L12 20V12L2 20Z",
  "play.fill":"M5 3Q5 1 7 2L22 11Q23 12 22 13L7 22Q5 23 5 21Z",
  "pause.fill":"M5 3H10V21H5ZM14 3H19V21H14Z",
  moon:"M21 15A10 10 0 0 1 9 3A10 10 0 1 0 21 15Z",
  briefcase:"M2 7H22V20H2ZM8 7V4H16V7M2 12H22M12 12V14",
  "bed.double":"M2 6V20M2 16H22V20M2 12H22V16M5 12V8H11V12M13 12V8H20V12",
  "chevron.down":"M4 9L12 17L20 9",xmark:"M5 5L19 19M19 5L5 19",
  "rectangle.3.group":"M8 4H22V20H8ZM2 5H4V7H2ZM2 11H4V13H2ZM2 17H4V19H2Z",
  "rectangle.on.rectangle":"M3 9H17V21H3ZM7 6V3H22V15H20",
  "sun.min":"M15 12A3 3 0 1 1 9 12A3 3 0 1 1 15 12M12 4V6M12 18V20M4 12H6M18 12H20M6 6L7 7M17 17L18 18M6 18L7 17M17 7L18 6",
  "speaker.slash":cone+"M16 9L22 15M22 9L16 15",
  "circle.lefthalf.filled":"M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 2V22M9 3V21M6 5V19M4 7V17",
  "square.2.layers.3d":"M1 8L12 2L23 8L12 14ZM2 13L12 19L22 13M4 18L12 22L20 18"
};
waves.forEach((_,i)=>symbols["speaker.wave."+(i+1)]=cone+waves.slice(0,i+1).join(""));
let initial=true,foldRect;
function present({frame,finish,file}){
  if(initial){
    initial=false;
    if(matchMedia("(prefers-color-scheme: light)").matches)app.send("press","dark");
  }
  desktop.classList.toggle("dark",!finish.style.light);
  if(card.dataset.file!==file){
    card.dataset.file=file;
    document.getElementById("caption").textContent=file;
    document.getElementById("cover").src=photos[file];
  }
  const b=frame.layout.body;
  // The opaque photo-library card lives in available host space, never inside a lens.
  const width=desktop.clientWidth;
  const left=document.dir==="rtl"?width-b.x-b.w:b.x;
  let x=left>296?(left-256)/2:width-left-b.w>296?left+b.w+(width-left-b.w-256)/2:(width-256)/2;
  let y=left>296||width-left-b.w>296?(desktop.clientHeight-110)/2:(b.y-110)/2;
  if(foldRect?.w>foldRect?.h){
    x=(width-256)/2;
    y=(foldRect.y-110)/2;
  }else if(foldRect?.h){
    x=(foldRect.x-256)/2;
    y=(desktop.clientHeight-110)/2;
  }
  card.hidden=x<10||y<12||!b.w;
  desktop.dataset.scrub=frame.pressed;
  card.style.left=x+"px";card.style.top=y+"px";card.style.width="256px";
}
const app=mountGlint(document.getElementById("stage"),{
  label:"Control Center",images:photos,symbols,onFrame:present,
  renderer:new URLSearchParams(location.search).get("renderer")
});
function fold(){
  const panes=window.viewport?.segments??visualViewport?.segments;
  let hinge={};
  if(panes?.length===2){
    const [a,b]=[...panes].sort((a,b)=>a.top-b.top||a.left-b.left);
    hinge=a.right<=b.left?{x:a.right,y:0,w:b.left-a.right,h:desktop.clientHeight}:
      {x:0,y:a.bottom,w:desktop.clientWidth,h:b.top-a.bottom};
  }
  foldRect=hinge;
  app.update({hinge});
}
addEventListener("resize",fold);fold();
addEventListener("pagehide",e=>{if(!e.persisted)app.close()});
