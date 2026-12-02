// The field pass of Specter's compression effect: draws the field of color noise of the current
// phase into the 'noise' target, one value of two numbers from 0 to 1 per lattice point of the
// noise and texel of the target, from the top left texel, stored as they are ($linearwrite). The
// other passes read the target as stored and interpolate it bilinearly, so that the noise forms
// smooth blotches a few pixels across.
// c11: the size of the target in texels (xy), the phase (z)
// The output alpha is 1, so that every texel of the target is written: a pass is written nowhere
// its output alpha is 0. The material does not write alpha.
//
// The hash. A texel has whole coordinates, moved by the phase between frames of the noise. Four
// fractions of linear forms of them, x * a + y * b with constants below 0.1, are four lattices:
// each steps by a constant from one texel to the next, so each alone is a regular pattern. A
// channel multiplies three of them, each lifted away from 0, and scales the first by 150: the
// product is a polynomial of the three with a slope that changes with every one of them, and its
// fraction moves by an unrelated amount from one texel to the next, so the regular steps of the
// lattices do not survive. The constants are chosen so that no offset within 640 texels brings all
// three lattices of a channel back within 0.0078 of where they were, and the two channels take two
// different triples of the four; none of them is one of the grain's of the grade. Measured on 256
// frames of the 640 by 360 lattice of a 1080p screen, each channel is uniform (mean 0.5 and
// variance 1/12 to four digits) and the correlation between neighbors in x, y and on both
// diagonals, between frames and between the channels stays below 0.001. The largest value is below
// 512 (the lattices below 320 at 1920 texels across and a phase of 512, the product below 500),
// which leaves 15 bits of a 24-bit mantissa below the point: where hardware rounds differently, the
// noise moves by less than 0.01 of its range, except where the product of a channel lies within
// rounding of a whole number, as it does in one texel in 40 to 50: there its fraction may wrap to
// the other side of it, a change of half the range or more, and give the texel another random
// value, as random as the one it replaces, which happens in one texel in 600 to 1300.

float4 field : register(c11);

static const float4 phase_step = float4(1, 0.618034, 0, 1);
static const float4 noise_x = float4(0.0405, 0.0763, 0.0531, 0.0847);
static const float4 noise_y = float4(0.0931, 0.0624, 0.0345, 0.0801);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float2 cell = i.uv * field.xy;
  float2 at = cell - frac(cell) + field.z * phase_step.xy;
  float4 lattice = frac(at.x * noise_x + at.y * noise_y);
  float4 lifted = lattice + 0.6;

  return float4(frac(mad(lattice.xy, 150, 45) * lifted.yz * lifted.zw), phase_step.zw);
}
