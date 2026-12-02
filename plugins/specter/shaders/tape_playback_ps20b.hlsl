// The playback pass of Specter's tape: the signal of the signal pass played back from tape onto
// the screen, in lines of two interleaved fields, with the noise, the dropouts, the head switching
// band and the tracking disturbance of the tape, inside a frame that may be 4:3.
// s0: the screen copy ($basetexture), read as it is stored ($linearread_basetexture)
// s1: the signal, half the screen per side ($texture1), read as it is stored
//     ($linearread_texture1)
// c11: the lines on the screen (x), the screen rows per line (y), 0.5 minus half the rows per line
//      (z), one over the lines (w)
// c12: half the width of the picture in u (x), the depth of the lines (y), how far the output is
//      mixed over the screen copy (z), one over the width of the soft end of a dropout in u (w)
// c13: the seed of the even field (x), twice the seed of the odd field minus that of the even (y),
//      the noise amplitude (z), the noise cells per unit of u (w)
// c14: the jitter of the lines in u (x), the chance of a dropout on a line (y), half the longest
//      dropout in u (z), the chance of a bright one (w)
// c15: v where the head switching band starts (x), one over its height in v (y), how far it moves
//      its lowest line in u (z), how much noise it adds at its lowest line (w)
// c16: the middle of the tracking band in v (x), one over its half height in v (y), how far it
//      shears the lines in u (z), how much noise it adds (w)
// The output is written as it is ($linearwrite) with an alpha of 1, so that every pixel of the
// screen is written, the black sides of a 4:3 frame included: a pass is written nowhere its output
// alpha is 0.
//
// Every step works in the space of the signal, gamma encoded as stored, in this order:
//  1. the line: the screen is cut into c11.x lines of c11.y whole rows, counted from the top; the
//     even and the odd lines are the two fields, and each line takes the seed of its own field, so
//     that a field's lines change while the other field's lines hold;
//  2. four random numbers per line from the line and its seed: the jitter, whether the line has a
//     dropout, where and how long it is, and the tearing of the bands;
//  3. the shift of the line: a jitter of c14.x, the head switching band at the bottom, moved by up
//     to c15.z at its lowest line, and the tracking band, which moves the lines near its middle by
//     up to c16.z; the line is read from the signal at its middle, shifted, and is black where the
//     shift takes it past the side of the picture by more than the span of the jitter (c14.x), so
//     that the jitter alone never blackens a column: a read just past the side of the screen
//     returns its edge texel, one past a side of the 4:3 frame the picture beyond it;
//  4. the noise: streaks along the line, cells of a random number joined smoothly, a random
//     offset of the cells of its own on every line; brightness and, at half the amplitude, color;
//     more of the brightness toward the bottom of the head switching band, and more of it with
//     bright specks in the tracking band;
//  5. the dropout: a dash of the line pulled to white or black, with soft ends;
//  6. the scan lines: each channel at level x of every row is multiplied by the darkening
//     1 - d * (1 - x) where the row falls in the last half of its line and by the brightening
//     sqrt(2 - darkening ^ 2) where it falls in the first half, d the depth, so that the squares
//     of the two, the light of the two halves in the perceptual space, average 1: a line keeps
//     its light, black and white keep their level and the lines show most in the dark and middle
//     tones; a row that the middle of its line crosses takes the two by the share of it on either
//     side, so that every line is the same at any number of rows;
//  7. the sides of the picture outside c12.x of the middle are black, cut straight on every line;
//  8. the screen copy is mixed toward the output by c12.z.
//
// The hash. A line has a whole number for its index, to which its seed adds a whole number of the
// field; a noise cell has a whole number along the line, to which the seed adds 0.618034 times its
// own. Four fractions of linear forms of the two, with constants below 0.1, are four lattices; four
// random numbers multiply three of them each, lifted away from 0, the first scaled by 150, and take
// the fraction. The lattices of the next cell are those of the cell plus the constants of x.
// Measured over a grid of 640 cells by 540 lines in float32, every number is uniform (mean 0.5,
// variance 1/12 to three digits), the correlation between neighbors along a line, across lines, on
// the diagonals, between numbers and between fields stays below 0.005, and the power spectrum has
// no peak above that of white noise. The largest value is below 512, which leaves 15 bits of a
// 24-bit mantissa below the point: on hardware that rounds differently, where a product lies within
// rounding of a whole number, its fraction may wrap to the other side of it and give another random
// number, as random as the first, which happens to at least one number in about 3350.

sampler frame : register(s0);
sampler signal : register(s1);
float4 lines : register(c11);
float4 frame_shape : register(c12);
float4 seeds : register(c13);
float4 dropouts : register(c14);
float4 head : register(c15);
float4 tracking : register(c16);

static const float4 hash_x = float4(0.0437, 0.0761, 0.0893, 0.0529);
static const float4 hash_y = float4(0.0583, 0.0947, 0.0659, 0.0811);
static const float golden = 0.618034;
static const float3 color_u = float3(0, -0.395, 2.032);
static const float3 color_v = float3(1.14, -0.581, 0);

float4 random4(float4 lattice) {
  float4 lifted = lattice + 0.6;

  return frac(mad(lattice, 150, 45) * lifted.yzwx * lifted.zwxy);
}

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float2 uv = i.uv;
  float scan = uv.y * lines.x;
  float phase = frac(scan);
  float row = scan - phase;
  float seed = mad(frac(row * 0.5), seeds.y, seeds.x);
  float origin = seed * golden;
  float4 across = (row + seed) * hash_y;
  float4 random = random4(frac(mad(origin - 1, hash_x, across)));
  float middle = (row + 0.5) * lines.w;

  float low = saturate((middle - head.x) * head.y);
  float band = saturate(1 - abs(middle - tracking.x) * tracking.y);
  float shift = dropouts.x * (random.x - 0.5) + (head.z * low + tracking.z * band) * (random.w + 0.5);
  float x = uv.x - shift;
  float3 rgb = tex2D(signal, float2(x, middle)).rgb;

  float cell = mad(x, seeds.w, random.x);
  float blend = frac(cell);
  float4 left = frac(mad(cell - blend + origin, hash_x, across));
  float4 noise = lerp(random4(left), random4(frac(left + hash_x)), blend * blend * mad(-2, blend, 3)) - 0.5;
  float amplitude = mad(band, tracking.w, mad(low, head.w, seeds.z));

  rgb += mad(noise.x, amplitude, mad(noise.y, color_u, noise.z * color_v) * (seeds.z * 0.5))
    + saturate(mad(noise.w, 4, -1)) * band * tracking.w;

  float dash = saturate(mad(dropouts.z, mad(random.w, 0.7, 0.3), -abs(x - random.z)) * frame_shape.w);
  float level = random.y < dropouts.w ? 1 : 0;

  rgb = lerp(rgb, level, random.y < dropouts.y ? dash : 0);

  rgb = saturate(rgb);

  float3 darkening = mad(frame_shape.y, rgb - 1, 1);
  float3 brightening = mad(-darkening, darkening, 2);

  brightening *= rsqrt(brightening);
  rgb = saturate(rgb * lerp(brightening, darkening, saturate(mad(phase, lines.y, lines.z))));
  rgb *= abs(x - 0.5) <= frame_shape.x + dropouts.x && abs(uv.x - 0.5) <= frame_shape.x;

  float3 screen = tex2D(frame, uv).rgb;

  return float4(lerp(screen, rgb, frame_shape.z), 1);
}
