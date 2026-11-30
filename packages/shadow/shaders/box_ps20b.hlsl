// Fill and border of a rounded box with a radius per corner, with optional scanlines. The quad
// is one unit larger than the box on every side, so that the antialiased edge is drawn whole.
// c11: half width, half height, border width, fill weight (0 or 1)
// c12: radius of the top left, top right, bottom right and bottom left corner
// c13: border color, linear, its alpha multiplied by the surface alpha multiplier
// c14: twice the half size of the quad, minus the half size of the quad (the box plus a unit)
// c15: scanline parameters (scanlines.h)
// c16: scanline color, linear
// The fill color is the vertex color. With TEXTURED defined (box_tex_ps20b.hlsl), the texture in
// s1 ($texture1), stretched over the box, multiplies the fill color and alpha. With PLAIN defined
// (box_plain_ps20b.hlsl), the shader draws the fill alone, for boxes without border, scanlines
// and texture: one distance, and c13, c15 and c16 are not read. With ROUND defined as well
// (box_round_ps20b.hlsl), the four radii are equal and folded into c11 by Lua: c11 holds the
// half width and half height minus the radius and 0.5 plus the radius, and c12 is not read.
// Every color arrives linear: the vertex color from shape_vs20.hlsl, the constant colors from
// Lua. The output is linear, for the sRGB write; a texture is read through the sRGB conversion.

#include "rounded_box.h"
#include "scanlines.h"

float4 geometry : register(c11);
float4 radii : register(c12);
float4 border_color : register(c13);
float4 quad : register(c14);
float4 scanline : register(c15);
float4 scanline_color : register(c16);

#ifdef TEXTURED
sampler fill_texture : register(s1);
#endif

struct PS_INPUT {
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
};

#ifdef ROUND

float4 main(PS_INPUT i) : COLOR {
  float2 q = abs(mad(i.uv, quad.xy, quad.zw)) - geometry.xy;
  float distance = length(max(q, 0)) + min(max(q.x, q.y), 0);

  return float4(i.color.rgb, i.color.a * saturate(geometry.z - distance));
}

#elif defined(PLAIN)

float4 main(PS_INPUT i) : COLOR {
  float2 p = mad(i.uv, quad.xy, quad.zw);

  return float4(i.color.rgb, i.color.a * saturate(0.5 - rounded_box(p, geometry.xy, corner_radius(p, radii))));
}

#else

float4 main(PS_INPUT i) : COLOR {
  float2 p = mad(i.uv, quad.xy, quad.zw);
  float radius = corner_radius(p, radii);
  float border = geometry.z;
  float outer = saturate(0.5 - rounded_box(p, geometry.xy, radius));
  float inner = saturate(0.5 - rounded_box(p, geometry.xy - border, max(radius - border, 0)));
  float4 fill = i.color;

#ifdef TEXTURED
  fill *= tex2D(fill_texture, saturate(p / geometry.xy * 0.5 + 0.5));
#endif

  float fill_alpha = fill.a * inner * geometry.w;
  float border_alpha = border_color.a * saturate(outer - inner);
  float alpha = fill_alpha + border_alpha;
  float3 rgb = (fill.rgb * fill_alpha + border_color.rgb * border_alpha) * (1 / max(alpha, 0.0001));

  return float4(scanlines(rgb, p, scanline, scanline_color.rgb), alpha);
}

#endif
