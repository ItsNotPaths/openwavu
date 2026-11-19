// Stock TK6 presenter (gamerender.wasm): the 3D scene sent each frame (fighters, stage, camera, effects). Outside rollback; reads the view.
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "gamerender/presenter.h"
#include "gamerender/visual.h"
#include "ow_db.h"
#include "pack_file.h"
#include "sim/quat.h"
#include "sqlite3.h"

enum {
    BODY_JOINTS = 23,   // glb joints 0..22: the root, then the body bones the sim's skeleton B moves
    FIRST_FINGER_JOINT = FIRST_FINGER_BONE + 25,  // glb joints 76..105 (BONE records 75..104) are A bones 51..80
    POSED_BONES = FIRST_FACE_JOINT + FACE_JOINTS,  // joints 23..75 and 106, 107 are left zero: they keep their rest pose
    STAGE_NODES_MAX = 256,  // layers and floor tiles
    NODES_MAX = T6_FIGHTER_COUNT * (T6_OUTFIT_PARTS_MAX + T6_OUTFIT_HIDDEN_MAX) + STAGE_NODES_MAX,
    FX_MAX = 128,
};

// glb joint -> skeleton B slot, joints 1..22; helpers keep their rest pose under their parent.
static const int BODY_SLOT[BODY_JOINTS] = {-1, 0, 1, 2, 13, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14, 15, 16, 18, 19, 20, 17, 21};
static const char DB_PATH[] = "tk6.db";

static T6Outfit outfits[T6_FIGHTER_COUNT];
static T6Visual visual;

static struct {
    OwScene scene;
    OwLight light;
    OwNode nodes[NODES_MAX];
    OwTransform bones[T6_FIGHTER_COUNT][POSED_BONES];
    OwFx fx[FX_MAX];
} block;

// What a side's move set loads (hands, face and camera shots); freed when a round brings another.
static T6FileSet moveset_files[T6_FIGHTER_COUNT];

static char loaded_movesets[T6_FIGHTER_COUNT][T6_NAME_BYTES];

// The hands, face and camera shots of each side's move set; again when a round brings another (Mokujin).
static void load_movesets(sqlite3 *db, const T6View *view) {
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        const char *moveset = view->fighters[side].moveset;
        if (strncmp(loaded_movesets[side], moveset, T6_NAME_BYTES) == 0) continue;
        memcpy(loaded_movesets[side], moveset, T6_NAME_BYTES);
        t6_free_hands(&visual.fighter[side].banks);
        t6_free_faces(&visual.fighter[side].faces);
        t6_file_set_free(&moveset_files[side]);
        // No banks: the fighter keeps the sim's fingers and the face its rest pose.
        t6_load_hands(&visual.fighter[side].banks, db, moveset, t6_read_set_file, &moveset_files[side]);
        t6_load_faces(&visual.fighter[side].faces, db, moveset, t6_read_set_file, &moveset_files[side]);
        t6_camera_load(db, side, moveset, &moveset_files[side]);
    }
}

static bool movesets_changed(const T6View *view) {
    for (int side = 0; side < T6_FIGHTER_COUNT; side++)
        if (strncmp(loaded_movesets[side], view->fighters[side].moveset, T6_NAME_BYTES) != 0) return true;
    return false;
}

bool t6_scene_init(const T6View *view) {
    sqlite3 *db = ow_db_open(DB_PATH, sizeof DB_PATH - 1);
    if (!db) return false;
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) t6_outfit_load(db, side, &view->fighters[side].loadout, view->fighters[side].worn, &outfits[side]);
    t6_camera_init(db);
    load_movesets(db, view);
    t6_stage_init(db, view);
    t6_effects_init(db, view);
    t6_sound_init(db, view);
    sqlite3_close(db);
    return true;
}

// A view matrix (row vectors, translation in row 3, mm) as a scene transform (column vectors, metres).
static OwTransform transform_of(const T6Mat4 *matrix) {
    T6Mat4 turn = {0};
    float scale[3];
    for (int row = 0; row < 3; row++) {
        const float *axis = matrix->m[row];
        scale[row] = sqrtf(axis[0] * axis[0] + axis[1] * axis[1] + axis[2] * axis[2]);
        for (int column = 0; column < 3; column++) turn.m[column][row] = scale[row] > 0 ? axis[column] / scale[row] : 0;
    }
    T6Vec4 rotation;
    t6_mat_to_quat(&rotation, &turn);
    return (OwTransform){
        .position = {matrix->m[3][0] * MM, matrix->m[3][1] * MM, matrix->m[3][2] * MM},
        .rotation = {rotation.x, rotation.y, rotation.z, rotation.w},
        .scale = {scale[0], scale[1], scale[2]},
    };
}

// The root and body joints from the skeleton; the others their local under the parent: a face joint the face pose, a
// helper joint (the neck and head joints the face hangs under) its bind.
// (hole tk6-head-chain :tags (tk6 fighter-detail) :sev gap) the head mesh and face hang on KUBI_jnt and ATAMA_jnt (joints 74, 75), which keep their bind under the neck: the sim's head turns (joint 6, no vertex weight) never reach the head; how the game drives them is not traced.
static T6Mat4 joint_world(const T6VisualFighter *fighter, int joint) {
    if (joint < BODY_JOINTS) return joint > 0 ? fighter->rig.bones_b[BODY_SLOT[joint]].world : fighter->rig.root.world;
    const T6ClipBank *tree = &fighter->faces.poses;
    int parent = joint < (int)tree->joint_count ? tree->joints[joint].parent : -1;
    T6Mat4 world = joint_world(fighter, parent < 0 || parent >= joint ? 0 : parent);
    bool face = joint >= FIRST_FACE_JOINT && joint < FIRST_FACE_JOINT + FACE_JOINTS;
    t6_mat_multiply(&world, face ? &fighter->face_locals[joint - FIRST_FACE_JOINT] : &tree->joints[joint].bind);
    return world;
}

static void pose_fighter(OwTransform bones[POSED_BONES], const T6VisualFighter *fighter) {
    const T6Rig *rig = &fighter->rig;
    bones[0] = transform_of(&rig->root.world);
    for (int joint = 1; joint < BODY_JOINTS; joint++) bones[joint] = transform_of(&rig->bones_b[BODY_SLOT[joint]].world);
    for (int bone = 0; bone < FINGER_BONES; bone++)
        bones[FIRST_FINGER_JOINT + bone] = transform_of(&rig->bones_a[FIRST_FINGER_BONE + bone].world);
    for (int joint = FIRST_FACE_JOINT; joint < FIRST_FACE_JOINT + FACE_JOINTS; joint++) {
        if (!fighter->face_posed) {
            bones[joint] = (OwTransform){0};  // zero: the rest pose
            continue;
        }
        T6Mat4 world = joint_world(fighter, joint);
        bones[joint] = transform_of(&world);
    }
}

static const OwTransform PLACE_AT_ORIGIN = {.rotation = {0, 0, 0, 1}, .scale = {1, 1, 1}};

void t6_scene_send(const T6View *view, float seconds) {
    if (movesets_changed(view)) {
        sqlite3 *db = ow_db_open(DB_PATH, sizeof DB_PATH - 1);
        if (db) {
            load_movesets(db, view);
            sqlite3_close(db);
        }
    }
    t6_visual_step(&visual, view, seconds);
    OwScene *scene = &block.scene;
    scene->camera = t6_camera(view, seconds);
    float midpoint_x = 0, midpoint_z = 0;
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        const T6Mat4 *root = &visual.fighter[side].rig.root.world;
        midpoint_x += root->m[3][0] * MM / T6_FIGHTER_COUNT;
        midpoint_z += root->m[3][2] * MM / T6_FIGHTER_COUNT;
    }
    uint32_t count = t6_stage_nodes(view, scene->camera, midpoint_x, midpoint_z, block.nodes, STAGE_NODES_MAX);
    uint32_t fighter_nodes[T6_FIGHTER_COUNT] = {};  // a part node of each fighter, index + 1: effects follow its joints
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        pose_fighter(block.bones[side], &visual.fighter[side]);
        if (outfits[side].part_count > 0) fighter_nodes[side] = count + 1;
        OwNode template = {
            .transform = PLACE_AT_ORIGIN,
            .bone_count = POSED_BONES,
            .bone_offset = (uint32_t)(offsetof(typeof(block), bones) + side * sizeof block.bones[side]),
            .flags = (view->snap ? OW_NODE_NO_BLEND : 0) | (view->focus >= 0 && view->focus != side ? OW_NODE_HIDDEN : 0),
            .class = OW_CLASS_GAMEPLAY,
        };
        count += t6_outfit_nodes(&outfits[side], template, &block.nodes[count], NODES_MAX - count);
    }
    OW_SCENE_SIZES(scene);
    scene->ambient = (OwColor){0.45f, 0.45f, 0.5f, 1};
    block.light = (OwLight){.kind = OW_LIGHT_DIRECTIONAL, .color = {1, 0.97f, 0.9f, 0.8f}, .direction = {0.3f, -1, 0.4f}};
    scene->light_count = 1;
    scene->light_offset = offsetof(typeof(block), light);
    scene->node_count = count;
    scene->node_offset = offsetof(typeof(block), nodes);
    scene->fx_count = t6_effects(view, fighter_nodes, block.fx, FX_MAX);
    scene->fx_offset = offsetof(typeof(block), fx);
    ow_scene_submit(scene, sizeof block);
}

void t6_scene_voice_face(const T6View *view, int side, uint16_t voice_face) { t6_visual_voice_face(&visual, view, side, voice_face); }
