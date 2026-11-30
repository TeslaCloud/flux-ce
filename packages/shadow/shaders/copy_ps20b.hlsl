// A full-screen pass that returns the texel it reads, unchanged: the starting point of a pass
// and the identity test of the delivery (Shadow.create_pass_material, Shadow.draw_pass). The
// pass draws one quad over the whole target with the texture coordinates 0 to 1 across it, so
// a pixel reads the center of its own texel when the texture has the size of the target.
// s0: the texture the pass reads ($basetexture), the screen effect texture by default, read
//     through the sRGB conversion; the result is written back through it, so the frame buffer
//     comes out as it went in
// Shader model 2 lets a texture read write only a temporary register, and the compiler folds
// every identity into the read, so the texel leaves through abs, which keeps every value of an
// unsigned texture as it is.

sampler frame : register(s0);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  return abs(tex2D(frame, i.uv));
}
