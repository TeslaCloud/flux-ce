// An SVG raster with its drop shadow, glow and scanlines. The raster holds premultiplied
// colors over transparent black, so that bilinear filtering leaves no dark fringes; the
// output is straight alpha for $alpha_blend.
// s0: the raster ($basetexture)
// s1: the coverage of the raster blurred, in its red channel ($texture1)
// c11: shadow color, premultiplied
// c12: glow color, premultiplied and multiplied by the glow intensity
// c13: shadow offset in texture coordinates, tint weight (1 replaces the colors of the raster
//      with the vertex color), height of the quad in units
// c15: scanline spacing, phase and intensity, see scanlines.h
// c16: scanline color
// The scanlines cover the image, not the glow or the shadow. The vertex alpha fades everything.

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
  float4 fill = float4(lerp(texel.rgb, i.color.rgb * texel.a, effects.z), texel.a);
  float4 glow = saturate(glow_color * tex2D(blurred, i.uv).r);
  float4 shadow = shadow_color * tex2D(blurred, i.uv - effects.xy).r;

  fill.rgb = scanlines(fill.rgb, i.uv.y * effects.w, scanline_params, scanline_color.rgb * fill.a);

  float4 result = (fill + (glow + shadow * (1 - glow.a)) * (1 - fill.a)) * i.color.a;

  return float4(result.rgb * (1 / max(result.a, 0.0001)), result.a);
}
