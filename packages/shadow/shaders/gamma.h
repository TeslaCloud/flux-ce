// Turns a color as the surface library takes it (gamma encoded, 0 to 1) into the linear color
// that the sRGB write of the frame buffer expects, with the power of 2.2 that stock draws apply
// to their draw color. Alpha is never converted. The floor keeps the logarithm the power is
// computed with away from 0; its result rounds to black.

float3 gamma_to_linear(float3 rgb) {
  return pow(max(rgb, 0.0001), 2.2);
}
