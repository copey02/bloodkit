// One isolated state machine per mount. cm_read can be retried without invoking a command twice.
function mountCommands(bytes) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  api.__wasm_call_ctors?.();
  const handle = api.cm_open(), encode = new TextEncoder(), decode = new TextDecoder();
  let ptr=0, cap=0, closed=false;
  function reserve(n) {
    if (n<=cap) return;
    const next=Math.max(4096,n);
    const p=api.blood_alloc(next,16)>>>0;
    if (!p) throw new Error("Could not allocate the command menu.");
    if (ptr) api.blood_free(ptr,cap);
    cap=next; ptr=p;
  }
  function read() {
    reserve(4096);
    const n = api.cm_read(handle,ptr,cap)>>>0;
    if (!n) throw new Error("Invalid command handle.");
    if (n>cap) { reserve(n); api.cm_read(handle,ptr,cap); }
    return JSON.parse(decode.decode(new Uint8Array(api.memory.buffer,ptr,n)));
  }
  function request(fn,data) {
    if (closed) throw new Error("This menu has been unmounted.");
    const encoded=encode.encode(JSON.stringify(data));
    reserve(encoded.length);
    new Uint8Array(api.memory.buffer,ptr,encoded.length).set(encoded);
    if (!fn(handle,ptr,encoded.length)) throw new Error("Invalid command input.");
    return read();
  }
  return {
    defaults:read(),
    present(root,highlight=true,options={},pages=[]) {return request(api.cm_present,{root,highlight,options,pages})},
    event(kind,value="",time=performance.now()) {return request(api.cm_event,{kind,value,time})},
    layout(bounds,style) {return request(api.cm_layout,{bounds,style})},
    close() {
      if (closed) return;
      api.blood_free(ptr,cap); api.cm_close(handle); closed=true;
    },
  };
}
