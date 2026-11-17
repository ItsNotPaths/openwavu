#version 450
// A distorting mesh's screen offset: its texture's red and green around 0.5, times its alpha. The resource layout is
// scene.frag's (fragment textures in set 2, uniforms in set 3), so it runs with the scene vertex shader.

layout(location = 0) in vec3 world_position;
layout(location = 1) in vec3 world_normal;
layout(location = 2) in vec2 texture_uv;
layout(location = 3) in vec4 vertex_color;
layout(location = 4) in vec2 reflection_uv;

layout(set = 2, binding = 0) uniform sampler2D base_color;
layout(std140, set = 3, binding = 1) uniform Material { vec4 tint; };

layout(location = 0) out vec2 offset;

void main() {
    vec4 picture = texture(base_color, texture_uv);
    offset = (picture.rg * 2.0 - 1.0) * picture.a * vertex_color.a * tint.a;
}
