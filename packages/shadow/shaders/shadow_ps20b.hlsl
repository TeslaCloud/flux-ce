// Drop or inset shadow, or glow, of a rounded box. The quad covers the shadow; the shadow shape
// is the box grown by the spread (shrunk for an inset shadow) and moved by the offset, its alpha
// falls off smoothly from full at the blur width inside its edge to zero at the blur width
// outside. A drop shadow and a glow are clipped to the outside of the box, an inset shadow shades
// what is inside the box and outside of the shape.
// c11: half width, half height of the quad, center of the quad relative to the box center
// c12: half width, half height of the box, offset of the shadow shape
// c13: radius of the top left, top right, bottom right and bottom left corner of the box
// c14: spread (negative for an inset shadow), blur width, inset weight (0 or 1), intensity
// Offsets are in the frame of the box, which turns with a rotated quad. The color is the vertex
// color, converted to linear (gamma.h) for the sRGB write; the intensity multiplies its alpha.

#include "gamma.h"
#include "rounded_box.h"

float4 quad : register(c11);
float4 box : register(c12);
float4 radii : register(c13);
float4 shadow : register(c14);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
};

float4 main(PS_INPUT i) : COLOR {
  float2 p = (i.uv * 2 - 1) * quad.xy + quad.zw;
  float2 shape_p = p - box.zw;
  float spread = shadow.x;
  float box_radius = corner_radius(p, radii);
  float shape_radius = corner_radius(shape_p, radii);

  shape_radius = shape_radius > 0 ? max(shape_radius + spread, 0) : 0;

  float covered = saturate(0.5 - rounded_box(p, box.xy, box_radius));
  float falloff = saturate(0.5 - rounded_box(shape_p, box.xy + spread, shape_radius) / max(shadow.y * 2, 1));

  falloff = falloff * falloff * (3 - 2 * falloff);

  float alpha = lerp(falloff * (1 - covered), (1 - falloff) * covered, shadow.z);

  return float4(gamma_to_linear(i.color.rgb), saturate(i.color.a * alpha * shadow.w));
}
