// Vertex shader of the blur: the transform, texture coordinate and vertex color of the stock
// vertex shader, plus the clip-space position for the pixel shader to find the screen
// position with.
// c4..c7: the model, view and projection matrix, one register per output component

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
  float4 clip : TEXCOORD2;
};

VS_OUTPUT main(VS_INPUT v) {
  float4 position = float4(v.position.xyz, 1);
  VS_OUTPUT o;

  o.position = float4(dot(position, transform_x), dot(position, transform_y), dot(position, transform_z),
    dot(position, transform_w));
  o.uv = v.uv;
  o.color = v.color;
  o.clip = o.position;

  return o;
}
