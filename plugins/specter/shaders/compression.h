// Shared by the passes of Specter's compression effect: the color noise of a small digital camera,
// added in perceptual space to a pixel by the screen pass and to the mean of a block by the blocks
// pass, so that a block the encoder flattens keeps the mean of the noise over it.
//
// The noise is chroma alone: two numbers per pixel, each from -1 to 1 (up to 2 where the screen
// pass evens out its bilinear read), move the color along the two axes of the color difference
// signals of video, red and blue, each with the green that keeps the perceptual luminance as it
// is (the luma weights times the axis are 0). Its amount is the strength times the square of
// 1 - luma / 0.6, strongest in black and gone from a perceptual luminance of 0.6 up, and never more
// than half the room the pixel has: the lowest channel and 1 minus the highest. So no channel of a
// pixel is ever pushed below 0 or above 1, the noise is never clipped, and its mean stays 0 in
// perceptual space whatever the picture: it never tints it.

#include "perceptual.h"

static const float noise_fade = 1 / 0.6;
static const float3 red_axis = float3(1, -0.2126 / 0.7152, 0);
static const float3 blue_axis = float3(0, -0.0722 / 0.7152, 1);

float3 add_color_noise(float3 p, float2 noise, float strength) {
  float fade = saturate(1 - dot(p, luma_weights) * noise_fade);
  float3 room = min(p, 1 - p);
  float2 amount = min(strength * fade * fade, min(min(room.r, room.g), room.b) * 0.5) * noise;

  return mad(amount.y, blue_axis, mad(amount.x, red_axis, p));
}
