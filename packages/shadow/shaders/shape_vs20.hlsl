// Vertex shader of the shapes (box, shadow, circle and their variants): the transform and the
// texture coordinate of the stock vertex shader, and the vertex color turned linear (gamma.h)
// once per vertex, so that the pixel shaders take it as it comes. Alpha is never converted.
// c4..c7: the model, view and projection matrix, one register per output component

#include "gamma.h"

float4 transform_x : register(c4);
float4 transform_y : register(c5);
float4 transform_z : register(c6);
float4 transform_w : register(c7);

struct VS_INPUT {
  float4 position : POSITION;
  float2 uv : TEXCOORD0;
  float4 color : COLOR0;
};

struct VS_OUTPUT {
  float4 position : POSITION;
  float2 uv : TEXCOORD0;
  float4 color : TEXCOORD1;
};

VS_OUTPUT main(VS_INPUT v) {
  float4 position = float4(v.position.xyz, 1);
  VS_OUTPUT o;

  o.position = float4(dot(position, transform_x), dot(position, transform_y), dot(position, transform_z),
    dot(position, transform_w));
  o.uv = v.uv;
  o.color = float4(gamma_to_linear(v.color.rgb), v.color.a);

  return o;
}
