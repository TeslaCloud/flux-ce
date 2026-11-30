// The bright pass of Specter's bloom: draws the parts of the screen copy above a threshold into a
// render target a quarter of the screen per side, which Lua then blurs for the grade to add. A
// pixel of the target covers 4 by 4 texels of the screen; it takes four reads, one screen texel
// from its center along each diagonal, which together cover all 16, and keeps the bright part of
// each read before they are averaged, so that a small light is not averaged away before the
// threshold sees it.
// s0: the screen copy ($basetexture), read through the sRGB conversion: linear
// c11: the size of a screen texel in u and v (xy), the threshold (z) and the half width of its
//      soft knee (w), in perceptual brightness
// The brightness of a read is its brightest channel in perceptual space, so that a saturated
// light counts as much as a white one. Below the threshold minus the knee nothing is kept; above
// the threshold plus the knee the brightness above the threshold is kept; in between, a quadratic
// joins the two with matching slopes. The color of the read is scaled by the kept fraction of its
// brightness, in linear space. The output is linear, written through the sRGB conversion.

#include "perceptual.h"

sampler frame : register(s0);
float4 bright : register(c11);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float3 bright_part(float3 rgb) {
  float brightness = max(max(rgb.r, rgb.g), rgb.b);
  float perceived = brightness * rsqrt(max(brightness, 1e-10));
  float knee = clamp(perceived - bright.z + bright.w, 0, 2 * bright.w);
  float kept = max(knee * knee / (4 * bright.w + 1e-5), perceived - bright.z);

  return rgb * (kept / max(perceived, 1e-5));
}

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float2 step = bright.xy;
  float3 sum = bright_part(tex2D(frame, uv + step).rgb) + bright_part(tex2D(frame, uv - step).rgb)
    + bright_part(tex2D(frame, uv + float2(step.x, -step.y)).rgb)
    + bright_part(tex2D(frame, uv + float2(-step.x, step.y)).rgb);

  return float4(sum * 0.25, 1);
}
