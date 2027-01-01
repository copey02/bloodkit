// The signed distance and derivative of one bent edge. Offset is measured
// along the straight part of the side. The derivative goes to zero at
// both shoulders and at the rounded tip so the bevel has no internal seam.
fn panelSurface(p:vec2f, body:vec4f, tip:vec4f) -> vec3f {
  let q = lensSurface(p,body,vec4f(0.0));
  let h = tip.z;
  if (h<0.05) { return q; }
  let horizontal = tip.y<2.5;
  var normal = vec2f(0.0,-1.0);
  var tangent = vec2f(1.0,0.0);
  if (horizontal) {
    if (tip.y>1.5) { normal=vec2f(0.0,1.0); }
  } else {
    normal=vec2f(-1.0,0.0);
    if (tip.y>3.5) { normal=vec2f(1.0,0.0); }
    tangent=vec2f(0.0,1.0);
  }
  let u = dot(p,tangent)-tip.x;
  if (abs(u)>1.5*h || dot(q.yz,normal)<0.999 || q.x< -18.0) { return q; }
  let cap = sqrt(u*u+0.068*h*h);
  let t = saturate(1.0-(cap-0.260768*h)/(1.26173*h));
  let focus = smoothstep(-18.0,-8.0,q.x);
  let slope = 1.58512*t*u/cap*focus;
  let gain = 1.0/sqrt(1.0+slope*slope);
  return vec3f((q.x-h*t*t*focus)*gain,(normal+tangent*slope)*gain);
}
