// An SVG raster with its drop shadow, glow and scanlines, in the colors stock draws give.
// The raster is filled by stock draws: their colors are turned linear with the power of 2.2,
// blended premultiplied in linear space and written through the sRGB conversion, so it holds
// sRGB-encoded premultiplied linear colors and a linear coverage in alpha. Both textures are
// read through the sRGB conversion, which returns linear values filtered in linear space, so
// antialiased and translucent edges blend as stock draws blend. Every color given to the
// shader arrives linear: the vertex color from shape_vs20.hlsl, the glow, shadow and scanline
// colors from Lua. The output is straight linear color for the sRGB write and $alpha_blend.
// The texture coordinates address the raster, which holds 2 to 4 texels per unit (fewer than 2
// above 1024 units) from the top left corner of its target. Four bilinear samples a quarter of
// the pixel's footprint away from its center average the raster over the pixel: 4 by 4 texels
// at 4 texels per unit. A sample outside of the target reads as transparent instead of
// repeating the edge of the image. The blurred copy is reached by a scale and an offset and
// sampled once.
// s0: the raster ($basetexture)
// s1: the coverage of the raster blurred, in its red channel ($texture1)
// c11: shadow color, linear, its alpha
// c12: glow color, linear, its alpha multiplied by the glow intensity
// c13: shadow offset in texture coordinates of the blurred copy, tint weight (1 replaces the
//      colors of the raster with the vertex color), units per texture coordinate along y
// c14: a quarter of the pixel's footprint in texture coordinates (x, y), scale and offset from
//      the raster's texture coordinates to the blurred copy's
// c15: scanline parameters (scanlines.h), the y axis from the top of the raster
// c16: scanline color, linear
// The scanlines cover the image, not the glow or the shadow. The vertex alpha fades everything.

#include "scanlines.h"

sampler raster : register(s0);
sampler blurred : register(s1);
float4 shadow_color : register(c11);
float4 glow_color : register(c12);
float4 effects : register(c13);
float4 mapping : register(c14);
float4 scanline_params : register(c15);
float4 scanline_color : register(c16);

float4 sample_raster(float2 uv) {
  float2 inside = step(0, uv) * step(uv, 1);

  return tex2D(raster, uv) * (inside.x * inside.y);
}

struct PS_INPUT {
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
};

float4 main(PS_INPUT i) : COLOR {
  float2 quarter = mapping.xy;
  float2 across = float2(quarter.x, -quarter.y);
  float4 texel = (sample_raster(i.uv - quarter) + sample_raster(i.uv + quarter) + sample_raster(i.uv - across)
    + sample_raster(i.uv + across)) * 0.25;
  float2 blur_uv = i.uv * mapping.z + mapping.w;
  float4 fill = float4(lerp(texel.rgb, i.color.rgb * texel.a, effects.z), texel.a);
  float glow_alpha = saturate(glow_color.a * tex2D(blurred, blur_uv).r);
  float shadow_alpha = shadow_color.a * tex2D(blurred, blur_uv - effects.xy).r;
  float4 glow = float4(glow_color.rgb * glow_alpha, glow_alpha);
  float4 shadow = float4(shadow_color.rgb * shadow_alpha, shadow_alpha);

  fill.rgb = scanlines(fill.rgb, float2(0, i.uv.y * effects.w), scanline_params, scanline_color.rgb * fill.a);

  float4 result = (fill + (glow + shadow * (1 - glow.a)) * (1 - fill.a)) * i.color.a;

  return float4(saturate(result.rgb * (1 / max(result.a, 0.0001))), result.a);
}
