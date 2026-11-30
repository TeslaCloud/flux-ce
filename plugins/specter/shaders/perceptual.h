// The perceptual space of Specter's shaders: the square root of linear light, a gamma of 2 that is
// close to the 8-bit encoding of the picture above its darkest tones. Contrast, saturation, the
// black point, the midtones, grain and haze are computed there; light (exposure, bloom, tints, the
// tone curve) is computed in linear space. The two conversions are exact inverses of each other
// for every value from 0 up, and 0 stays 0: the floor only keeps the reciprocal square root of 0
// finite, and 0 times it is 0.

static const float3 luma_weights = float3(0.2126, 0.7152, 0.0722);

float3 to_perceptual(float3 rgb) {
  return rgb * rsqrt(max(rgb, 1e-10));
}

float3 to_linear(float3 rgb) {
  return rgb * rgb;
}
