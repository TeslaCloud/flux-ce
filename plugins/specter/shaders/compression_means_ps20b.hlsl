// The means pass of Specter's compression effect: draws, for every block of the picture, its mean
// color with the mean of the color noise over it into the 'blocks' target, one texel per block from
// the top left texel; the texels past the last block are drawn too and never read. A block is 8
// pixels of a 1080p picture square, 1/135 of the height of the screen at any resolution, on a grid
// that starts at the top left corner of the screen.
// s0: the screen copy ($basetexture), read through the sRGB conversion: linear
// s1: the noise of the frame, two numbers from 0 to 1 per lattice point ($texture1), read as stored
// c11: the target texels per block in u and v (xy), the noise lattice points per noise texel in u
//      and v (zw)
// c12: from the center of a block to its first read, -3/8 of a block in u and v (xy), and from one
//      read to the next in a row, a quarter of a block in u, 0 (zw)
// c13: from the last read of a row to the first of the next, -3/4 of a block in u and a quarter of
//      a block in v (xy)
// c14: a quarter of a block in u and v in the texture coordinates of the noise, (u, v, u, -v)
// c15: the strength of the color noise (x)
//
// Sixteen reads, on a 4 by 4 grid over the block, average its color in linear light: at 1080p each
// lies on the corner of four texels, so that together they average the 64 pixels of the block, and
// at another resolution they sample it evenly. Four reads of the noise, at the middle of each
// quarter of the block, average the noise over it, which is added to the mean in perceptual space
// (see compression.h). The output is the mean in linear light, written through the sRGB
// conversion, with an alpha of 1, so that every texel is written: a pass is written nowhere its
// output alpha is 0. The material does not write alpha.

#include "compression.h"

sampler frame : register(s0);
sampler noise_map : register(s1);
float4 fit : register(c11);
float4 walk : register(c12);
float4 back : register(c13);
float4 quarters : register(c14);
float4 noise_strength : register(c15);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float3 read_row(inout float2 at) {
  float3 a = tex2D(frame, at).rgb;

  at += walk.zw;

  float3 b = tex2D(frame, at).rgb;

  at += walk.zw;

  float3 c = tex2D(frame, at).rgb;

  at += walk.zw;

  float3 d = tex2D(frame, at).rgb;

  at += back.xy;

  return a + b + c + d;
}

float4 main(PS_INPUT i) : COLOR {
  float2 center = i.uv * fit.xy;
  float2 at = center + walk.xy;
  float3 sum = read_row(at);

  sum += read_row(at);
  sum += read_row(at);
  sum += read_row(at);

  float2 noise_at = center * fit.zw;
  float2 noise = (tex2D(noise_map, noise_at + quarters.xy).xy + tex2D(noise_map, noise_at - quarters.xy).xy
    + tex2D(noise_map, noise_at + quarters.zw).xy + tex2D(noise_map, noise_at - quarters.zw).xy) * 0.5 - 1;
  float3 mean = add_color_noise(to_perceptual(sum * (1.0 / 16)), noise, noise_strength.x);

  return float4(to_linear(saturate(mean)), 1);
}
