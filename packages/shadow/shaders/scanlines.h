// Horizontal scanlines blended over a color. The lines lie params.x units apart, centered
// halfway between two multiples of the spacing once y is moved back by the phase, so a phase
// that grows with time moves them down. Each line is half the spacing wide with smooth edges
// and blends rgb towards color by params.z at its center.
// params: x = spacing, y = phase (units, already wrapped by Lua), z = intensity, w unused
// An intensity of 0 returns rgb unchanged, whatever the spacing (0 included).

float3 scanlines(float3 rgb, float y, float4 params, float3 color) {
  float line_weight = saturate(1 - 4 * abs(frac((y - params.y) / max(params.x, 0.001)) - 0.5));

  return lerp(rgb, color, params.z * line_weight * line_weight * (3 - 2 * line_weight));
}
