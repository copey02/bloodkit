const params=new URLSearchParams(location.search);
const app=mountChord(document.querySelector("main"),{
  images:prints,renderer:params.get("renderer"),fold:params.get("fold")
});
