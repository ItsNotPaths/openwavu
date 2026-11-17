#version 450
// One triangle over the whole screen. SDL_GPU's clip space is y up, textures are v down.

layout(location = 0) out vec2 screen_uv;

void main() {
    screen_uv = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
    gl_Position = vec4(screen_uv.x * 2.0 - 1.0, 1.0 - screen_uv.y * 2.0, 0.0, 1.0);
}
