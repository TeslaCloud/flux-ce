// The underwater picture of Specter: a slow wobbling refraction, a soft blur from nine reads, the
// light the water absorbs, a loss of saturation and contrast toward the color of the water, and a
// faint shimmer of caustics in the bright parts. The refraction and the blur work without the
// rest: with the submersion at 0 the picture wobbles and blurs and keeps its colors.
// s0: the screen copy ($basetexture), read through the sRGB conversion: linear
// c11: submersion, 0 to 1 (x), phase of the motion, 0 to 1 over one period (y), how far the
//      wobble shifts the picture in u and v (zw)
// c12: scale of the picture about its center in u and v (xy), how far the blur reaches in u and v
//      (zw)
// c13: the light the water passes per channel, its strongest channel 1: the square root of the
//      ratios of the channels of the water color in linear light (xyz), the aspect ratio (w)
// c14: the color of the water in perceptual space (xyz)
// Lua scales the picture toward its center by the reach of the wobble and of the blur plus half a
// texel, so that every read stays inside the picture; with nothing to reach the scale is 1.
// The alpha of the output is that of the middle read, at the displaced position, not that of the
// pixel, and at least 1/255, so that no pixel of the screen is dropped: a pass is written nowhere its
// output alpha is 0. The material does not write alpha. The max that lifts it takes all four
// lanes, one instruction less than a max of the alpha alone, and keeps the color, which is never
// negative.
//
// The order of operations, and the space of each step:
//  1. shift the reading position by the wobble, two smooth waves per axis (uv);
//  2. read nine times around it, weighted toward the middle (linear);
//  3. pass the light the water passes (linear);
//  4. pull the colors toward their luminance, then everything toward the color of the water, which
//     lifts the blacks and dims the whites, by the submersion (perceptual);
//  5. add the caustics, by the submersion and the square of the luminance (perceptual).
// The wave of each motion has a whole number of cycles per period of the phase, so that the
// phase wraps without a jump.
// The position relative to the center is 0.5 - uv times the negated scale, which is exact, so
// that the 0.5 it subtracts and the 0.5 it adds share one constant register (ps_2_b has 32; see
// the build script of Shadow).

#include "perceptual.h"

sampler frame : register(s0);
float4 water : register(c11);
float4 fit : register(c12);
float4 absorb : register(c13);
float4 haze : register(c14);

static const float desaturation = 0.55;
static const float murk = 0.3;
static const float caustics = 0.06;

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 wave(float4 x) {
  float4 t = frac(x) * 2 - 1;

  return t * (1 - abs(t)) * 4;
}

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float phase = water.y;
  float4 motion = wave(uv.yyxx * float4(2.3, 3.7, 1.9, 3.1) + phase * float4(29, -37, 31, -41));
  float2 at = mad(0.5 - uv, -fit.xy, 0.5) + float2(mad(motion.y, 0.5, motion.x), mad(motion.w, 0.5, motion.z))
    * (water.zw * (2.0 / 3));
  float2 near = fit.zw * 0.5;
  float2 far = fit.zw * 0.7;
  float4 middle = tex2D(frame, at);
  float3 rgb = middle.rgb * 0.2
    + (tex2D(frame, at + float2(near.x, 0)).rgb + tex2D(frame, at - float2(near.x, 0)).rgb
      + tex2D(frame, at + float2(0, near.y)).rgb + tex2D(frame, at - float2(0, near.y)).rgb) * 0.12
    + (tex2D(frame, at + far).rgb + tex2D(frame, at - far).rgb
      + tex2D(frame, at + float2(far.x, -far.y)).rgb + tex2D(frame, at + float2(-far.x, far.y)).rgb) * 0.08;
  float submerged = water.x;
  float3 p = to_perceptual(rgb * mad(submerged, absorb.rgb - 1, 1));
  float luma = dot(p, luma_weights);

  p = lerp(p, luma, submerged * desaturation);
  p = lerp(p, haze.rgb, submerged * murk);

  float2 square_uv = float2(uv.x * absorb.w, uv.y);
  float4 ripple = wave(square_uv.xyxy * float4(7, 7, 11, 11) + phase * float4(23, -19, -17, 13));

  p += submerged * caustics * ripple.x * ripple.y * ripple.z * ripple.w * luma * luma;

  return max(float4(to_linear(saturate(p)), middle.a), float4(0, 0, 0, 1.0 / 255));
}
