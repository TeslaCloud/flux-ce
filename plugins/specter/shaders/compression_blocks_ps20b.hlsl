// The screen pass of Specter's compression effect with the blocks and the banding alone, without
// the reads of the noise and of the halos; see compression_ps20b.hlsl.

#define NO_NOISE
#define NO_HALO
#include "compression_ps20b.hlsl"
