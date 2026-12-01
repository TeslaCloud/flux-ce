// The declarations the passes of Specter's SMAA share: the screen copy and the size of the screen.
// Derived from the SMAA reference implementation; its notice is in thirdparty_copyright.md of the plugin.
// s0: the screen copy ($basetexture)
// c11: 1 / width, 1 / height, width and height of the screen, in pixels

sampler frame : register(s0);
float4 metrics : register(c11);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};
