// The signal pass of Specter's tape: the picture as the analog video signal carries it, drawn into
// the 'signal' target, half the screen per side. The brightness keeps little horizontal detail,
// the color far less and sits off its outlines, and bright parts leave a trail to their right.
// s0: the screen copy ($basetexture), read as it is stored ($linearread_basetexture): gamma
//     encoded, the space of a video signal; read on screens of up to 1080 lines
// With AVERAGE defined (tape_signal_average_ps20b.hlsl), the taps read s1 in its place:
// s1: the 'average' target, half the screen per side ($texture1), read as it is stored
//     ($linearread_texture1): the screen copy averaged over each step of the taps by the average
//     pass (tape_average_ps20b.hlsl); read on screens of more than 1080 lines
// c11: how far apart the taps are in u, two pixels of a 1080p picture (x), 0 (y), the brightness
//      above which a part trails (z), what the weights of the trail grow by from four taps to the
//      next (w)
// c12: the positions of the first four taps relative to the center of the color, over the reach
//      of the color's kernel (xyzw)
// c13: how far four taps move them (x), one over the sum of the color's weights (y), the strength
//      of the trail (z), the weight of the brightness at the pixel (w)
// c14: the weights of the trail for the first four taps, of a series whose sum is 1 (xyzw)
// c15: the weights of the brightness one and two taps away (xy)
// The output is written as it is ($linearwrite) with an alpha of 1, so that every texel of the
// target is written: a pass is written nowhere its output alpha is 0.
//
// Forty taps on the line of the pixel, 20 to its left and 19 to its right with the pixel itself,
// two pixels of a 1080p picture apart. At 1080p each lies on the corner of four screen pixels, so
// that a bilinear read averages them and the taps together cover the line without a gap; on fewer
// lines the taps are closer than two pixels and still cover it. On more lines they are further
// apart than one read reaches in the screen copy, so they read the average, where each texel holds
// the mean of the line around it over a step's width, at most four screen pixels: at 2160p a tap
// lands on a texel center whose mean covers the four pixels of its step, and between 1080 and 2160
// lines a tap between two texel centers mixes two such means, so that every pixel of a line counts
// up to 2160 lines. Above 2160 lines a mean covers only part of a step, so that the pixels of a
// line do not weigh alike and fine detail can come through the signal. In the space of the signal:
//  1. the brightness is the luma of the taps up to two away, weighted by c13.w and c15.xy;
//  2. the color is the sum of every tap weighted by (1 - t * t) ^ 2, t the position of the tap
//     relative to the center of the color over the reach of the kernel (0 past it); t grows by
//     c13.x from four taps to the next, so five numbers give the kernel any width and offset;
//  3. the trail: every tap to the left is raised channel by channel to at least the threshold and
//     the taps are averaged with weights that decay away from the pixel by c11.w every four taps;
//     where the luma of that average is above the luma of the pixel raised the same way, the
//     difference times the strength is the trail. So a bright part trails into what is darker to
//     its right, and the inside of a bright area, as bright as what lies to its left, gets none;
//  4. the output is the luma of step 1 plus the trail, with the color difference of step 2 (its
//     color minus its own luma).
// Luma is 0.299 red, 0.587 green and 0.114 blue of the encoded signal.
// The coordinates of one tap are those of the last plus c11, whose y is 0, so that no tap takes a
// literal of its own (ps_2_b has 32 constant registers; see the build script of Shadow) and moving
// them costs one instruction.

#ifdef AVERAGE
sampler frame : register(s1);
#else
sampler frame : register(s0);
#endif
float4 taps : register(c11);
float4 bleed : register(c12);
float4 spread : register(c13);
float4 trail : register(c14);
float4 detail : register(c15);

static const float3 luma = float3(0.299, 0.587, 0.114);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float4 at = mad(taps, -20, i.uv.xyxy);
  float4 position = bleed;
  float4 trail_weights = trail;
  float3 color = 0;
  float3 bright = 0;
  float3 glow = 0;
  float3 own = 0;

  [unroll] for (int group = 0; group < 10; group++) {
    float4 weights = saturate(mad(-position, position, 1));

    weights *= weights;

    [unroll] for (int lane = 0; lane < 4; lane++) {
      int k = group * 4 + lane - 20;
      float3 rgb = tex2D(frame, at.xy).rgb;

      color = mad(rgb, weights[lane], color);

      if (k < 0) {
        glow = mad(max(rgb, taps.z), trail_weights[lane], glow);
      }

      if (k == 0) {
        own = max(rgb, taps.z);
        bright = mad(rgb, spread.w, bright);
      } else if (k == -1 || k == 1) {
        bright = mad(rgb, detail.x, bright);
      } else if (k == -2 || k == 2) {
        bright = mad(rgb, detail.y, bright);
      }

      at += taps;
    }

    if (group < 5) {
      trail_weights *= taps.w;
    }

    position += spread.x;
  }

  float3 colored = color * spread.y;
  float shift = mad(max(dot(glow - own, luma), 0), spread.z, dot(bright - colored, luma));

  return float4(saturate(colored + shift), 1);
}
