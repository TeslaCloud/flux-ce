// The average pass of Specter's tape on screens of more than 1080 lines: the screen copy averaged
// along each line over the step of the taps of the signal pass, drawn into the 'average' target,
// half the screen per side, which the signal pass reads in place of the screen copy.
// s0: the screen copy ($basetexture), read as it is stored ($linearread_basetexture)
// c11: how far the two reads lie to either side of the texel center in u (x), 0 (y)
// The output is written as it is ($linearwrite) with an alpha of 1, so that every texel of the
// target is written: a pass is written nowhere its output alpha is 0.
//
// A texel of the target lies on the corner of four screen pixels, two of its row and two of the
// next. Its value is the mean of two bilinear reads in its rows, d to its left and d to its right
// (c11.x). Each read mixes two pixels of a row, the one next to the corner fully and the one
// beyond it in part, so that the two reads together weigh the line as a box centered on the
// corner: of width w = 2 + 2a pixels for d = 1.5 - 1 / (1 + a), from 2 pixels at d = 0.5 to 4 at
// d = 1, the corners of the pixels to either side. Lua sends the d that makes w the step of the
// taps of the signal pass, two pixels of a 1080p picture: 2.67 pixels at 1440p, 4 at 2160p, and 4
// beyond, where a box of 4 pixels covers part of the step.

sampler frame : register(s0);
float4 reach : register(c11);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float3 rgb = tex2D(frame, i.uv - reach.xy).rgb + tex2D(frame, i.uv + reach.xy).rgb;

  return float4(rgb * 0.5, 1);
}
