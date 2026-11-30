// Signed distance to a rounded box centered at the origin, negative inside, in the units of
// the 2D context the box is drawn in. corners holds the radius of the top left, top right,
// bottom right and bottom left corner; y grows downwards.

float corner_radius(float2 p, float4 corners) {
  float2 side = p.x > 0 ? corners.yz : corners.xw;
  return p.y > 0 ? side.y : side.x;
}

float rounded_box(float2 p, float2 half_size, float radius) {
  float2 q = abs(p) - half_size + radius;
  return length(max(q, 0)) + min(max(q.x, q.y), 0) - radius;
}
