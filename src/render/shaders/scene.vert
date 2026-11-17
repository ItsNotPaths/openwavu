#version 450
// Every scene mesh, skinned or not: a mesh with no skin uses one joint, its model matrix, at weight 1.
// SDL_GPU SPIR-V sets: vertex storage buffers in set 0, vertex uniforms in set 1.

layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec2 uv;
layout(location = 3) in uvec4 joints;
layout(location = 4) in vec4 weights;
layout(location = 5) in vec4 vertex_color;
layout(location = 6) in vec2 second_uv;
layout(location = 7) in vec4 tangent;

layout(std430, set = 0, binding = 0) readonly buffer Joints { mat4 joint[]; };
layout(std140, set = 1, binding = 0) uniform Frame { mat4 view_projection; vec4 camera_position; };
layout(std140, set = 1, binding = 1) uniform Draw {
    mat4 reflection_orientation;  // TK5 NU_mEnvMap, its rows as columns
    uint joint_base;
    float still_base;    // 1: the moving texture is water's moving ripples, not the base color
    vec4 texture_place;  // the moving texture at uv * xy + zw
};

layout(location = 0) out vec3 world_position;
layout(location = 1) out vec3 world_normal;
layout(location = 2) out vec2 texture_uv;
layout(location = 3) out vec4 color;
layout(location = 4) out vec2 reflection_uv;
layout(location = 5) out vec2 moving_uv;
layout(location = 6) out vec4 world_tangent;
layout(location = 7) out vec2 illumination_uv;

// TK5's sphere map, per vertex as the game does: the camera-to-vertex direction, turned, in place of a reflection vector.
vec2 sphere_map(vec3 world) {
    vec3 turned = mat3(reflection_orientation) * (world - camera_position.xyz);
    float scale = 2.0 * max(length(vec3(turned.xy, length(turned) - turned.z)), 1e-6);
    return vec2(0.5 + turned.x / scale, 0.5 - turned.y / scale);
}

void main() {
    mat4 skin = weights.x * joint[joint_base + joints.x] + weights.y * joint[joint_base + joints.y]
              + weights.z * joint[joint_base + joints.z] + weights.w * joint[joint_base + joints.w];
    vec4 world = skin * vec4(position, 1.0);
    world_position = world.xyz;
    world_normal = mat3(skin) * normal;
    texture_uv = still_base > 0.5 ? uv : uv * texture_place.xy + texture_place.zw;
    moving_uv = second_uv + texture_place.zw;
    illumination_uv = second_uv;
    world_tangent = vec4(mat3(skin) * tangent.xyz, tangent.w);
    color = vertex_color;
    reflection_uv = sphere_map(world.xyz);
    gl_Position = view_projection * world;
}
