// The screen pass of Specter's compression effect with the color noise alone, without the
// reads of the halos and of the blocks; see compression_ps20b.hlsl.

#define NO_HALO
#define NO_BLOCKS
#include "compression_ps20b.hlsl"
