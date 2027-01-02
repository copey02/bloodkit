Object.assign(icons,{
  "square.and.arrow.up":'<path d="M8 10H4V22H20V10H16M12 15V2M7 7L12 2L17 7"/>',
  "info.circle":'<circle cx="12" cy="12" r="10"/><path d="M12 7v.3M10 11h2v6h2"/>',
  next:'<path d="m9 5 7 7-7 7"/>',
  prev:'<path d="m15 5-7 7 7 7"/>',
  "chevron.backward":'<path d="m15 5-7 7 7 7"/>',
  "chevron.up":'<path d="m5 15 7-7 7 7"/>',
  "chevron.down":'<path d="m5 9 7 7 7-7"/>',
  checkmark:'<path d="m4 12 5 5L20 6" stroke-width="2.6"/>',
  more:'<path d="M5 12h.1m6.8 0h.1m6.8 0h.1" stroke-width="3.7"/>',
  replay:'<path d="M3.5 10a8.7 8.7 0 1 1 1.8 8M3.5 4v6h6" stroke-width="2.15"/>',
  heart:'<path d="M20.6 5.8C18.3 3.1 14.1 3.4 12 6.4 9.9 3.4 5.7 3.1 3.4 5.8.5 9.5 2.8 14.2 10.8 20a2 2 0 0 0 2.4 0C21.2 14.2 23.5 9.5 20.6 5.8Z"/>',
  "rectangle.stack":'<rect x="2.7" y="8.9" width="18.6" height="12.5" rx="3.1"/><path d="M5.5 5.7h13M8 2.6h8"/>',
  "rectangle.stack.badge.plus":'<path d="M3 14V11a2.8 2.8 0 0 1 2.8-2.8h12.4A2.8 2.8 0 0 1 21 11v6.5a2.8 2.8 0 0 1-2.8 2.8H12M5.7 5h12.6M8 2h8M2 19h7M5.5 15.5v7"/>',
  "doc.on.doc":'<rect x="8.5" y="7" width="12" height="15" rx="2.6"/><path d="M5.2 16.9A2.5 2.5 0 0 1 3 14.4V4.7A2.7 2.7 0 0 1 5.7 2h6.6A2.7 2.7 0 0 1 15 4"/>',
  tag:'<path d="M3 5.6A2.6 2.6 0 0 1 5.6 3h5.2c1 0 1.6.2 2.2.8l7.7 7.7a2.6 2.6 0 0 1 0 3.7l-5.5 5.5a2.6 2.6 0 0 1-3.7 0L3.8 13a3 3 0 0 1-.8-2.2Z"/><circle cx="8" cy="8" r="1.5" fill="currentColor" stroke="none"/>',
  "circle.fill":'<circle cx="12" cy="12" r="9" fill="currentColor"/>',
  "minus.circle":'<circle cx="12" cy="12" r="9.5"/><path d="M8 12h8"/>',
  trash:'<path d="M3.5 6.2h17M9 6V4.5A2 2 0 0 1 11 2.5h2a2 2 0 0 1 2 2V6M5.6 6.4l.8 12.5a2.6 2.6 0 0 0 2.6 2.5h6a2.6 2.6 0 0 0 2.6-2.5l.8-12.5M10 10.3l.2 7m3.8-7-.2 7"/>'
});
icons["heart.fill"]=icons.heart.replace("<path",'<path fill="currentColor"');
icons["arrow.uturn.backward"]=icons.undo;
