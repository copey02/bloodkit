# Relay’s glass over photographs

Apple recommends [Clear for media and Regular where text needs more support](https://developer.apple.com/design/human-interface-guidelines/materials). [Meet Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/219/?time=631) describes localized dimming for small controls. The [WWDC26 platform update](https://developer.apple.com/videos/play/wwdc2026/102/) adds a darker contour, brighter highlights and a range of tint settings. Those sources describe the appearance. The numbers below are Relay’s tuning choices. Apple’s implementation and its exact shader constants are unpublished in these sources.

## Start with the photo

Use Clear for a short status over a picture. Switch to Regular when you want to suppress more detail or Tinted to bring in the accent. [Blood resolves these defaults](core/src/material.blood) in all three renderers. Choosing a preset resets only tint and blur. A custom style can set either to zero.

| Material | Face color | Tint | Blur in points | Saturation |
| --- | --- | ---: | ---: | ---: |
| Clear | Neutral | 5% | 1.5 | 1.14× |
| Regular | Neutral | 20% | 9 | 1.32× |
| Tinted | Accent | 28% | 4 | 1.14× |

The neutral color is white behind dark ink and near black behind white ink. The face tapers to 36% of its tint at the contour. Tune tint and refraction from 0 to 1 and blur from 0 to 28 points.

## Bend the edge

The [shared shader](glass/optics.wgsl) computes the signed distance and outward normal of a rounded rectangle. A smooth minimum joins the trailing drop. Blending the two gradients with the same weight keeps the reflection continuous at the join.

- Let `d` be the distance inside the boundary. The bevel weight is `b = 1 − smoothstep(0, min(11, 0.44 × halfHeight), d)`.
- Set `sin(i) = 0.988b` and `sin(t) = sin(i) / 1.46` using [Snell’s law](https://www.pbr-book.org/4ed/Reflection_Models/Specular_Reflection_and_Transmission). Offset the sample inward by `strength × depth × tan(i − t)`. The base depth tops out at 11 points and grows by up to 30% under tension. On the flat face the displacement is zero.
- Reduce blur by the factor `1 − b`. Separate red and blue in opposite directions by up to 0.55 point each at the rim. This approximates [chromatic dispersion](https://developer.download.nvidia.com/CgTutorial/cg_tutorial_chapter07.html).
- Weight glints with [Schlick’s approximation](https://google.github.io/filament/Filament.html), `F = 0.035 + 0.965(1 − cos(i))⁵`. Opposing directional highlights follow the surface normal. A dark line 1.32 points inside the edge separates the outer glint from a simulated caustic at 2.85–4.45 points. Dragging changes its position and light direction. The shadow fades out by 32 points outside the shape.

## Keep the label readable

Sample a 9 × 3 patch under the toast from a cached 128 × 128 photo meter, using the same crop as the image. The sRGB brightness threshold for dark ink is 0.45 in light appearance and 0.51 in dark appearance. Tinted includes the accent in the estimate. The appearance supplies the fallback while the photo loads. The button reverses the label colors.

A mean can miss a bright stripe through a word. After filtering, gently lift individual dark pixels under dark ink to a weighted sRGB brightness of 0.515, or limit weighted RMS brightness to 0.414 under white ink. The correction fades toward the edge. These are shader heuristics. [Contrast tests](tests/browser.cjs) use linearized sRGB and the [W3C 4.5∶1 text target](https://www.w3.org/WAI/WCAG22/Techniques/general/G18) on captured pixels. Check symbols separately against the [3∶1 non-text target](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html). Increased contrast or reduced transparency selects an opaque face with a distinct outline.

## Keep work bounded

[ZeroKit](https://github.com/OskarGroth/ZeroKit) puts scene rendering ahead of a blur pyramid. [Arm’s dual filtering notes](https://developer.arm.com/cfs-file/__key/communityserver-blogs-components-weblogfiles/00-00-00-20-66/siggraph2015_2D00_mmg_2D00_marius_2D00_notes.pdf#page=21) explain downsampling and upsampling to reduce bandwidth. Relay reuses BloodKit’s existing scene and filtered textures on Metal. A clear face at 2× requests two levels. The bevel can sample the sharp scene directly.

The web demo uses the photo as its backdrop. It caches up to seven levels per image. [WebGPU](web/glass.wgsl) uses [explicit texture levels](https://www.w3.org/TR/WGSL/#texturesamplelevel-builtin) and [Canvas](web/canvas.js) interpolates software samples. Both use the same eight values from Blood for optics and color.

Canvas reuses the last surface when only text or the spinner changes. During motion it caps the glass at 1.25× for one notice and 1× for a stack. When movement ends, it draws at up to 2×. Text stays at display resolution. A settled toast stops requesting animation frames. A frame at 120 Hz has 8.33 ms for the whole app. Profile the full stack on target hardware before claiming that rate.
