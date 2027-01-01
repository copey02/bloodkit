# Relay’s glass over photographs

Apple recommends [Clear for media and Regular where text needs more support](https://developer.apple.com/design/human-interface-guidelines/materials). [Meet Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/219/?time=631) describes localized dimming for small controls. The [WWDC26 platform update](https://developer.apple.com/videos/play/wwdc2026/102/) adds a darker contour, brighter highlights and a range of tint settings. Those sources describe the appearance. The numbers below are Relay’s tuning choices. Apple’s implementation and its exact shader constants are unpublished in these sources.

## Start with the photo

Use Clear for a short status over a picture. Switch to Regular when you want to suppress more detail or Tinted to bring in the accent. [Blood resolves these defaults](core/src/material.blood) in all three renderers. Choosing a preset resets only tint and blur. A custom style can set either to zero.

| Material | Face color | Tint | Blur in points | Saturation |
| --- | --- | ---: | ---: | ---: |
| Clear | Neutral | 5% | 1.5 | 1.14× |
| Regular | Neutral | 20% | 9 | 1.32× |
| Tinted | Accent | 28% | 4 | 1.14× |

The neutral color is white behind dark ink and near black behind white ink. The same tint extends to the contour. Tune tint and refraction from 0 to 1 and blur from 0 to 28 points.

## Bend the edge

The [shared shader](glass/optics.wgsl) computes the signed distance and outward normal of a rounded rectangle. A smooth minimum joins the trailing drop. Blending the two gradients with the same weight keeps the reflection continuous at the join.

- Set the maximum width of the curved edge to 11 points on controls and 16 on large panels. Interpolate with `smoothstep(22, 64, radius)`, where `radius` is half the shorter side. The bend falls smoothly to zero over the first 44% of that radius, up to this maximum.
- Set `sin(i) = 0.988 × bend` and `sin(t) = sin(i) / 1.46` using [Snell’s law](https://www.pbr-book.org/4ed/Reflection_Models/Specular_Reflection_and_Transmission). Offset the sample inward by `strength × depth × tan(i − t)`. Depth grows by up to 30% under tension.
- Hold blur constant through the bend. Separate red and blue in opposite directions by up to 0.55 point each at the rim. The flat face has no displacement or channel split.
- Weight a single directional reflection with [Schlick’s approximation](https://google.github.io/filament/Filament.html), `F = 0.035 + 0.965(1 − cos(i))⁵`. The shadow fades out by 32 points outside the shape.

## Keep the label readable

Sample a 9 × 3 patch under the toast from a cached 128 × 128 photo meter, using the same crop as the image. The sRGB brightness threshold for dark ink is 0.45 in light appearance and 0.51 in dark appearance. Tinted includes the accent in the estimate. The appearance supplies the fallback while the photo loads. The button reverses the label colors.

Apply a continuous curve to the whole face. Use the distance to white for dark ink and weighted root mean square brightness for white ink. Mapping that distance `x` to `x / (1 + kx)` leaves a positive slope through the gray ramp. Blur from 1.5 to 9 points gradually shifts the curve from Clear to Regular. Interleaved gradient noise of ±½ code value breaks up 8-bit contours. The shadow’s noise fades with its alpha.

[Contrast tests](tests/browser.cjs) use linearized sRGB and the [W3C 4.5∶1 text target](https://www.w3.org/WAI/WCAG22/Techniques/general/G18) on captured pixels. Check symbols separately against the [3∶1 non-text target](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html). Increased contrast or reduced transparency selects an opaque face with a distinct outline.

## Compare with AppKit

The [light](../../docs/images/glass-light.png) and [dark](../../docs/images/glass-dark.png) captures show the same 2× crops in three columns. The first column uses an inactive [NSGlassEffectView](https://developer.apple.com/documentation/appkit/nsglasseffectview) on macOS 27.2. The next two show BloodKit before and after the change. The Mac kept its existing system appearance settings. Clear deliberately retains finer detail than the inactive reference, with extra contrast for labels.

The [light](../../docs/images/glass-ramp-light.png) and [dark](../../docs/images/glass-ramp-dark.png) test charts use gray ramps in the top two rows and solid fills in the bottom two. In the middle column, look for a flat patch across the gradient and a stripe across the even background.

To check Regular, put a 400 × 148 pt panel with a 30 pt corner radius over a horizontal gray ramp. Across the center 330 pt, BloodKit Metal’s mean absolute difference from AppKit dropped from 15.25 to 1.62 levels in light appearance and from 24.68 to 3.62 in dark appearance, on a scale of 0 to 255. On a black-to-white step, the distance from 10% to 90% brightness measured 40 and 30 pt, compared with AppKit’s 39.5 and 30 pt.

The Metal pixel test checks tone order and uniformity. The [browser test](tests/browser.cjs) compares 940 samples between WebGPU and Canvas on ramps and solid panels, including odd image sizes.

## Keep work bounded

[ZeroKit](https://github.com/OskarGroth/ZeroKit) puts scene rendering ahead of a blur pyramid. [Arm’s dual filtering notes](https://developer.arm.com/cfs-file/__key/communityserver-blogs-components-weblogfiles/00-00-00-20-66/siggraph2015_2D00_mmg_2D00_marius_2D00_notes.pdf#page=21) explain downsampling and upsampling to reduce bandwidth. Relay reuses BloodKit’s existing scene and filtered textures on Metal. A clear face at 2× requests two levels. Below a 1.7-pixel blur, Metal interpolates with the sharp scene. Above it, each reduction adds variance at twice the previous scale. The fractional level depends on the requested blur in pixels.

The web demo uses the photo as its backdrop. It caches up to seven levels per image. [WebGPU](web/glass.wgsl) uses [explicit texture levels](https://www.w3.org/TR/WGSL/#texturesamplelevel-builtin) and [Canvas](web/canvas.js) interpolates software samples. Each reduction averages neighboring samples with weights of 1, 2 and 1 along both axes. The software filter accounts for the fractional pixel center on odd dimensions. Both use the same eight values from Blood for optics and color.

Canvas reuses the last surface when only text or the spinner changes. During motion it caps the glass at 1.25× for one notice and 1× for a stack. When movement ends, it draws at up to 2×. Text stays at display resolution. A settled toast stops requesting animation frames. A frame at 120 Hz has 8.33 ms for the whole app. Profile the full stack on target hardware before claiming that rate.
