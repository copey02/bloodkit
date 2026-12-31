const icons = {
  original: '<rect x="3" y="3" width="18" height="18" rx="4"/><path d="m3 16 5-5a1.6 1.6 0 0 1 2.3 0l6.8 7M14 15l2-2a1.6 1.6 0 0 1 2.3 0L21 16"/><circle cx="15.7" cy="8.4" r="1.55" fill="currentColor" stroke="none"/>',
  vivid: '<circle cx="12" cy="8" r="5.5"/><circle cx="7.8" cy="15.1" r="5.5"/><circle cx="16.2" cy="15.1" r="5.5"/>',
  mono: '<circle cx="12" cy="12" r="9.25"/><path d="M12 2.75a9.25 9.25 0 0 1 0 18.5Z" fill="currentColor" stroke="none"/>',
  photo: '<path d="M11 4H7a4 4 0 0 0-4 4v9a4 4 0 0 0 4 4h9a4 4 0 0 0 4-4v-5M3.4 17l5-5a2 2 0 0 1 2.9 0l5.5 5.7M14 14.8l1-1q1.5-1.5 3 0l2 2M17.5 2v7m-3.5-3.5h7"/>',
  moon: '<path d="M20.9 13.2a9 9 0 0 1-10.2-10A9 9 0 1 0 20.9 13.2Z"/>',
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.4 1.4m11.2 11.2L19 19M19 5l-1.4 1.4M6.4 17.6 5 19"/>',
  tune: '<path d="M3 7h9m5 0h4M3 17h4m5 0h9"/><circle cx="14.5" cy="7" r="2.5"/><circle cx="9.5" cy="17" r="2.5"/>',
  undo: '<path d="M4 10h11a5.5 5.5 0 0 1 0 11h-5M9 5l-5 5 5 5"/>'
};
function symbol(name,size=18) {
  const icon=document.createElementNS("http://www.w3.org/2000/svg","svg");
  for(const [key,value] of Object.entries({width:size,height:size,viewBox:"0 0 24 24",fill:"none",stroke:"currentColor",
      "stroke-width":1.9,"stroke-linecap":"round","stroke-linejoin":"round","aria-hidden":true}))icon.setAttribute(key,value);
  icon.innerHTML=icons[name]||"";
  return icon;
}
