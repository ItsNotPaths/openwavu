#version 450
// A distorting effect quad's screen offset: its frame's red and green around 0.5, times its alpha. Set 2: textures.

layout(location = 0) in vec2 texture_uv;
layout(location = 1) in vec4 vertex_color;

layout(set = 2, binding = 0) uniform sampler2D frame;

layout(location = 0) out vec2 offset;

void main() {
    vec4 picture = texture(frame, texture_uv);
    offset = (picture.rg * 2.0 - 1.0) * picture.a * vertex_color.a;
}
