// Each mount has a separate document, Wasm instance, File map and renderer.
export async function mountQuill(host,{onSend,text="",direction="auto",canvas=false}={}){
  const frame=document.createElement("iframe");
  frame.title="Quill";
  frame.style.cssText="display:block;border:0;width:100%;height:100%";
  const loaded=new Promise(resolve=>frame.addEventListener("load",resolve,{once:true}));
  frame.srcdoc=source.replace("const embedded = true;","const embedded = false;")
    .replace('location.search.includes("canvas")',String(canvas));
  host.append(frame);
  await loaded;
  const doc=frame.contentDocument,editor=doc.getElementById("text");
  doc.documentElement.dir=direction;
  const setText=value=>{
    editor.value=value;
    editor.dispatchEvent(new frame.contentWindow.Event("input",{bubbles:true}));
  };
  setText(text);
  doc.addEventListener("quill-send",event=>onSend?.(event.detail));
  return {setText,focus:()=>editor.focus(),close:()=>frame.remove()};
}
