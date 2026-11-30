// Fill and border of a rounded box with a radius per corner, with optional scanlines. The quad
// is one unit larger than the box on every side, so that the antialiased edge is drawn whole.
// c11: half width, half height, border width, fill weight (0 or 1)
// c12: radius of the top left, top right, bottom right and bottom left corner
// c13: border color, its alpha multiplied by the surface alpha multiplier
// c15: scanline spacing, phase and intensity, sine of the rotation of the box
// c16: scanline color, cosine of the rotation of the box
// The fill color is the vertex color. With TEXTURED defined (box_tex_ps20b.hlsl), the texture in
// s1 ($texture1), stretched over the box, multiplies the fill color and alpha.
// Colors are converted to linear (gamma.h) and the output is linear, for the sRGB write; a
// texture is read through the sRGB conversion.

#include "gamma.h"
#include "rounded_box.h"
#include "scanlines.h"

float4 geometry : register(c11);
float4 radii : register(c12);
float4 border_color : register(c13);
float4 scanline : register(c15);
float4 scanline_color : register(c16);

#ifdef TEXTURED
sampler fill_texture : register(s1);
#endif

struct PS_INPUT {
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
};

float4 main(PS_INPUT i) : COLOR {
  float2 p = (i.uv * 2 - 1) * (geometry.xy + 1);
  float radius = corner_radius(p, radii);
  float border = geometry.z;
  float outer = saturate(0.5 - rounded_box(p, geometry.xy, radius));
  float inner = saturate(0.5 - rounded_box(p, geometry.xy - border, max(radius - border, 0)));
  float4 fill = float4(gamma_to_linear(i.color.rgb), i.color.a);

#ifdef TEXTURED
  fill *= tex2D(fill_texture, saturate(p / geometry.xy * 0.5 + 0.5));
#endif

  float fill_alpha = fill.a * inner * geometry.w;
  float border_alpha = border_color.a * saturate(outer - inner);
  float alpha = fill_alpha + border_alpha;
  float3 rgb = (fill.rgb * fill_alpha + gamma_to_linear(border_color.rgb) * border_alpha) * (1 / max(alpha, 0.0001));
  float screen_y = p.x * scanline.w + p.y * scanline_color.w;

  return float4(scanlines(rgb, screen_y, scanline, gamma_to_linear(scanline_color.rgb)), alpha);
}
