// An SVG raster with its drop shadow, glow and scanlines, in the colors stock draws give.
// The raster is filled by stock draws: their colors are turned linear with the power of 2.2,
// blended premultiplied in linear space and written through the sRGB conversion, so it holds
// sRGB-encoded premultiplied linear colors and a linear coverage in alpha. Both textures are
// read through the sRGB conversion, which returns linear values filtered in linear space, so
// antialiased and translucent edges blend as stock draws blend. Colors given to the shader
// (vertex color, glow, shadow, scanlines) are gamma encoded and turned linear here (gamma.h);
// the output is straight linear color for the sRGB write and $alpha_blend.
// s0: the raster ($basetexture)
// s1: the coverage of the raster blurred, in its red channel ($texture1)
// c11: shadow color, its alpha
// c12: glow color, its alpha multiplied by the glow intensity
// c13: shadow offset in texture coordinates, tint weight (1 replaces the colors of the raster
//      with the vertex color), height of the quad in units
// c15: scanline spacing, phase and intensity, see scanlines.h
// c16: scanline color
// The scanlines cover the image, not the glow or the shadow. The vertex alpha fades everything.

#include "gamma.h"
#include "scanlines.h"

sampler raster : register(s0);
sampler blurred : register(s1);
float4 shadow_color : register(c11);
float4 glow_color : register(c12);
float4 effects : register(c13);
float4 scanline_params : register(c15);
float4 scanline_color : register(c16);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
};

float4 main(PS_INPUT i) : COLOR {
  float4 texel = tex2D(raster, i.uv);
  float4 fill = float4(lerp(texel.rgb, gamma_to_linear(i.color.rgb) * texel.a, effects.z), texel.a);
  float glow_alpha = saturate(glow_color.a * tex2D(blurred, i.uv).r);
  float shadow_alpha = shadow_color.a * tex2D(blurred, i.uv - effects.xy).r;
  float4 glow = float4(gamma_to_linear(glow_color.rgb) * glow_alpha, glow_alpha);
  float4 shadow = float4(gamma_to_linear(shadow_color.rgb) * shadow_alpha, shadow_alpha);

  fill.rgb = scanlines(fill.rgb, i.uv.y * effects.w, scanline_params, gamma_to_linear(scanline_color.rgb) * fill.a);

  float4 result = (fill + (glow + shadow * (1 - glow.a)) * (1 - fill.a)) * i.color.a;

  return float4(saturate(result.rgb * (1 / max(result.a, 0.0001))), result.a);
}
