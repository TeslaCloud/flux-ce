// The mark pass of Specter's SMAA: keeps the pixels where the edges pass found an edge and discards
// every other one, so that the stencil test it is drawn with marks the pixels the weights pass
// computes. Its color does not matter, since the weights pass draws over every pixel it keeps, but
// its alpha is 1: a pass is written nowhere its alpha is 0, stencil included.
// Derived from the SMAA reference implementation; its notice is in thirdparty_copyright.md of the plugin.
// s1: the edges ($texture1), read as stored

#include "smaa_common.h"

sampler edges_map : register(s1);

float4 main(PS_INPUT i) : COLOR {
  float2 e = tex2D(edges_map, i.uv).rg;

  clip(e.x + e.y - 0.5);

  return 1;
}
