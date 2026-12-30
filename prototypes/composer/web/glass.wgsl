// Coordinates and blur are in the same point space as the Metal render plan.
struct Params {
  size: vec2f,
  radius: f32,
  pixel: f32,
  origin: vec2f,
  scale: vec2f,
  tint: vec4f,
  dark: f32,
  blur: f32,
  saturation: f32,
  useImage: f32,
  face: vec4f,
  send: vec4f,
  sendRadius: f32,
  ruleY: f32,
  focus: f32,
  contrast: f32,
}
@group(0) @binding(0) var<uniform> p: Params;
@group(0) @binding(1) var backdrop: texture_2d<f32>;
@group(0) @binding(2) var linearSampler: sampler;

@vertex fn vertex(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  let corners = array(vec2f(-1,-1), vec2f(3,-1), vec2f(-1,3));
  return vec4f(corners[i], 0, 1);
}

fn rounded(x: vec2f, size: vec2f, radius: f32) -> f32 {
  let d = abs(x - size * 0.5) - size * 0.5 + radius;
  return length(max(d, vec2f(0))) + min(max(d.x, d.y), 0.) - radius;
}

fn coverage(d: f32) -> f32 { return clamp(0.5 - d / p.pixel, 0., 1.); }

fn frost(at: vec2f) -> vec3f {
  // A small mip takes the high frequencies out before the 7 x 7 Gaussian, like frostedBackdrop.
  let sigma = p.blur * p.scale.x * f32(textureDimensions(backdrop).x);
  let lod = clamp(floor(log2(max(1., sigma * 0.8))), 0., f32(textureNumLevels(backdrop) - 1u));
  let preblur = exp2(lod) * 0.35;
  let hop = p.scale * p.blur * sqrt(max(0.01, 1. - preblur*preblur / max(sigma*sigma, 0.01))) * 0.75;
  let uv = p.origin + at * p.scale;
  var sum = vec3f(0.);
  var total = 0.;
  for (var y = -3; y <= 3; y++) {
    for (var x = -3; x <= 3; x++) {
      let k = vec2f(f32(x), f32(y));
      let weight = exp(-0.28125 * dot(k, k));
      sum += textureSampleLevel(backdrop, linearSampler, uv + k * hop, lod).rgb * weight;
      total += weight;
    }
  }
  let rgb = sum / total;
  let grey = dot(rgb, vec3f(0.213, 0.715, 0.072));
  return saturate(mix(vec3f(grey), rgb, p.saturation));
}

@fragment fn glass(@builtin(position) pos: vec4f) -> @location(0) vec4f {
  let at = pos.xy * p.pixel;
  let d = rounded(at, p.size, p.radius);
  let mask = coverage(d);
  if (mask <= 0.) { discard; }
  var alpha = p.tint.a;
  var col = p.tint.rgb * alpha;
  if (p.useImage > 0.5) {
    col += frost(at) * (1. - alpha);
    alpha = 1.;
  }
  let edge = max(p.pixel, 0.5) + p.contrast * 0.65;
  let ink = mix(vec3f(0.03, 0.04, 0.06), vec3f(1.), p.dark);
  let outline = (1. - coverage(d + edge)) * (0.16 + p.focus * 0.24 + p.contrast * 0.28);
  let rule = coverage(abs(at.y - p.ruleY) - edge * 0.5) *
      step(14., min(at.x, p.size.x-at.x)) * 0.16;
  let border = max(rule, outline);
  col = mix(col, ink, border);
  alpha = mix(alpha, 1., border);
  let button = coverage(rounded(at - p.face.xy, p.face.zw, p.sendRadius)) * p.send.a;
  col = mix(col, p.send.rgb, button);
  alpha = mix(alpha, 1., button);
  return vec4f(col, alpha) * mask;
}
