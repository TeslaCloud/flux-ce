// Circle, ring, sector and ring sector, with optional scanlines. The quad is the square around
// the circle, one unit larger on every side so that the antialiased edge is drawn whole. A
// sector is the part of the circle whose direction lies within the half angle of the center
// direction; its edges are radial.
// c11: outer radius, inner radius (far below 0 for a filled circle), sector weight (0 for a
//      full circle, 1 for a sector)
// c12: center direction of the sector (unit vector, y down), cosine and sine of its half angle
// c13: twice the half size of the quad, minus the half size of the quad (the radius plus a
//      unit)
// c15: scanline parameters (scanlines.h)
// c16: scanline color, linear
// The color is the vertex color. With TEXTURED defined (circle_tex_ps20b.hlsl), the texture in
// s1 ($texture1), stretched over the square around the circle, multiplies the color and alpha.
// With SHADOW defined (circle_shadow_ps20b.hlsl), the shader draws the drop shadow or the glow
// of the shape instead: the shape grown by the spread and moved by the offset, its alpha
// falling off from full at the blur width inside its edge to zero at the blur width outside,
// clipped to the outside of the shape itself, as the box shadow is.
// c13 (SHADOW): offset of the shadow, spread, blur width
// c14 (SHADOW): size of the quad, which is centered on the shadow, minus half of it, intensity
// Every color arrives linear: the vertex color from shape_vs20.hlsl, the scanline color from
// Lua. The output is linear, for the sRGB write; a texture is read through the sRGB conversion.

#include "scanlines.h"

float4 ring : register(c11);
float4 sector : register(c12);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
};

float sector_distance(float2 p) {
  float along = dot(p, sector.xy);
  float across = abs(p.x * sector.y - p.y * sector.x);
  float edge = across * sector.z - along * sector.w;
  float projection = across * sector.w + along * sector.z;

  return sign(edge) * length(float2(edge, min(projection, 0)));
}

float coverage(float2 p) {
  float distance = length(p);
  float covered = saturate(ring.x + 0.5 - distance) * saturate(distance - ring.y + 0.5);

  return covered * lerp(1, saturate(0.5 - sector_distance(p)), ring.z);
}

#ifdef SHADOW

float4 shadow : register(c13);
float4 quad : register(c14);

float4 main(PS_INPUT i) : COLOR {
  float2 p = mad(i.uv, quad.x, quad.y);
  float spread = shadow.z;
  float distance = length(p);
  float inner_edge = ring.y - spread;
  float shape = distance - ring.x - spread;

  shape = inner_edge > 0 ? max(shape, inner_edge - distance) : shape;

  shape = ring.z > 0 ? max(shape, sector_distance(p) - spread) : shape;

  float falloff = saturate(0.5 - shape / max(shadow.w * 2, 1));

  falloff = falloff * falloff * (3 - 2 * falloff);

  float alpha = falloff * (1 - coverage(p + shadow.xy));

  return float4(i.color.rgb, saturate(i.color.a * alpha * quad.z));
}

#else

float4 quad : register(c13);
float4 scanline : register(c15);
float4 scanline_color : register(c16);

#ifdef TEXTURED
sampler fill_texture : register(s1);
#endif

float4 main(PS_INPUT i) : COLOR {
  float2 p = mad(i.uv, quad.x, quad.y);
  float4 color = i.color;

#ifdef TEXTURED
  color *= tex2D(fill_texture, saturate(p / ring.x * 0.5 + 0.5));
#endif

  return float4(scanlines(color.rgb, p, scanline, scanline_color.rgb), color.a * coverage(p));
}

#endif
