// The Canvas renderer uses the same profile as pointer.wgsl.
function bendEdge(sd,nx,ny,x,y,offset,side,h) {
  if (h<.05 || sd< -18) return null;
  const horizontal=side<2.5;
  const sign=side===1||side===3?-1:1;
  const u=(horizontal?x:y)-offset;
  if (Math.abs(u)>1.5*h || (horizontal?ny:nx)*sign<.999) return null;
  const cap=Math.sqrt(u*u+.068*h*h);
  const t=Math.min(1,Math.max(0,1-(cap-.260768*h)/(1.26173*h)));
  const z=Math.min(1,(sd+18)/10),focus=z*z*(3-2*z);
  const slope=1.58512*t*u/cap*focus, gain=1/Math.sqrt(1+slope*slope);
  return [(sd-h*t*t*focus)*gain,(horizontal?slope:sign)*gain,(horizontal?sign:slope)*gain];
}
