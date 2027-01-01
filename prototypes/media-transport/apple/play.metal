// The two sides of the play triangle become rounded pause bars.
// Work in points, with one physical pixel of coverage at the boundary.
static float cadenceEdge(float2 p, float2 a, float2 b) {
    float2 v=b-a;
    return length(p-a-v*saturate(dot(p-a,v)/max(.0001f,dot(v,v))));
}
static float cadenceSlice(float2 p, float a, float b, float h, float k) {
    float2 top=float2(a,h), end=float2(b,k);
    float d=min(cadenceEdge(p,top,end),min(cadenceEdge(p,top,float2(a,0)),
                                             cadenceEdge(p,end,float2(b,0))));
    float y=mix(h,k,saturate((p.x-a)/(b-a)));
    return (p.x>=a && p.x<=b && p.y<=y ? -d : d)-1.4f;
}
static float4 cadencePlay(UIVertexOut in) {
    float t=in.params1.x;
    float2 p=in.localPos/in.params1.w;
    p.x-=1.1f*(1-t);
    p.y=abs(p.y);
    float join=mix(4.75f,9.f,t);
    float left=cadenceSlice(p,-6.9f+.95f*t,1-3.9f*t,9,join);
    float right=cadenceSlice(p,1+1.9f*t,9.5f-3.55f*t,join,.06f+8.94f*t);
    return float4(in.fillColor.rgb,in.fillColor.a*saturate(.5f-min(left,right)*in.params1.w));
}
