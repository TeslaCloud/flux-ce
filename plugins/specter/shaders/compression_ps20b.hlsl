// The screen pass of Specter's compression effect: the color noise, the sharpening halos and the
// blocks and banding of a small digital camera that records at a low bit rate, in that order, the
// order of its sensor, its processing and its encoder.
// s0: the screen copy ($basetexture), read through the sRGB conversion: linear
// s1: the blocks target ($texture1), read through the sRGB conversion: the mean of every block in
//     linear light, with the mean of the color noise over it (see compression_means_ps20b.hlsl)
// s2: the noise target ($texture2), read as stored: two numbers from 0 to 1 per lattice point
// c11: the noise lattice points per noise texel in u and v (xy), the noise lattice points across
//      the screen in u and v (zw)
// c12: the blocks across the screen in u and v (xy), the size of a texel of the blocks target in u
//      and v (zw)
// c13: how far the reads of the halos are, (u, v, u, -v): 1.5 pixels of a 1080p picture along both
//      diagonals
// c14: the strength of the halos (x) and of the color noise (y), the inverse of the step of the
//      quantizer (z), 1/2 minus the square of the floor of the quantizer over its step (w)
// c15: the step of the quantizer (x), the dead zone times the luma of the block plus the floor (y),
//      1 while there is compression (z)
// The alpha of the output is that of the screen copy, at least 1/255, so that no pixel of the
// screen is dropped: a pass is written nowhere its output alpha is 0. The material does not write
// alpha.
// Every feature is left out exactly when its strength is 0: the noise and the halos are multiplied
// by it, and a dead zone of 0 and a 0 in c15.z leave the pixel as it is.
//
// The order of operations, and the space of each step:
//  1. read the pixel and go to perceptual space, close to the code values of a recording;
//  2. the color noise (perceptual): the noise target read bilinearly between its lattice points,
//     three pixels of a 1080p picture apart, and divided by the square root of the sum of the
//     squared bilinear weights, so that its spread is the same at a lattice point and between them
//     and it shows no grid; added along the two chroma axes (see compression.h);
//  3. the halos (perceptual luminance): the luminance of the pixel minus the mean of four reads
//     1.5 pixels of a 1080p picture away along the diagonals, each read the mean of about 2 by 2
//     pixels, less a coring of 0.02, so that the fine texture and the grain are not raised and the
//     edges are: on a step edge a bright fringe on its bright side and a dark one on its dark side,
//     about two pixels wide, half the step times the strength at the edge;
//  4. the blocks (perceptual): the mean of the block of the pixel from the blocks target. The
//     luma L of the mean falls on the steps of the quantizer, which are uniform in
//     v = L * (L + 2 * e), e = 0.1, so that a step in L is the step of the quantizer over
//     2 * (L + e): 11 times coarser in black than in white, and the quantized luma is monotonic in
//     L; the mean moves by what the quantizing changes, in all three channels. The difference of
//     the pixel from the mean, per channel, loses a dead zone of one step at that luma: what is
//     within it of the mean becomes the quantized mean, what is beyond keeps the part beyond. A
//     flat block becomes one flat level, and a gradient a staircase of blocks and bands, while
//     detail that spans more than the dead zone is kept but for the dead zone; a dark block,
//     whose detail spans few code values under a coarse step, is flattened long before a bright
//     one. This is the dead zone of an encoder that drops the small differences inside a block,
//     taken per pixel from the mean of the block.
// Every square root is x * rsqrt(max(x, 1e-10)), which is 0 at 0 (see perceptual.h).

#include "compression.h"

sampler frame : register(s0);
sampler block_map : register(s1);
sampler noise_map : register(s2);
float4 noise_fit : register(c11);
float4 grid : register(c12);
float4 reach : register(c13);
float4 amounts : register(c14);
float4 quantizer : register(c15);

static const float halo_core = 0.02;
static const float step_floor = 0.1;

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float4 center = tex2D(frame, uv);
  float3 p = to_perceptual(center.rgb);

#ifndef NO_NOISE
  float2 stored = tex2D(noise_map, uv * noise_fit.xy).xy;
  float2 between = frac(mad(uv, noise_fit.zw, -0.5));
  float2 weights = mad(between, mad(between, 2, -2), 1);

  p = add_color_noise(p, mad(stored, 2, -1) * rsqrt(weights.x * weights.y), amounts.y);
#endif

#ifndef NO_HALO
  float4 around;
  float level = dot(center.rgb, luma_weights);

  around.x = dot(tex2D(frame, uv + reach.xy).rgb, luma_weights);
  around.y = dot(tex2D(frame, uv - reach.xy).rgb, luma_weights);
  around.z = dot(tex2D(frame, uv + reach.zw).rgb, luma_weights);
  around.w = dot(tex2D(frame, uv - reach.zw).rgb, luma_weights);
  around *= rsqrt(max(around, 1e-10));
  level *= rsqrt(max(level, 1e-10));

  float detail = level - dot(around, 0.25);

  p += (detail - clamp(detail, -halo_core, halo_core)) * amounts.x;
#endif

#ifndef NO_BLOCKS
  float2 cell = uv * grid.xy;
  float3 mean = to_perceptual(tex2D(block_map, (cell - frac(cell) + 0.5) * grid.zw).rgb);
  float lifted = dot(mean, luma_weights) + step_floor;
  float steps = mad(lifted * lifted, amounts.z, amounts.w);
  float quantized = mad(steps - frac(steps), quantizer.x, step_floor * step_floor);
  float zone = quantizer.y / lifted;

  p += (quantized * rsqrt(quantized) - lifted) * quantizer.z - clamp(p - mean, -zone, zone);
#endif

  return float4(to_linear(saturate(p)), max(center.a, 1.0 / 255));
}
