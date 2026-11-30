// Blurred copy of the screen inside a rounded box. The copy covers the whole screen and is
// sampled at the screen position of the pixel, found from its clip-space position. The quad is
// one unit larger than the box on every side, so that the antialiased edge is drawn whole.
// s1: the blurred copy ($texture1)
// c11: half width, half height of the box
// c12: radius of the top left, top right, bottom right and bottom left corner
// The copy is read through the sRGB conversion and written back through it, so an opaque
// blur shows the copy unchanged and its fade blends like a stock translucent draw. The vertex
// alpha fades the blur.

#include "rounded_box.h"

sampler blurred : register(s1);
float4 geometry : register(c11);
float4 radii : register(c12);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
  float4 clip : TEXCOORD2;
};

float4 main(PS_INPUT i) : COLOR {
  float2 p = (i.uv * 2 - 1) * (geometry.xy + 1);
  float2 screen = i.clip.xy / i.clip.w * float2(0.5, -0.5) + 0.5;
  float coverage = saturate(0.5 - rounded_box(p, geometry.xy, corner_radius(p, radii)));

  return float4(tex2D(blurred, screen).rgb, i.color.a * coverage);
}
