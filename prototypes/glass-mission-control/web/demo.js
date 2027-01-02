const params=new URLSearchParams(location.search);
const app=mountChord(document.querySelector("main"),{
  images:prints,scene:params.get("scene"),renderer:params.get("renderer"),fold:params.get("fold"),touch:params.has("touch")
});
