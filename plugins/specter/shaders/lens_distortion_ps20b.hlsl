// The lens distortion of Specter: the picture redrawn as a very wide lens draws it, straight lines
// bowing outward from the center, with the light the corners of such a lens lose and the dark
// rounded corners of its image circle.
// s0: the screen copy ($basetexture), read through the sRGB conversion: linear
// c11: the size of the screen over its half diagonal, w / r and h / r (xy), the numerator of the
//      sampling, a0 and a1 (zw)
// c12: the denominator of the sampling, b1 (x), the radial offset over the half diagonal, d (y),
//      the squared tangent of the angle of the corners, t (z), the falloff, f (w)
// c13: the squared radius of the image circle where it is black, e (x), and 1 over the difference
//      of the squared radii between which it darkens, k (y); 2 and 1 show none
// Let n be the distance of the pixel from the center of the screen over the half diagonal r, in
// pixels, so that the mapping is round at every aspect ratio, and q = n * n, 1 at the corners. The
// pixel reads the screen copy at the center plus its own offset from the center times
//   g = (a0 + a1 * q) / (1 + b1 * q) + d / n,
// the first term the radius in the screen copy of what the lens shows at n, over n: tan(b * n) /
// tan(b), b the field angle of the corners, with the tangent taken from its Pade approximant and
// scaled so that the corners read the corners (lib/cl_lens_distortion.lua has the derivation), and
// d / n a radial offset of a fraction of a pixel that makes the pixels next to the center read
// their own texel. A pixel that reads radius m = n * g is lit by
//   l = 1 + f * (1 / (1 + t * m * m) ^ 2 - 1),
// the fourth power of the cosine of its field angle, whose tangent is m times that of the corners,
// mixed in by f, and darkened by the image circle by the smooth step of saturate((e - q) * k).
// With f at 0 and c13 at 2 and 1 the light is exactly 1.
// The alpha of the output is that of the texel read, at least 1/255, so that no pixel of the
// screen is dropped: a pass is written nowhere its output alpha is 0. The material does not write
// alpha. The max that lifts it takes all four lanes and keeps the color, which is never negative.
// The position relative to the center is 0.5 - uv times the negated factor, which is exact, so that
// the 0.5 it subtracts and the 0.5 it adds share one constant register.

sampler frame : register(s0);
float4 shape : register(c11);
float4 lens : register(c12);
float4 circle : register(c13);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float2 offset = 0.5 - i.uv;
  float2 scaled = offset * shape.xy;
  float q = dot(scaled, scaled);
  float g = mad(q, shape.w, shape.z) / mad(q, lens.x, 1) + lens.y * rsqrt(max(q, 1e-10));
  float4 texel = tex2D(frame, mad(offset, -g, 0.5));
  float cosine_squared = 1 / mad(q * g * g, lens.z, 1);
  float lit = mad(lens.w, cosine_squared * cosine_squared - 1, 1);
  float rim = saturate((circle.x - q) * circle.y);
  float light = lit * rim * rim * (3 - 2 * rim);

  return max(float4(texel.rgb * light, texel.a), float4(0, 0, 0, 1.0 / 255));
}
