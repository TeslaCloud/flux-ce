// A full-screen pass that returns the texel it reads, unchanged but for an alpha of 0, which it
// raises to 1/255 since a pass is written nowhere its alpha is 0: the starting point of a pass and
// the identity test of the delivery (Shadow.create_pass_material, Shadow.draw_pass). The
// pass draws one quad over the whole target with the texture coordinates 0 to 1 across it, so
// a pixel reads the center of its own texel when the texture has the size of the target.
// s0: the texture the pass reads ($basetexture), the screen effect texture by default, read
//     through the sRGB conversion; the result is written back through it, so the frame buffer
//     comes out as it went in
// Shader model 2 lets a texture read write only a temporary register, and the compiler folds
// every identity into the read, so the texel leaves through abs, which keeps every value of an
// unsigned texture as it is. The max that lifts the alpha takes all four lanes, one instruction
// less than a max of the alpha alone, and keeps the color, which abs leaves never negative.

sampler frame : register(s0);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  return max(abs(tex2D(frame, i.uv)), float4(0, 0, 0, 1.0 / 255));
}
