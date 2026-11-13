// A stage from its collision glb and .surfaces JSON. The glb: mesh "floors" (one triangle fan per polygon; _POLYGON
// numbers the polygons, _NORMAL is the stored plane normal), mesh "walls" (4 vertices a quad), _SURFACE on each
// vertex, and nodes "start.<list>.<index>" (translation, extras.turn). Mesh data is in file units; a scale on the root
// node maps them to metres.
#include <stdlib.h>
#include <string.h>

#include "sim/stage.h"

#define JSMN_STATIC
#define JSMN_STRICT
#include "jsmn.h"

// --- JSON: jsmn tokens over the text, read in place

// Token room per document: the largest stock file has 510 tokens. One parse at a time: native callers hold a lock,
// wasm has one thread.
enum { JSON_TOKENS = 2048 };
static jsmntok_t glb_tokens[JSON_TOKENS], surface_tokens[JSON_TOKENS];

typedef struct { const char *text; const jsmntok_t *tokens; int32_t count; } JsonDoc;
typedef struct { const JsonDoc *doc; int32_t token; } Json;  // token -1: missing

typedef enum { JSON_OK, JSON_BAD, JSON_TOO_BIG } JsonParsed;

static JsonParsed json_parse(JsonDoc *doc, const char *text, size_t length, jsmntok_t tokens[JSON_TOKENS]) {
    jsmn_parser parser;
    jsmn_init(&parser);
    int count = jsmn_parse(&parser, text, length, tokens, JSON_TOKENS);
    if (count == JSMN_ERROR_NOMEM) return JSON_TOO_BIG;
    if (count <= 0) return JSON_BAD;
    *doc = (JsonDoc){text, tokens, count};
    return JSON_OK;
}

static Json json_root(const JsonDoc *doc) { return (Json){doc, 0}; }
static Json json_missing(const JsonDoc *doc) { return (Json){doc, -1}; }
static const jsmntok_t *token_of(Json value) { return value.token >= 0 ? &value.doc->tokens[value.token] : NULL; }
static bool json_kind(Json value, jsmntype_t type) { return token_of(value) && token_of(value)->type == type; }
static int32_t json_count(Json array) { return json_kind(array, JSMN_ARRAY) ? token_of(array)->size : 0; }

// An array's first item or an object's first key.
static Json json_first(Json container) {
    return token_of(container) && token_of(container)->size > 0 ? (Json){container.doc, container.token + 1} : json_missing(container.doc);
}

// The value after this one and everything inside it.
static Json json_after(Json value) {
    const JsonDoc *doc = value.doc;
    int32_t next = value.token + 1;
    while (next < doc->count && doc->tokens[next].start < doc->tokens[value.token].end) next++;
    return next < doc->count ? (Json){doc, next} : json_missing(doc);
}

// The token's text is exactly `text`.
static bool json_is_text(Json value, const char *text) {
    size_t length = strlen(text);
    return token_of(value) && (size_t)(token_of(value)->end - token_of(value)->start) == length &&
           !memcmp(value.doc->text + token_of(value)->start, text, length);
}

static bool json_is(Json string, const char *text) { return json_kind(string, JSMN_STRING) && json_is_text(string, text); }

static Json json_get(Json object, const char *name) {
    if (!json_kind(object, JSMN_OBJECT)) return json_missing(object.doc);
    Json key = json_first(object);
    for (int32_t member = 0; member < token_of(object)->size; member++) {
        Json value = {object.doc, key.token + 1};
        if (json_is(key, name)) return value;
        key = json_after(value);
    }
    return json_missing(object.doc);
}

static Json json_item(Json array, int32_t index) {
    if (index < 0 || index >= json_count(array)) return json_missing(array.doc);
    Json item = json_first(array);
    while (index-- > 0) item = json_after(item);
    return item;
}

// A number's text, NULL for anything else. A delimiter always follows it, so strtol and strtof stop there.
static const char *json_number(Json value) {
    if (!json_kind(value, JSMN_PRIMITIVE)) return NULL;
    const char *at = value.doc->text + token_of(value)->start;
    return *at == '-' || (*at >= '0' && *at <= '9') ? at : NULL;
}

static int32_t json_int(Json value, int32_t missing) { return json_number(value) ? (int32_t)strtol(json_number(value), NULL, 10) : missing; }
static float json_float(Json value) { return json_number(value) ? strtof(json_number(value), NULL) : 0.0f; }  // strtof: exact for f32 text
static bool json_true(Json value) { return json_kind(value, JSMN_PRIMITIVE) && json_is_text(value, "true"); }

// --- glb

enum { GLB_HEADER = 12, CHUNK_HEADER = 8, COMPONENT_FLOAT = 5126, COMPONENT_SHORT = 5123 };

typedef struct { JsonDoc json; const uint8_t *bin; size_t bin_size; } Glb;

static uint32_t word_at(const uint8_t *at) {
    uint32_t word;
    memcpy(&word, at, sizeof word);
    return word;
}

static JsonParsed glb_open(Glb *glb, T6Bytes file) {
    if (file.size < GLB_HEADER + CHUNK_HEADER || memcmp(file.data, "glTF", 4) || word_at(file.data + 4) != 2) return JSON_BAD;
    size_t json_size = word_at(file.data + GLB_HEADER);
    const uint8_t *json = file.data + GLB_HEADER + CHUNK_HEADER;
    if (memcmp(file.data + GLB_HEADER + 4, "JSON", 4) || json_size > file.size - GLB_HEADER - CHUNK_HEADER) return JSON_BAD;
    JsonParsed parsed = json_parse(&glb->json, (const char *)json, json_size, glb_tokens);
    if (parsed != JSON_OK) return parsed;
    size_t bin_at = GLB_HEADER + CHUNK_HEADER + json_size;
    if (bin_at + CHUNK_HEADER <= file.size) {
        glb->bin = file.data + bin_at + CHUNK_HEADER;
        glb->bin_size = word_at(file.data + bin_at);
        if (glb->bin_size > file.size - bin_at - CHUNK_HEADER) return JSON_BAD;
    }
    return JSON_OK;
}

typedef struct { const uint8_t *data; int32_t count, stride; } Accessor;  // count 0: none

static Json mesh_attributes(const Glb *glb, const char *name) {
    Json meshes = json_get(json_root(&glb->json), "meshes"), mesh = json_first(meshes);
    for (int32_t index = 0; index < json_count(meshes); index++, mesh = json_after(mesh))
        if (json_is(json_get(mesh, "name"), name)) return json_get(json_item(json_get(mesh, "primitives"), 0), "attributes");
    return json_missing(&glb->json);
}

static bool accessor(const Glb *glb, Json attributes, const char *name, int32_t component, int32_t width, Accessor *out) {
    *out = (Accessor){};
    int32_t index = json_int(json_get(attributes, name), -1);
    if (index < 0) return false;
    Json found = json_item(json_get(json_root(&glb->json), "accessors"), index);
    Json view = json_item(json_get(json_root(&glb->json), "bufferViews"), json_int(json_get(found, "bufferView"), -1));
    int32_t element = width * (component == COMPONENT_FLOAT ? 4 : 2);
    int32_t count = json_int(json_get(found, "count"), -1), stride = json_int(json_get(view, "byteStride"), 0);
    if (stride == 0) stride = element;  // tightly packed
    int32_t offset = json_int(json_get(view, "byteOffset"), 0) + json_int(json_get(found, "byteOffset"), 0);
    if (json_int(json_get(found, "componentType"), 0) != component || count < 0 || stride < element || offset < 0) return false;
    if (count && (size_t)offset + (size_t)(count - 1) * (size_t)stride + (size_t)element > glb->bin_size) return false;
    *out = (Accessor){glb->bin + offset, count, stride};
    return true;
}

static float float_at(const Accessor *a, int32_t index, int32_t component) {
    float value;
    memcpy(&value, a->data + (size_t)index * (size_t)a->stride + 4 * (size_t)component, sizeof value);
    return value;
}

static uint16_t short_at(const Accessor *a, int32_t index) {
    uint16_t value;
    memcpy(&value, a->data + (size_t)index * (size_t)a->stride, sizeof value);
    return value;
}

static T6Vec4 point_at(const Accessor *a, int32_t index, float w) {
    return (T6Vec4){{float_at(a, index, 0), float_at(a, index, 1), float_at(a, index, 2), w}};
}

// --- the stage

typedef struct { Accessor position, normal, surface, polygon; } Mesh;

static bool read_mesh(const Glb *glb, const char *name, bool polygons, Mesh *mesh) {
    Json attributes = mesh_attributes(glb, name);
    *mesh = (Mesh){};
    if (attributes.token < 0) return true;  // no mesh: none of these
    return accessor(glb, attributes, "POSITION", COMPONENT_FLOAT, 3, &mesh->position) &&
           accessor(glb, attributes, "_NORMAL", COMPONENT_FLOAT, 3, &mesh->normal) &&
           accessor(glb, attributes, "_SURFACE", COMPONENT_SHORT, 1, &mesh->surface) &&
           (!polygons || accessor(glb, attributes, "_POLYGON", COMPONENT_SHORT, 1, &mesh->polygon)) &&
           mesh->normal.count == mesh->position.count && mesh->surface.count == mesh->position.count &&
           (!polygons || mesh->polygon.count == mesh->position.count);
}

static int32_t polygon_count(const Mesh *floors) {
    int32_t count = 0;
    for (int32_t vertex = 0; vertex < floors->position.count; vertex++)
        count += vertex == 0 || short_at(&floors->polygon, vertex) != short_at(&floors->polygon, vertex - 1);
    return count;
}

static const char *const START_LISTS[T6_START_LISTS] = {"centre", "entrance"};

// A start node: its list and index, from "start.<list>.<index>". False for any other node.
static bool start_node(Json node, int32_t *list, int32_t *index) {
    static const char PREFIX[] = "start.";
    enum { PREFIX_LENGTH = sizeof PREFIX - 1 };
    Json name = json_get(node, "name");
    if (!json_kind(name, JSMN_STRING)) return false;
    const char *text = name.doc->text + token_of(name)->start;
    size_t text_length = (size_t)(token_of(name)->end - token_of(name)->start);
    if (text_length < PREFIX_LENGTH || strncmp(text, PREFIX, PREFIX_LENGTH)) return false;
    for (*list = 0; *list < T6_START_LISTS; (*list)++) {
        size_t length = strlen(START_LISTS[*list]);
        if (PREFIX_LENGTH + length < text_length && !strncmp(text + PREFIX_LENGTH, START_LISTS[*list], length) &&
            text[PREFIX_LENGTH + length] == '.') {
            *index = (int32_t)strtol(text + PREFIX_LENGTH + length + 1, NULL, 10);
            return true;
        }
    }
    return false;
}

static uint32_t layer_bits(Json layers) {
    Json layer = json_first(layers);
    uint32_t bits = 0;
    for (int32_t index = 0; index < json_count(layers); index++, layer = json_after(layer)) {
        if (json_is(layer, "floor")) bits |= T6_LAYER_FLOOR;
        for (int32_t list = 1; list <= T6_LAYER_LISTS; list++) {
            char name[8] = "list_0";
            name[5] = (char)('0' + list);
            if (json_is(layer, name)) bits |= 1u << list;
        }
    }
    return bits;
}

typedef struct {
    Glb glb;
    JsonDoc surfaces;
    Mesh floors, walls;
    int32_t surface_count, polygon_count, wall_count, start_count[T6_START_LISTS];
    Json level_heights;  // the root node's extras.level_heights; missing: one level at 0
} Source;

static const char *open_source(Source *source, T6Bytes collision, T6Bytes surfaces) {
    *source = (Source){};
    JsonParsed glb = glb_open(&source->glb, collision);
    if (glb != JSON_OK) return glb == JSON_TOO_BIG ? "collision: too many JSON values" : "collision: not a glb";
    if (!read_mesh(&source->glb, "floors", true, &source->floors) || !read_mesh(&source->glb, "walls", false, &source->walls))
        return "collision: bad floors or walls mesh";
    if (source->walls.position.count % 4) return "collision: walls are not quads";
    JsonParsed parsed = json_parse(&source->surfaces, (const char *)surfaces.data, surfaces.size, surface_tokens);
    if (parsed == JSON_TOO_BIG) return "surfaces: too many JSON values";
    if (parsed != JSON_OK || !json_kind(json_root(&source->surfaces), JSMN_ARRAY)) return "surfaces: not a list";
    source->surface_count = json_count(json_root(&source->surfaces));
    source->polygon_count = polygon_count(&source->floors);
    source->wall_count = source->walls.position.count / 4;
    if (source->wall_count > T6_WALL_LIMIT) return "collision: more walls than T6_WALL_LIMIT";
    Json all_nodes = json_get(json_root(&source->glb.json), "nodes"), node = json_first(all_nodes);
    int32_t list, index, nodes[T6_START_LISTS] = {};
    for (int32_t at = 0; at < json_count(all_nodes); at++, node = json_after(node)) {
        if (!start_node(node, &list, &index)) continue;
        nodes[list]++;
        if (index >= source->start_count[list]) source->start_count[list] = index + 1;
    }
    for (list = 0; list < T6_START_LISTS; list++)
        if (nodes[list] != source->start_count[list]) return "collision: start indexes have gaps";
    source->level_heights = json_missing(&source->glb.json);
    node = json_first(all_nodes);
    for (int32_t at = 0; at < json_count(all_nodes); at++, node = json_after(node))
        if (json_is(json_get(node, "name"), "stage")) source->level_heights = json_get(json_get(node, "extras"), "level_heights");
    return NULL;
}

typedef struct {
    size_t surfaces, floors, vertices, walls, start[T6_START_LISTS], levels;
} Sizes;

static Sizes sizes_of(const Source *source) {
    Sizes sizes = {
        .surfaces = t6_arena_round((size_t)source->surface_count * sizeof(T6Surface)),
        .floors = t6_arena_round((size_t)source->polygon_count * sizeof(T6FloorPolygon)),
        .vertices = t6_arena_round((size_t)source->floors.position.count * sizeof(T6Vec4)),
        .walls = t6_arena_round((size_t)source->wall_count * sizeof(T6WallQuad)),
        .levels = t6_arena_round((size_t)json_count(source->level_heights) * sizeof(float)),
    };
    for (int32_t list = 0; list < T6_START_LISTS; list++)
        sizes.start[list] = t6_arena_round((size_t)source->start_count[list] * sizeof(T6StartPoint));
    return sizes;
}

static size_t total_of(Sizes sizes) {
    size_t total = sizes.surfaces + sizes.floors + sizes.vertices + sizes.walls + sizes.levels;
    for (int32_t list = 0; list < T6_START_LISTS; list++) total += sizes.start[list];
    return total;
}

static const char *fill_surfaces(const Source *source, T6Surface *surfaces) {
    Json surface = json_first(json_root(&source->surfaces));
    for (int32_t index = 0; index < source->surface_count; index++, surface = json_after(surface)) {
        if (!json_kind(surface, JSMN_OBJECT)) return "surfaces: an entry is not an object";
        surfaces[index] = (T6Surface){layer_bits(json_get(surface, "layers")), json_int(json_get(surface, "material"), 0),
                                      json_int(json_get(surface, "hit_event"), 0), json_int(json_get(surface, "break_power"), 0),
                                      json_int(json_get(surface, "level"), 0), json_true(json_get(surface, "floor_break")),
                                      json_int(json_get(surface, "health"), INT32_MAX)};
    }
    return NULL;
}

static const char *fill_floors(const Source *source, T6FloorPolygon *floors, T6Vec4 *vertices) {
    const Mesh *mesh = &source->floors;
    int32_t polygon = -1;
    for (int32_t vertex = 0; vertex < mesh->position.count; vertex++) {
        vertices[vertex] = point_at(&mesh->position, vertex, 1.0f);
        if (vertex == 0 || short_at(&mesh->polygon, vertex) != short_at(&mesh->polygon, vertex - 1)) {
            T6Vec4 normal = point_at(&mesh->normal, vertex, 0.0f);
            floors[++polygon] = (T6FloorPolygon){{normal.x, normal.y, normal.z}, short_at(&mesh->surface, vertex), 0, &vertices[vertex]};
        }
        floors[polygon].count++;
        if (floors[polygon].surface >= source->surface_count) return "collision: a floor names a missing surface";
    }
    for (polygon = 0; polygon < source->polygon_count; polygon++)
        if (floors[polygon].count < 3) return "collision: a floor polygon has under 3 corners";
    return NULL;
}

static const char *fill_walls(const Source *source, T6WallQuad *walls) {
    const Mesh *mesh = &source->walls;
    for (int32_t wall = 0; wall < source->wall_count; wall++) {
        T6WallQuad *quad = &walls[wall];
        for (int32_t corner = 0; corner < 4; corner++) {
            T6Vec4 point = point_at(&mesh->position, 4 * wall + corner, 1.0f);
            memcpy(quad->corners.m[corner], point.v, sizeof point.v);
        }
        quad->normal = point_at(&mesh->normal, 4 * wall, 0.0f);
        quad->surface = short_at(&mesh->surface, 4 * wall);
        if (quad->surface >= source->surface_count) return "collision: a wall names a missing surface";
    }
    return NULL;
}

static void fill_start(const Source *source, T6StartPoint *points[T6_START_LISTS]) {
    Json all_nodes = json_get(json_root(&source->glb.json), "nodes"), node = json_first(all_nodes);
    int32_t list, index;
    for (int32_t at = 0; at < json_count(all_nodes); at++, node = json_after(node)) {
        if (!start_node(node, &list, &index)) continue;
        Json translation = json_get(node, "translation"), extras = json_get(node, "extras");
        points[list][index] = (T6StartPoint){{json_float(json_item(translation, 0)), json_float(json_item(translation, 1)),
                                              json_float(json_item(translation, 2))}, json_float(json_get(extras, "turn")),
                                              json_int(json_get(extras, "level"), 0)};
    }
}

const char *t6_stage_parse(T6Stage *stage, T6Bytes collision, T6Bytes surfaces, T6Arena *arena, size_t *bytes) {
    Source source;
    const char *failed = open_source(&source, collision, surfaces);
    if (failed) return failed;
    Sizes sizes = sizes_of(&source);
    *bytes = total_of(sizes);
    if (!arena) return NULL;
    T6Surface *surface_list = t6_arena_take(arena, sizes.surfaces);
    T6FloorPolygon *floors = t6_arena_take(arena, sizes.floors);
    T6Vec4 *vertices = t6_arena_take(arena, sizes.vertices);
    T6WallQuad *walls = t6_arena_take(arena, sizes.walls);
    float *heights = t6_arena_take(arena, sizes.levels);
    T6StartPoint *points[T6_START_LISTS];
    bool full = !surface_list || !floors || !vertices || !walls || (sizes.levels && !heights);
    for (int32_t list = 0; list < T6_START_LISTS; list++) full |= !(points[list] = t6_arena_take(arena, sizes.start[list]));
    if (full) return "stage: arena full";
    *stage = (T6Stage){.surfaces = surface_list, .surface_count = source.surface_count, .floors = floors,
                       .floor_count = source.polygon_count, .walls = walls, .wall_count = source.wall_count,
                       .level_heights = heights, .level_count = json_count(source.level_heights)};
    for (int32_t level = 0; level < stage->level_count; level++) heights[level] = json_float(json_item(source.level_heights, level));
    for (int32_t list = 0; list < T6_START_LISTS; list++) stage->start[list] = (T6StartList){source.start_count[list], points[list]};
    fill_start(&source, points);
    if ((failed = fill_surfaces(&source, surface_list))) return failed;
    if ((failed = fill_floors(&source, floors, vertices))) return failed;
    return fill_walls(&source, walls);
}
