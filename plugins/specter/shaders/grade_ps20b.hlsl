// The grade of Specter: one full-screen pass that turns the screen copy into the graded picture.
// s0: the screen copy ($basetexture), read through the sRGB conversion: linear
// s1: the blurred bright parts of the screen, a quarter of its size ($texture1), linear
// c11: gain per channel, linear (2 ^ exposure times 1 + multiply color) (xyz), saturation (w)
// c12: shadow tint minus 1 (xyz), contrast scale with the black point folded in (w)
// c13: highlight tint minus 1 (xyz), contrast offset with the black point folded in (w)
// c14: added color, perceptual (add color plus brightness) (xyz), midtones (w)
// c15: shoulder strength (x), shoulder start, linear (y), chromatic aberration: how far red and
//      blue are scaled from the center (z), bloom strength (w)
// c16: grain amplitude (x), grain phase (y), grain cells per unit of u and of v (zw)
// c17: sharpening strength (x), how far the four neighbors are in u and v (yz): one pixel of a
//      1080p picture, at least one texel, 0 (w), so that yw and wz are the offsets along u and v
// c18: vignette strength (x), vignette offset (y), vignette scale of u and v (zw)
// With EDGE defined (grade_edge_ps20b.hlsl), c11 to c14 and c15.xyw and c16.xyz are the same, and:
// c15.z: the chromatic aberration scale over 1 - s / sqrt(2), s its start radius, so that the
//      corners get the scale of the full variant
// c16.w: c15.z times s / 2; the grain cells per unit of v are 1080
// c17: sharpening strength (x), how far the neighbors are in grain cells (y): max(1, 1080 / height),
//      vignette strength (z), vignette spread per squared grain cell (w)
// c18: edge tint color, perceptual, over 1.5 (xyz), six times the edge tint strength (w)
// The alpha of the output is that of the screen copy, at least 1/255, so that no pixel of the screen
// is dropped: a pass is written nowhere its output alpha is 0. The material does not write alpha.
// Every feature is neutral when its constants are 0 except the gain, the tints, the contrast and
// the saturation, which Lua always sends; c17 and c18 hold sharpening and the vignette (and the
// edge tint in the edge variant), so a register that does not arrive leaves them out.
//
// The order of operations, and the space of each step:
//  1. sample: green at the pixel, red and blue at positions scaled toward and away from the
//     center (chromatic aberration), the four neighbors for the sharpening detail (linear);
//  2. add the bloom, which is light, before anything scales or curves it (linear);
//  3. multiply by the gain: exposure and the multiply color (linear);
//  4. tint the shadows and the highlights, weighted by the perceptual luminance (linear);
//  5. darken toward the corners with the vignette, the light the lens loses (linear);
//  6. roll the highlights off with the shoulder of the tone curve, so that bloom and exposure
//     above white compress instead of clipping (linear): above the start s, x loses
//     k * d * d / ((1 - s) * (2 - s) + d), d = x - s; at strength k = 1 the slope stays
//     continuous at the start and twice white comes out white;
//  7. add the sharpening detail, the black point and contrast, the midtones, the saturation and
//     the added color (perceptual);
//  8. add the grain last, so that nothing scales it and it lies on the final tones the way a
//     sensor's noise does (perceptual).
// With LEAN defined (grade_lean_ps20b.hlsl), steps 1 and 2 read the pixel alone and steps 5, 7
// (sharpening) and 8 are left out: one texture read, and c15.zw, c16, c17 and c18 are not read.
// With EDGE defined, the screen geometry comes from the grain cells, a pixel of a 1080p picture, and
// three steps change. Let q = 4 * |uv - 1/2|^2, 1 at the middle of every side and 2 at the corners:
//  1. the chromatic aberration scale is m = max(c15.z - c16.w / |uv - 1/2|, 0) = c15.z * max(1 -
//     s / sqrt(q), 0): 0 inside the ellipse q = s * s, which has the shape of the screen, that of
//     the full variant at the corners, and exactly c15.z when s is 0. With k = saturate(c18.w),
//     six times the edge tint strength, steps 2 to 7 grade lerp(shifted, pixel, k), shifted being
//     the red and blue samples with the green of the pixel, and k times what the samples change in
//     perceptual levels (the fringes) is added after the edge tint. At k = 0 that is the full
//     variant, so the switch between the two shows no step; from k = 1, an edge tint of 1/6, the
//     pixel itself is graded and neither the saturation nor the tint weakens the fringes;
//  5. the vignette is that of the full variant, from the distance to the center in grain cells;
//  7. last, the picture is mixed toward the edge tint color times (2 * luma + 1) / 3 (a third of it
//     in black, all of it in white, so that the edges keep their detail) by 1 - 2 ^ (-2 * w * e * e),
//     w the edge tint strength (c18.w / 6) and e = saturate((q - 1/4) / (3/4)): 0 inside the
//     ellipse q = 1/4, half the way to the middle of every side, which holds the middle third of the
//     screen (its corners are at q = 2/9), and 1 from the middle of every side outward. At w = 1 the
//     edges are three quarters of the way to the tint; for small amounts the mix grows in
//     proportion to w, and toward 1 it saturates smoothly. The tint comes after the saturation of
//     the look, so a gray picture keeps it red, and before the grain, which lies on it as on
//     everything.
// Every square root is x * rsqrt(max(x, 1e-10)), which is 0 at 0 (see perceptual.h).
//
// Constant registers: ps_2_b has c0 to c31, the uniforms take c11 to c18, and the compiler gives
// every literal a def register of its own unless an earlier def holds the same value in as many
// lanes (Shadow's build fails above c31). So the grain is computed first: its 0.5 of three lanes
// then serves the positions, and its phase step, a vector of four kept in a local so that the
// multiply reads it whole, holds every scalar 1 and, in its spare lanes, the -3 and 2 of the
// shoulder. Signs are flipped where that spares a negated literal (the position relative to the
// center, the sharpening limit, the grain, the rim of the edge tint), which changes no result:
// negation is exact. The shoulder takes its excess as max(x, s) - s, which equals max(x - s, 0) and
// needs no 0. The edge variant takes the pixel to perceptual levels first, so that the floor of
// its square roots has a def of three lanes that the narrower floors share, takes the corners of
// the vignette from half the grain cells, so that the 0.5 of the positions serves, and scales
// c18.w, six times the edge tint strength, by the 1/3 of the grain.
//
// The grain hash. A grain cell has whole coordinates, moved by the phase between grain frames.
// Four fractions of linear forms of them, x * a + y * b with constants below 0.1, are four
// lattices: each steps by a constant from one cell to the next, so each alone is a regular
// pattern. A channel multiplies three of them, each lifted away from 0, and scales the first by
// 150: the product is a polynomial of the three with a slope that changes with every one of
// them, and its fraction moves by an unrelated amount from one cell to the next, so the regular
// steps of the lattices do not survive. Two lattices would come back together at offsets of a
// few hundred cells; the constants are chosen so that no offset within 640 cells brings all
// three of a channel back within 0.007 of where they were, and the three channels take three
// different triples of the four. Measured on 256 frames of a 1920 by 1080 grid, each channel is
// uniform (mean 0.5 and variance 1/12 to four digits), and the correlation between neighbors in
// x, y and on both diagonals, between frames and between channels stays below 0.01. The largest
// value is below 512 (the lattices below 370 at 2560 cells across, the product below 500), which
// leaves 15 bits of a 24-bit mantissa below the point: on hardware that rounds differently the
// noise moves by less than 0.01 of its range, a quarter of that after the grain amplitude, except
// in about one cell in 6000, where a lattice lies within rounding of a whole number, wraps to the
// other side of it and gives the cell another random value. That is harmless: the value it takes
// instead is as random as the one it replaces, so the grain stays uniform and only that cell
// differs from one machine to another.

#include "perceptual.h"

sampler frame : register(s0);
float4 gain : register(c11);
float4 shadow_tint : register(c12);
float4 highlight_tint : register(c13);
float4 offset : register(c14);
float4 tone : register(c15);

#ifndef LEAN
sampler bloom_map : register(s1);
float4 grain : register(c16);
float4 sharpening : register(c17);
#ifdef EDGE
float4 edge_tint : register(c18);

static const float reference_height = 1080;
static const float edge_start = 0.25;
static const float edge_spread = 4 / (1 - edge_start);
static const float edge_offset = edge_start / (1 - edge_start);
static const float edge_strength = 1.0 / 3;
#else
float4 vignette : register(c18);
#endif

static const float sharpen_limit = 0.03;
static const float grain_chroma = 0.3;
static const float grain_highlights = 0.65;
static const float grain_edge = 8;

static const float4 phase_step = float4(1, 0.618034, -3, 2);
static const float4 grain_x = float4(0.0386, 0.0748, 0.0885, 0.0547);
static const float4 grain_y = float4(0.0575, 0.0987, 0.0671, 0.0493);

float3 grain_noise(float2 cell) {
  float4 lattice = frac(cell.x * grain_x + cell.y * grain_y);
  float4 lifted = lattice + 0.6;

  return frac(mad(lattice.xyz, 150, 45) * lifted.yzw * lifted.zwx);
}
#endif

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float4 center = tex2D(frame, uv);

#ifdef LEAN
  float3 rgb = center.rgb * gain.rgb;
#else
#ifdef EDGE
  float2 cells = float2(grain.z, reference_height);
  float2 cell = uv * cells;
#else
  float2 cell = uv * grain.zw;
#endif
  float4 phase = grain.y * phase_step;
  float3 noise = grain_noise(cell - frac(cell) + phase.xy);
  float common = dot(noise, 1.0 / 3);
  float3 inverted_grain = 0.5 - mad(grain_chroma, noise - common, common);
  float2 to_center = 0.5 - uv;
#ifdef EDGE
  float3 perceptual_center = to_perceptual(center.rgb);
  float reach = dot(to_center, to_center);
  float split = max(mad(-grain.w, rsqrt(max(reach, 1e-10)), tone.z), 0);
  float2 texel = sharpening.y / cells;
  float2 across = float2(texel.x, 0);
  float2 along = float2(0, texel.y);
#else
  float split = tone.z;
  float2 across = sharpening.yw;
  float2 along = sharpening.wz;
#endif
  float red = tex2D(frame, mad(to_center, -(1 - split), 0.5)).r;
  float blue = tex2D(frame, saturate(mad(to_center, -(1 + split), 0.5))).b;
  float3 around = tex2D(frame, uv + across).rgb + tex2D(frame, uv - across).rgb
    + tex2D(frame, uv + along).rgb + tex2D(frame, uv - along).rgb;
  float2 levels = float2(dot(center.rgb, luma_weights), dot(around, luma_weights * 0.25));

  levels *= rsqrt(max(levels, 1e-10));

  float negated_detail = min((levels.y - levels.x) * sharpening.x, sharpen_limit);
  float detail = min(-negated_detail, sharpen_limit);
#ifdef EDGE
  float3 shifted = float3(red, center.g, blue);
  float raw = saturate(edge_tint.w);
  float3 fringe = (to_perceptual(shifted) - perceptual_center) * raw;
  float3 rgb = (lerp(shifted, center.rgb, raw) + tex2D(bloom_map, uv).rgb * tone.w) * gain.rgb;
#else
  float3 rgb = (float3(red, center.g, blue) + tex2D(bloom_map, uv).rgb * tone.w) * gain.rgb;
#endif
#endif

  float level = dot(rgb, luma_weights);

  level = saturate(level * rsqrt(max(level, 1e-10)));
  float dark = 1 - level;

  rgb *= mad(shadow_tint.rgb, dark * dark, 1) * mad(highlight_tint.rgb, level * level, 1);

#ifdef EDGE
  float2 pixels = to_center * cells;
  float2 half_cells = cells * 0.5;
  float falloff = saturate(mad(dot(pixels, pixels) - dot(half_cells, half_cells), sharpening.w, 1));

  rgb *= 1 - sharpening.z * falloff * falloff;
#elif !defined(LEAN)
  float2 corner = to_center * vignette.zw;
  float falloff = saturate(dot(corner, corner) + vignette.y);

  rgb *= 1 - vignette.x * falloff * falloff;
#endif

  float3 over = max(rgb, tone.y) - tone.y;

  rgb -= tone.x * over * over / (mad(tone.y, tone.y - 3, 2) + over);

  float3 p = to_perceptual(rgb);

#ifndef LEAN
  p += detail;
#endif

  p = saturate(mad(p, shadow_tint.w, highlight_tint.w));
  p = mad(offset.w, p - p * p, p);

  float luma = dot(p, luma_weights);

  p = mad(gain.w, p - luma, luma) + offset.rgb;

#ifdef EDGE
  float rim = saturate(-mad(reach, -edge_spread, edge_offset));

  p = lerp(p, edge_tint.rgb * (luma + 0.5), 1 - exp2(-edge_tint.w * edge_strength * rim * rim)) + fringe;
#endif

#ifndef LEAN
  float2 scaled = luma * float2(grain_highlights, grain_edge);
  float envelope = grain.x * (1 - scaled.x) * saturate(scaled.y) * saturate(grain_edge - scaled.y);

  p -= inverted_grain * envelope;
#endif

  return float4(to_linear(saturate(p)), max(center.a, 1.0 / 255));
}
