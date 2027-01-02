"""One set of rounded, monoline clock outlines for all three renderers."""
import json

# Coordinates in a 100 x 160 em. Each stroke starts with a point,
# followed by straight endpoints or quadratic control/endpoint pairs.
GLYPHS = [
    [[(18,53),(18,18,50,18),(82,18,82,53),(82,107),(82,142,50,142),(18,142,18,107),(18,53)]],
    [[(24,40),(55,18),(55,142)]],
    [[(18,45),(22,18,50,18),(82,18,82,48),(82,64,64,82),(18,129),(18,142),(83,142)]],
    [[(20,35),(28,18,51,18),(81,18,81,48),(81,79,49,79),(43,79),(82,78,82,110),(82,142,48,142),(26,142,17,123)]],
    [[(69,142),(69,18),(58,18),(17,92),(17,101),(83,101)]],
    [[(78,18),(25,18),(21,75),(33,65,50,65),(82,65,82,103),(82,142,49,142),(27,142,18,123)]],
    [[(77,32),(67,18,51,18),(18,18,18,66),(18,105),(18,142,50,142),(82,142,82,105),(82,71,50,71),(19,71,18,105)]],
    [[(17,18),(83,18),(83,27),(33,142)]],
    [[(50,78),(20,78,20,48),(20,18,50,18),(80,18,80,48),(80,78,50,78),(17,78,17,110),(17,142,50,142),(83,142,83,110),(83,78,50,78)]],
    [[(23,128),(33,142,49,142),(82,142,82,94),(82,55),(82,18,50,18),(18,18,18,55),(18,89,50,89),(81,89,82,55)]],
    [[(50,53),(50,54)],[(50,106),(50,107)]],
]


def edges(strokes):
    result = []
    for start, *rest in strokes:
        x, y = start
        for point in rest:
            a, b = point[-2:]
            points = [(a, b)]
            if len(point) == 4:
                points = [(x*(1-t)**2 + 2*t*(1-t)*point[0] + a*t*t,
                           y*(1-t)**2 + 2*t*(1-t)*point[1] + b*t*t)
                          for t in (i/8 for i in range(1, 9))]
            for u, v in points:
                result.append([x, y, u-x, v-y])
                x, y = u, v
    return result


LINES = [edges(g) for g in GLYPHS]


def shader(metal):
    # Choose the nearest point on the stroke. Its vector gives both
    # the signed distance and the normal used by Glint's refraction.
    vec = "float2" if metal else "vec2f"
    code = """static float3 numeral(float2 p, float scale, float id, float weight) {
    float2 v = p / scale + float2(50.,80.);
    float2 q = float2(999.);
""" if metal else """fn numeral(p:vec2f, scale:f32, id:f32, weight:f32) -> vec3f {
    let v = p / scale + vec2f(50.,80.);
    var q = vec2f(999.);
"""
    decl = vec if metal else "let"
    for i, lines in enumerate(LINES):
        code += f"if (id == {i+1}.0) {{\n"
        for x,y,dx,dy in lines:
            code += f"""  {{ {decl} a=v-{vec}({x:.5f},{y:.5f}); {decl} b={vec}({dx:.5f},{dy:.5f});
    {decl} r=a-b*clamp(dot(a,b)/dot(b,b),0.0,1.0);
    if(dot(r,r)<dot(q,q)) {{ q=r; }} }}\n"""
        code += "}\n"
    return code + ("return float3" if metal else "return vec3f") + "((length(q)-abs(weight))*scale,q/max(0.001,length(q)));\n}\n"


def renderer(original, web):
    source = original(web)
    first, js = source.split(";\n", 1)
    wg = json.loads(first.split("=", 1)[1])
    wg = wg.replace("  let q = lensSurface(p,u.body,u.bead);", """  var q = lensSurface(p,u.body,u.bead);
  if(u.rail.x>0.) { q=numeral(p,u.body.y/80.,u.rail.x,u.rail.y); }""")
    wg = wg.replace("  return mix(shadow,vec4f(rgb", """  if(u.rail.y<0.) { rgb=vec3f(0.99); }
  return mix(shadow,vec4f(rgb""")
    js = js.replace("if(p.br>.05)", """if(p.rail[0]>0){
            const k=hh/80,ux=x/k+50,uy=y/k+80;
            let best=Infinity;
            for(const line of outlines[p.rail[0]-1]){
              const ax=ux-line[0],ay=uy-line[1],dx=line[2],dy=line[3];
              const t=unit((ax*dx+ay*dy)/(dx*dx+dy*dy));
              const rx=ax-t*dx,ry=ay-t*dy,l=rx*rx+ry*ry;
              if(l<best){best=l;nx=rx;ny=ry}
            }
            const length=Math.sqrt(best);
            sd=(length-Math.abs(p.rail[1]))*k;
            nx/=Math.max(.001,length);ny/=Math.max(.001,length);
          }
          if(p.br>.05)""").replace("if(a>0 && opaque)", "if(p.rail[1]<0){red=green=blue=.99}else if(a>0 && opaque)")
    return "const shader="+json.dumps(shader(False)+wg)+";\nconst outlines="+json.dumps(LINES)+";\n"+js


def native(path, replace):
    tag = "static float4 glintPixel"
    replace(path, tag, shader(True) + tag)
    replace(path, "float3 q = lensSurface(p, body, float4(0.0));", """float3 q = lensSurface(p, body, float4(0.0));
        if (in.params0.x>0.0) q=numeral(p,body.y/80.0,in.params0.x,in.params0.y);""")
    replace(path, "result = mix(result, float4(rgb, 1.0), alpha);", """if (in.params0.y<0.0) rgb=float3(0.99);
            result = mix(result, float4(rgb, 1.0), alpha);""")
