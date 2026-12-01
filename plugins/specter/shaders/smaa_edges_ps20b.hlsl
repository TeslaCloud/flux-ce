// The edges pass of Specter's SMAA: luma edge detection on the screen copy, into the edges target.
// Derived from the SMAA reference implementation; its notice is in thirdparty_copyright.md of the plugin.
// s0: the screen copy ($basetexture), read as stored ($linearread_basetexture): gamma encoded
// c11: 1 / width, 1 / height, width and height of the screen
// c12: the luma threshold, in gamma-encoded levels from 0 to 1 (x)
// Writes the edges as data ($linearwrite): r is 1 where the luma between the pixel and the one to
// its left differs by the threshold or more, g the same for the one above it, b and a always 1 (the
// weights pass folds the constant of its search test into blue). Every pixel is written, so the
// target needs no clear.
// An edge is kept only where its difference is at least half of the largest difference around it
// (to the right and below, and between the two neighbors and the pixels beyond them), so that of
// two parallel edges only the stronger one is kept.

#include "smaa_common.h"

float4 settings : register(c12);

static const float3 luma_weights = float3(0.2126, 0.7152, 0.0722);
static const float local_contrast_factor = 2.0;

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float4 left_top = mad(metrics.xyxy, float4(-1, 0, 0, -1), uv.xyxy);
  float4 right_bottom = mad(metrics.xyxy, float4(1, 0, 0, 1), uv.xyxy);
  float4 far = mad(metrics.xyxy, float4(-2, 0, 0, -2), uv.xyxy);

  float l = dot(tex2D(frame, uv).rgb, luma_weights);
  float l_left = dot(tex2D(frame, left_top.xy).rgb, luma_weights);
  float l_top = dot(tex2D(frame, left_top.zw).rgb, luma_weights);

  float4 delta;
  delta.xy = abs(l - float2(l_left, l_top));
  float2 edges = step(settings.x, delta.xy);

  float l_right = dot(tex2D(frame, right_bottom.xy).rgb, luma_weights);
  float l_bottom = dot(tex2D(frame, right_bottom.zw).rgb, luma_weights);
  delta.zw = abs(l - float2(l_right, l_bottom));

  float2 max_delta = max(delta.xy, delta.zw);

  float l_left_left = dot(tex2D(frame, far.xy).rgb, luma_weights);
  float l_top_top = dot(tex2D(frame, far.zw).rgb, luma_weights);
  delta.zw = abs(float2(l_left, l_top) - float2(l_left_left, l_top_top));

  max_delta = max(max_delta.xy, delta.zw);
  float final_delta = max(max_delta.x, max_delta.y);

  edges *= step(final_delta, local_contrast_factor * delta.xy);

  return float4(edges, 1, 1);
}
