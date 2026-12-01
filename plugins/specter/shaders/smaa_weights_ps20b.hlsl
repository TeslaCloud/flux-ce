// The weights pass of Specter's SMAA: for every pixel on an edge, the four blending weights by which
// the blend pass mixes it with its neighbors, from the length of the edge line it lies on, the
// shape of the line's two ends and how far the pixel is from them.
// Derived from the SMAA reference implementation; its notice is in thirdparty_copyright.md of the plugin.
// s1: the edges ($texture1), as the edges pass wrote them, read as stored and bilinearly
// s2: the area texture ($texture2), 80 by 80, read as stored and bilinearly: the coverage of the
//     pixel by the line for every pair of end shapes (5 by 5 cells) and of distances to the two ends
//     (16 by 16 texels per cell, square-root compressed), red and green for the two sides
// s3: the search texture ($texture3), 64 by 16, read as stored: the pixels to add at the end of a
//     search, decoded from the bilinear read of the edges there, in red
// c11: 1 / width, 1 / height, width and height of the screen
// Writes the weights as data ($linearwrite), alpha included ($writealpha, without which the target
// keeps the alpha it was cleared to): r and g for the edge above the pixel; for the edge to its left,
// b holds its first weight and a 1 minus its second, which the blend turns back. A pass is written
// nowhere its alpha is 0: the area texture holds no weight above 127/255 (the script that makes it
// fails otherwise), so the stored alpha is at least 128/255 and every pixel drawn is written, and 1
// minus a weight takes the same 8-bit levels as the weight itself, so the encoding costs no
// precision. It is drawn through the stencil test on the pixels the mark pass kept; every other
// pixel of the target keeps what it was cleared to, 0 in r, g and b and 1 in alpha, which reads as
// the weights of 0 that this pass computes for a pixel without an edge.
//
// Quality: 16 steps of 2 pixels in each of the four search directions (32 pixels of reach), with
// the rounding of corners and without diagonal patterns.
//
// How the searches fit ps_2_b (512 instructions and 32 constant registers):
// * The coordinates of a step are those of the step before minus the step, not a product with the
//   index of the step, which would take a literal register per step (the compiler puts every
//   literal in a register of its own).
// * Every search reads its steps from the farthest down to the nearest and keeps the number n of
//   steps that a search walking outward takes before it stops: n = c * (n + 1), with c the test at
//   that step. The four searches do this in one float4, so a step costs, for all of them
//   together, one mad for the coordinates per two searches, one read and one dp3 per search, and
//   one mad per search for n.
// * The test (the edge along the line is on and no crossing edge: e.g > 0.8281 and e.r == 0) is one
//   dp3_sat that gives 1 or 0: a bilinear read of 0/1 edges at the offsets of the searches gives e.g
//   of at least 0.875 or at most 0.78125 and e.r of 0 or at least 0.03125, so
//   t = e.g - 8 e.r - 0.828125 is at least 0.0469 or at most -0.0469, and saturate(32 t + 0.5) is
//   exactly 1 or 0; the edges pass writes 1 into blue, which carries the constant of the dp3.
// * The edges a search stops at are read again once, at the stop, after the loop: one read per
//   search instead of a select per step.
// round2 rounds halves up, which ps_2_b has no instruction for.

#include "smaa_common.h"

float2 round2(float2 x) {
  float2 y = x + 0.5;

  return y - frac(y);
}

sampler edges_map : register(s1);
sampler area_map : register(s2);
sampler search_map : register(s3);

static const float steps = 16;
static const float area_max_distance = 16;
static const float2 area_pixel = 1.0 / float2(80, 80);
static const float2 search_size = float2(66, 33);
static const float2 search_packed = float2(64, 16);
static const float corner_rounding = 0.25;
static const float length_scale = -255.0 / 127.0;
static const float3 go_x = float3(-8, 1, -0.828125) * 32 + float3(0, 0, 0.5);
static const float3 go_y = float3(1, -8, -0.828125) * 32 + float3(0, 0, 0.5);

float search_length(float2 e, float offset) {
  float2 scale = (search_size * float2(0.5, -1.0) + float2(-1.0, 1.0)) / search_packed;
  float2 bias = (search_size * float2(offset, 1.0) + float2(0.5, -0.5)) / search_packed;

  return tex2D(search_map, mad(scale, e, bias)).r;
}

float2 area_ortho(float2 dist, float2 e) {
  float2 texcoord = mad(area_max_distance, round2(4.0 * e), dist);

  return tex2D(area_map, mad(area_pixel, texcoord, 0.5 * area_pixel)).rg;
}

float2 corner_h(float2 weights, float4 texcoord, float2 d) {
  float2 left_right = step(d.xy, d.yx);
  float2 rounding = (1.0 - corner_rounding) * left_right / (left_right.x + left_right.y);
  float2 factor = 1;

  factor.x -= rounding.x * tex2D(edges_map, mad(float2(0, 1), metrics.xy, texcoord.xy)).r;
  factor.x -= rounding.y * tex2D(edges_map, mad(float2(1, 1), metrics.xy, texcoord.zw)).r;
  factor.y -= rounding.x * tex2D(edges_map, mad(float2(0, -2), metrics.xy, texcoord.xy)).r;
  factor.y -= rounding.y * tex2D(edges_map, mad(float2(1, -2), metrics.xy, texcoord.zw)).r;

  return weights * saturate(factor);
}

float2 corner_v(float2 weights, float4 texcoord, float2 d) {
  float2 left_right = step(d.xy, d.yx);
  float2 rounding = (1.0 - corner_rounding) * left_right / (left_right.x + left_right.y);
  float2 factor = 1;

  factor.x -= rounding.x * tex2D(edges_map, mad(float2(1, 0), metrics.xy, texcoord.xy)).g;
  factor.x -= rounding.y * tex2D(edges_map, mad(float2(1, 1), metrics.xy, texcoord.zw)).g;
  factor.y -= rounding.x * tex2D(edges_map, mad(float2(-2, 0), metrics.xy, texcoord.xy)).g;
  factor.y -= rounding.y * tex2D(edges_map, mad(float2(-2, 1), metrics.xy, texcoord.zw)).g;

  return weights * saturate(factor);
}

float2 weights_h(float2 uv, float2 pixcoord, float4 offset0, float4 offset1, float4 step_h, float2 n) {
  float4 stop = mad(n.xxyy, step_h, offset0);
  float3 coords;

  coords.x = mad(metrics.x, mad(length_scale, search_length(tex2D(edges_map, stop.xy).rg, 0.0), 1.25), stop.x);
  coords.z = mad(-metrics.x, mad(length_scale, search_length(tex2D(edges_map, stop.zw).rg, 0.5), 1.25), stop.z);
  coords.y = offset1.y;

  float2 d = abs(round2(mad(metrics.zz, coords.xz, -pixcoord.xx)));
  float2 e;

  e.x = tex2D(edges_map, coords.xy).r;
  e.y = tex2D(edges_map, coords.zy + float2(metrics.x, 0)).r;
  float2 w = area_ortho(sqrt(d), e);

  return corner_h(w, float4(coords.x, uv.y, coords.z, uv.y), d);
}

float2 weights_v(float2 uv, float2 pixcoord, float4 offset0, float4 offset1, float4 step_v, float2 n) {
  float4 stop = mad(n.xxyy, step_v, offset1);
  float3 coords;

  coords.y = mad(metrics.y, mad(length_scale, search_length(tex2D(edges_map, stop.xy).gr, 0.0), 1.25), stop.y);
  coords.z = mad(-metrics.y, mad(length_scale, search_length(tex2D(edges_map, stop.zw).gr, 0.5), 1.25), stop.w);
  coords.x = offset0.x;

  float2 d = abs(round2(mad(metrics.ww, coords.yz, -pixcoord.yy)));
  float2 e;

  e.x = tex2D(edges_map, coords.xy).g;
  e.y = tex2D(edges_map, coords.xz + float2(0, metrics.y)).g;
  float2 w = area_ortho(sqrt(d), e);

  return corner_v(w, float4(uv.x, coords.y, uv.x, coords.z), d);
}

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float2 pixcoord = uv * metrics.zw;
  float4 offset0 = mad(metrics.xyxy, float4(-0.25, -0.125, 1.25, -0.125), uv.xyxy);
  float4 offset1 = mad(metrics.xyxy, float4(-0.125, -0.25, -0.125, 1.25), uv.xyxy);
  float4 step_h = metrics.xyxy * float4(-2, 0, 2, 0);
  float4 step_v = metrics.xyxy * float4(0, -2, 0, 2);
  float2 e = tex2D(edges_map, uv).rg;
  float4 n = 0;
  float4 walk_h = mad(steps - 2, step_h, offset0);
  float4 walk_v = mad(steps - 2, step_v, offset1);

  [unroll] for (int k = steps - 2; k >= 0; k--) {
    float c_left = saturate(dot(tex2D(edges_map, walk_h.xy).rgb, go_x));
    float c_right = saturate(dot(tex2D(edges_map, walk_h.zw).rgb, go_x));

    n.x = mad(n.x, c_left, c_left);
    n.y = mad(n.y, c_right, c_right);
    walk_h -= step_h;

    float c_up = saturate(dot(tex2D(edges_map, walk_v.xy).rgb, go_y));
    float c_down = saturate(dot(tex2D(edges_map, walk_v.zw).rgb, go_y));

    n.z = mad(n.z, c_up, c_up);
    n.w = mad(n.w, c_down, c_down);
    walk_v -= step_v;
  }

  float4 weights = 0;
  float2 h = weights_h(uv, pixcoord, offset0, offset1, step_h, n.xy);

  weights.rg = e.g > 0 ? h : 0;

  float2 v = weights_v(uv, pixcoord, offset0, offset1, step_v, n.zw);

  weights.ba = e.r > 0 ? v : 0;
  weights.a = 1 - weights.a;

  return weights;
}
