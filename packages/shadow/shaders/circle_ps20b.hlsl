// Circle, ring, sector and ring sector, with optional scanlines. The quad is the square around
// the circle, one unit larger on every side so that the antialiased edge is drawn whole. A
// sector is the part of the circle whose direction lies within the half angle of the center
// direction; its edges are radial.
// c11: outer radius, inner radius (negative for a filled circle), sector weight (0 for a full
//      circle, 1 for a sector)
// c12: center direction of the sector (unit vector, y down), cosine and sine of its half angle
// c15: scanline spacing, phase and intensity, 0
// c16: scanline color, 1
// The color is the vertex color. With TEXTURED defined (circle_tex_ps20b.hlsl), the texture in
// s1 ($texture1), stretched over the square around the circle, multiplies the color and alpha.
// Colors are converted to linear (gamma.h) and the output is linear, for the sRGB write; a
// texture is read through the sRGB conversion.

#include "gamma.h"
#include "scanlines.h"

float4 ring : register(c11);
float4 sector : register(c12);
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
  float2 p = (i.uv * 2 - 1) * (ring.x + 1);
  float distance = length(p);
  float along = dot(p, sector.xy);
  float across = abs(p.x * sector.y - p.y * sector.x);
  float edge = across * sector.z - along * sector.w;
  float projection = across * sector.w + along * sector.z;
  float sector_distance = sign(edge) * length(float2(edge, min(projection, 0)));
  float coverage = saturate(ring.x + 0.5 - distance) * saturate(distance - ring.y + 0.5);
  float screen_y = p.x * scanline.w + p.y * scanline_color.w;

  float4 color = float4(gamma_to_linear(i.color.rgb), i.color.a);

#ifdef TEXTURED
  color *= tex2D(fill_texture, saturate(p / ring.x * 0.5 + 0.5));
#endif

  coverage *= lerp(1, saturate(0.5 - sector_distance), ring.z);

  return float4(scanlines(color.rgb, screen_y, scanline, gamma_to_linear(scanline_color.rgb)), color.a * coverage);
}
