#version 450
// Base color texture times vertex color and tint, lit by the scene's ambient and lights, plus a reflection, then its fog. A cut-out
// draw drops pixels with alpha below its cutoff. Scenery above the fighters' feet, between the camera and them, fades.
// Water bends its normal by two ripple maps, then adds a reflection (its cube, or a flat sky) and a highlight, stronger
// at grazing angles. A wet floor is its base color plus its cube's reflection, see-through (TK6 shader 0x30216031).
// SDL_GPU SPIR-V sets: fragment textures in set 2, fragment uniforms in set 3.

const int LIGHTS = 4;

layout(location = 0) in vec3 world_position;
layout(location = 1) in vec3 world_normal;
layout(location = 2) in vec2 texture_uv;
layout(location = 3) in vec4 vertex_color;
layout(location = 4) in vec2 reflection_uv;
layout(location = 5) in vec2 moving_uv;
layout(location = 6) in vec4 world_tangent;
layout(location = 7) in vec2 illumination_uv;

layout(set = 2, binding = 0) uniform sampler2D base_color;
layout(set = 2, binding = 1) uniform sampler2D reflection_map;
layout(set = 2, binding = 2) uniform sampler2D ripples;
layout(set = 2, binding = 3) uniform sampler2D moving_ripples;
layout(set = 2, binding = 4) uniform sampler2D reflection_mask;
layout(set = 2, binding = 5) uniform samplerCube cube_map;
layout(set = 2, binding = 6) uniform sampler2D illumination_map;
layout(std140, set = 3, binding = 0) uniform Lighting {
    vec4 ambient;
    vec4 light_position[LIGHTS];   // w: 0 directional, 1 point
    vec4 light_direction[LIGHTS];  // w: a point light's range
    vec4 light_color[LIGHTS];      // a: intensity; all 0 for an unused light
    vec4 fog_color;
    vec4 fog_range;                // x start, y end; end 0 is no fog
    vec4 camera_position;
    vec4 fighter_plane;            // xyz: normal toward the camera, w: offset; in front of the fighters, flat to the camera
    vec4 fighter_fade;             // x: no fade at or below this height, y: gone this far in front of the plane; y 0 = none
};
layout(std140, set = 3, binding = 1) uniform Material {
    vec4 tint;
    float cutoff;  // drop pixels with alpha below it; 0 keeps all
    float scenery;  // 1: fades where it hides a fighter
    float unlit;    // 1: base color only (baked lighting), no scene lights
    float blend;    // 1: drawn by the blend pipeline, which reads the alpha
    float reflection;  // 0: none, 1: reflection_map added, 2: added times the base alpha
    float keep_below;  // drop pixels with alpha at or above it; 0 keeps all
    float water;       // 1: a water surface
    float highlight_power;
    vec4 highlight_color;
    float wet_floor;   // 1: a see-through wet floor
    float cube;        // 1: cube_map holds the reflection
    float illumination;  // 1: illumination_map is the light, not the scene lights
};

layout(location = 0) out vec4 color;

// The light map's scale: the game's 1 + g_vTexGamma.w, its value not known; tuned by eye.
const float ILLUMINATION_SCALE = 2.0;

// Water's index of refraction, 1.33, as a fresnel base: the game's g_fRefIdx value is not known.
const float WATER_FRESNEL = 0.02;

// The cube's reflection along a direction: rgb / alpha, so alpha brightens past 1.
vec3 cube_reflection(vec3 direction) {
    vec4 texel = texture(cube_map, direction);
    return texel.rgb / max(texel.a, 1.0 / 255.0);
}

float fresnel(vec3 n, vec3 to_eye) {
    return WATER_FRESNEL + (1.0 - WATER_FRESNEL) * pow(1.0 - abs(dot(n, to_eye)), 5.0);
}

// A ripple map texel as a tangent space normal: x in alpha, y in green, z rebuilt.
vec3 ripple(vec4 texel) {
    vec2 slope = vec2(texel.a, texel.g) * 2.0 - 1.0;
    return vec3(slope, sqrt(max(1.0 - dot(slope, slope), 0.0)));
}

// A 4x4 ordered dither threshold per screen pixel, so a fade needs no sorting or blending.
float dither(vec2 pixel) {
    const float order[16] = float[](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);
    ivec2 cell = ivec2(pixel) % 4;
    return (order[cell.y * 4 + cell.x] + 0.5) / 16.0;
}

void main() {
    vec4 base = texture(base_color, texture_uv) * vertex_color * tint;
    if (base.a < cutoff || keep_below > 0.0 && base.a >= keep_below) discard;
    vec3 n = normalize(world_normal);
    if (!gl_FrontFacing) n = -n;  // a double-sided back face lights like its front
    if (water > 0.5) {
        vec3 bend = normalize(ripple(texture(ripples, texture_uv)) + ripple(texture(moving_ripples, moving_uv)));
        vec3 along = normalize(world_tangent.xyz - n * dot(n, world_tangent.xyz));
        n = normalize(mat3(along, cross(n, along) * world_tangent.w, n) * bend);
    }
    if (scenery > 0.5 && fighter_fade.y > 0.0 && world_position.y > fighter_fade.x) {
        float in_front = dot(world_position, fighter_plane.xyz) - fighter_plane.w;
        if (1.0 - smoothstep(0.0, fighter_fade.y, in_front) < dither(gl_FragCoord.xy)) discard;
    }
    vec3 light = ambient.rgb;
    for (int i = 0; i < LIGHTS; i++) {
        vec3 to_light = -light_direction[i].xyz;
        float falloff = 1.0;
        if (light_position[i].w > 0.5) {
            to_light = light_position[i].xyz - world_position;
            falloff = clamp(1.0 - length(to_light) / light_direction[i].w, 0.0, 1.0);
        }
        light += light_color[i].rgb * light_color[i].a * falloff * max(dot(n, normalize(to_light)), 0.0);
    }
    if (illumination > 0.5) light = texture(illumination_map, illumination_uv).rgb * ILLUMINATION_SCALE;
    color = vec4(unlit > 0.5 && illumination < 0.5 ? base.rgb : base.rgb * light, blend > 0.5 ? base.a : 1.0);
    if (reflection > 0.5) color.rgb += texture(reflection_map, reflection_uv).rgb * (reflection > 1.5 ? base.a : 1.0);
    vec3 to_eye = normalize(camera_position.xyz - world_position);
    vec3 mirrored = reflect(-to_eye, n);
    vec3 reflected = cube > 0.5 ? cube_reflection(mirrored) : (fog_range.y > 0.0 ? fog_color.rgb : ambient.rgb);
    if (water > 0.5) {
        vec3 highlight = highlight_color.rgb * light_color[0].rgb * light_color[0].a * pow(max(dot(mirrored, normalize(-light_direction[0].xyz)), 0.0), highlight_power);
        color.rgb += fresnel(n, to_eye) * (highlight + reflected * texture(reflection_mask, texture_uv).g);
    }
    if (wet_floor > 0.5) {
        float facing = clamp(dot(n, to_eye), 0.0, 1.0);
        color = vec4(base.rgb + fresnel(n, to_eye) * texture(reflection_mask, texture_uv).g * reflected, clamp(base.a * (1.6 + reflected.r * (0.8 - facing) * (0.8 - facing)) - 0.2, 0.0, 1.0));
    }
    if (fog_range.y > 0.0) {
        float fog = clamp((distance(world_position, camera_position.xyz) - fog_range.x) / (fog_range.y - fog_range.x), 0.0, 1.0);
        color.rgb = mix(color.rgb, fog_color.rgb, fog * fog_color.a);
    }
    if (wet_floor > 0.5) color.rgb += reflected;  // the game adds it once more, unmasked, after its fog
}
