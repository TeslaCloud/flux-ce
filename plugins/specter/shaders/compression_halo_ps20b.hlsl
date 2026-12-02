// The screen pass of Specter's compression effect with the sharpening halos alone, without the
// reads of the noise and of the blocks; see compression_ps20b.hlsl.

#define NO_NOISE
#define NO_BLOCKS
#include "compression_ps20b.hlsl"
