// Horizontal scanlines blended over a color. The lines lie a spacing apart on the screen y axis,
// each half the spacing wide with smooth edges, centered halfway between two lines of the grid
// moved by the phase, and blend rgb towards color by the intensity at their center.
// p: the position in the frame of the shape
// params: x and y = the screen y axis in that frame divided by the spacing (0 and 1 / spacing
//         for a shape that is not turned), z = minus the phase divided by the spacing,
//         w = intensity; Lua computes them once per draw (Shadow.set_scanlines)
// An intensity of 0 returns rgb unchanged.

float3 scanlines(float3 rgb, float2 p, float4 params, float3 color) {
  float weight = saturate(mad(-4, abs(frac(dot(p, params.xy) + params.z) - 0.5), 1));

  return mad(params.w * weight * weight * mad(-2, weight, 3), color - rgb, rgb);
}
