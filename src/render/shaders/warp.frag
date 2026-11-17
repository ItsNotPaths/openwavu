#version 450
// The scene seen through the distortion: each pixel reads the scene moved by the offsets the distorting effects drew.
// Set 2: textures.

const float STRENGTH = 0.03;  // screen widths at offset 1

layout(location = 0) in vec2 screen_uv;

layout(set = 2, binding = 0) uniform sampler2D scene;
layout(set = 2, binding = 1) uniform sampler2D offsets;

layout(location = 0) out vec4 color;

void main() {
    color = texture(scene, screen_uv + texture(offsets, screen_uv).rg * STRENGTH);
}
