// The blend pass of Specter's SMAA: mixes every pixel of the screen with its neighbor across an edge
// by the weights of the weights pass, onto the screen.
// Derived from the SMAA reference implementation; its notice is in thirdparty_copyright.md of the plugin.
// s0: the screen copy ($basetexture), read through the sRGB conversion and bilinearly: linear, so
//     that the blend happens in linear light
// s1: the weights ($texture1), read as stored ($linearread_texture1), with 1 minus the weight in
//     alpha (see smaa_weights_ps20b.hlsl)
// c11: 1 / width, 1 / height, width and height of the screen
// The output is linear, written through the sRGB conversion. Its alpha is the blended alpha of the
// screen copy, at least 1/255, so that no pixel of the screen is dropped: a pass is written nowhere
// its output alpha is 0. The material does not write alpha. The max that lifts it takes all four
// lanes, one instruction less than a max of the alpha alone, and keeps the color, which is never
// negative.
// A pixel takes the weights of the edges on its four sides: its own for the edges above and to its
// left, those of the pixel to its right and of the pixel below for the other two. The stronger
// direction wins; the pixel is read twice, shifted toward its two neighbors in that direction by
// their weights, and the reads are averaged by the weights. Each weight gets a tiny bias, which
// turns the weights into one half each where they are all 0: both reads then land on the pixel
// itself, which comes out as it was, without a select or a third read.

#include "smaa_common.h"

sampler weights_map : register(s1);

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float4 offset = mad(metrics.xyxy, float4(1, 0, 0, 1), uv.xyxy);
  float4 a;

  a.x = 1 - tex2D(weights_map, offset.xy).a;
  a.y = tex2D(weights_map, offset.zw).g;
  a.wz = tex2D(weights_map, uv).xz;

  float horizontal = max(a.x, a.z) > max(a.y, a.w) ? 1 : 0;
  float4 blending_offset = horizontal ? float4(a.x, 0, a.z, 0) : float4(0, a.y, 0, a.w);
  float2 blending_weight = (horizontal ? a.xz : a.yw) + 1e-5;

  blending_weight /= dot(blending_weight, float2(1, 1));

  float4 blending_coord = mad(blending_offset, float4(metrics.xy, -metrics.xy), uv.xyxy);
  float4 color = blending_weight.x * tex2D(frame, blending_coord.xy);

  color += blending_weight.y * tex2D(frame, blending_coord.zw);

  return max(color, float4(0, 0, 0, 1.0 / 255));
}
