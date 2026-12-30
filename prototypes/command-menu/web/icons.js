// Inline vectors keep the menu local and crisp at both pointer and touch sizes.
function menuIcon(name, size=18) {
  const ns="http://www.w3.org/2000/svg";
  const d={
    search:"M17 10.5a6.5 6.5 0 1 1-13 0 6.5 6.5 0 0 1 13 0ZM15.2 15.2l5.3 5.3",
    clear:"M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM9.3 9.3l5.4 5.4m0-5.4-5.4 5.4",
    back:"m14.5 5-7 7 7 7",right:"m9.5 5 7 7-7 7",
    more:"M5 12h.1M12 12h.1M19 12h.1",check:"M4.5 12.8 9.2 17.5 19.5 6.7",
    command:"M8 8H5.5A2.5 2.5 0 1 1 8 5.5V18.5A2.5 2.5 0 1 1 5.5 16H18.5A2.5 2.5 0 1 1 16 18.5V5.5A2.5 2.5 0 1 1 18.5 8Z",
    layers:"M12 3 2.7 8 12 13l9.3-5-9.3-5ZM3 12l9 5 9-5M3 16l9 5 9-5",
    copy:"M9 8h10a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2v-9a2 2 0 0 1 2-2ZM16 5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2",
    eye:"M1.8 12S5 5.4 12 5.4 22.2 12 22.2 12 19 18.6 12 18.6 1.8 12 1.8 12Zm13.3 0a3.1 3.1 0 1 1-6.2 0 3.1 3.1 0 0 1 6.2 0Z",
    minus:"M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM8 12h8",
    lines:"M3 5h18M3 10h13M3 15h18M3 20h11",
    palette:"M21 11a5 5 0 0 1-5 5h-2a1.5 1.5 0 0 0-1 2.7 1.4 1.4 0 0 1-.9 2.3A9 9 0 1 1 21 11ZM7 12h.1M9 8h.1M14 7h.1M17 11h.1",
    crop:"M7 2v13a2 2 0 0 0 2 2h13M2 7h13a2 2 0 0 1 2 2v13",
    spark:"M10 5c.8 5.6 2.4 7.2 8 8-5.6.8-7.2 2.4-8 8-.8-5.6-2.4-7.2-8-8 5.6-.8 7.2-2.4 8-8ZM18 2v6m-3-3h6",
    wand:"m5 20-1-1a1 1 0 0 1 0-1.4L15.5 6.1l2.5 2.5L6.4 20a1 1 0 0 1-1.4 0ZM13 9l2 2M7 3v5M4.5 5.5h5M18 14v6m-3-3h6",
    levels:"M4 19v-3M9 19v-7M14 19V8M19 19V4",
  };
  const mapped={clip:"paperclip", queue:"clockPlus", pencil:"edit"}[name]||name;
  if (paths[mapped]&&!d[name]) return icon(mapped,size,1.8);
  const svg=document.createElementNS(ns,"svg");
  for (const [key,val] of Object.entries({viewBox:"0 0 24 24",width:size,height:size,fill:"none",stroke:"currentColor",
    "stroke-linecap":"round","stroke-linejoin":"round","stroke-width":name==="more"?3.4:name==="check"?2.4:1.8,"aria-hidden":"true"})) svg.setAttribute(key,val);
  svg.setAttribute("class","cm-symbol cm-"+name);
  const mark=(shape,attrs={})=>{
    const path=document.createElementNS(ns,"path");
    path.setAttribute("d",shape);
    for(const [key,value] of Object.entries(attrs)) path.setAttribute(key,value);
    svg.append(path);
  };
  if(name==="burst") {
    for(let i=0;i<12;i++) mark("M12 11.5 11 1.8",{transform:"rotate("+(30*i)+" 12 12)","stroke-width":2.35});
  } else if(name==="iris") {
    for(let i=0;i<6;i++) mark("M8.5 9.9V6.6a4.8 4.8 0 0 1 9.4-1.25M8.5 9.9l7 4.2v3.35",{transform:"rotate("+(60*i)+" 12 12)","stroke-width":1.65});
  } else if(name==="gem") {
    mark("M12 0C13 7.8 16.2 11 24 12c-7.8 1-11 4.2-12 12C11 16.2 7.8 13 0 12 7.8 11 11 7.8 12 0Z",{fill:"currentColor",stroke:"none"});
  } else if(name.startsWith("level")&&name!=="levels") {
    for(let i=1;i<=4;i++) mark("M"+(5*i-1)+" 19v-"+(i*4-1),{opacity:i<=Number(name.slice(-1))?1:.24,"stroke-width":2.6});
  } else mark(d[name]||d.spark);
  return svg;
}
