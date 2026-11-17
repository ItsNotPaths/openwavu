// Stock TK6 presenter (gamerender.wasm): scene fx entries rebuilt every frame from the view: the hit sparks of the cue
// ring, the rage burst at both hands and the costume's glow trails. Only the rage start and the glow levels are kept
// here; a rollback moves them a little.
// Outside rollback. tk6decomp docs/data.md "Rage and ki charge looks", "Effect elements".
#include <math.h>
#include <stdio.h>

#include "gamerender/presenter.h"
#include "sqlite3.h"

// The game's shared effect ids (effects/common/<id>.fx).
enum {
    EFFECT_HIT = 0,             // and 1: every clean hit
    EFFECT_CRITICAL_LIGHT = 5,  // and 6: 20 damage and over
    EFFECT_CRITICAL_22 = 7,     // and 8: 22 damage
    EFFECT_CRITICAL_HEAVY = 9,  // and 10: 23 damage and over
    EFFECT_GUARD = 11,          // and 12
    EFFECT_TOUCH = 15,          // and 16: a hit that makes no reaction
    EFFECT_RAGE_HANDS = 27,
    SHARED_EFFECTS = 36,
};
enum { CRITICAL_DAMAGE = 20, RAGE_BURST_FRAMES = 40 };  // the burst's flames live 10 frames, its haze 18
enum { GLOW_TRAILS_MAX = 32, GLOW_LEVEL_MAX = 100, GLOW_LEVEL_SHOWN = 3, GLOW_RISE = 1, GLOW_FALL = 5 };

// Glow trail modes (tk6decomp data.md "Glow trails"): which fighter state shows them.
typedef enum { GLOW_ALWAYS, GLOW_KI_CHARGE, GLOW_RAGE, GLOW_KI_CHARGE_ALONG, GLOW_RAGE_ALONG, GLOW_TIMED } GlowMode;
enum { GLOW_STATES = 2 };  // ki charge, rage

typedef struct {
    uint32_t effect;  // asset id
    uint32_t joint;
    GlowMode mode;
} GlowTrail;

// glb joints: BONE record + 1. The burst comes off 100 mm out of each hand (the game's points 0x26, 0x27).
enum { JOINT_RIGHT_HAND = 10, JOINT_LEFT_HAND = 14 };
static const float HAND_REACH = 100 * MM;

static uint32_t shared[SHARED_EFFECTS];  // asset ids; 0 = none

static struct {
    GlowTrail trails[GLOW_TRAILS_MAX];
    int count;
} glow[T6_FIGHTER_COUNT];

static struct {
    uint32_t frame;  // the view frame the starts and levels below were last stepped on
    int64_t rage_since[T6_FIGHTER_COUNT];  // view frame rage came on; -1 = off
    int glow_level[T6_FIGHTER_COUNT][GLOW_STATES];  // 1..GLOW_LEVEL_MAX
} state;

static void load_glow_trails(sqlite3 *db, int side, const T6Loadout *loadout) {
    glow[side].count = 0;
    sqlite3_stmt *rows;
    if (sqlite3_prepare_v2(db, "SELECT effect, joint, mode FROM glow_trail WHERE character = ?1 AND costume = ?2 ORDER BY trail", -1, &rows, NULL) != SQLITE_OK) return;
    char costume[16];
    snprintf(costume, sizeof costume, "%u", loadout->costume);
    sqlite3_bind_text(rows, 1, loadout->character, -1, SQLITE_STATIC);
    sqlite3_bind_text(rows, 2, costume, -1, SQLITE_STATIC);
    while (sqlite3_step(rows) == SQLITE_ROW && glow[side].count < GLOW_TRAILS_MAX) {
        glow[side].trails[glow[side].count++] = (GlowTrail){
            .effect = t6_asset_of(sqlite3_column_text(rows, 0)),
            .joint = (uint32_t)sqlite3_column_int(rows, 1),
            .mode = (GlowMode)sqlite3_column_int(rows, 2),
        };
    }
    sqlite3_finalize(rows);
}

void t6_effects_init(sqlite3 *db, const T6View *view) {
    for (int id = 0; id < SHARED_EFFECTS; id++) {
        char path[32];
        int length = snprintf(path, sizeof path, "effects/common/%d.fx", id);
        shared[id] = ow_asset((OwStr){(uint32_t)length, path});
    }
    state.frame = view->frame;
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        state.rage_since[side] = -1;
        for (int glow_state = 0; glow_state < GLOW_STATES; glow_state++) state.glow_level[side][glow_state] = 1;
        load_glow_trails(db, side, &view->fighters[side].loadout);
    }
}

// Turned so +z runs along the hit direction; none keeps the world's turn.
static OwQuat facing(T6Vec3 direction) {
    float across = sqrtf(direction.x * direction.x + direction.z * direction.z);
    if (across == 0 && direction.y == 0) return (OwQuat){0, 0, 0, 1};
    float yaw = atan2f(direction.x, direction.z) / 2, pitch = -atan2f(direction.y, across) / 2;
    return (OwQuat){cosf(yaw) * sinf(pitch), sinf(yaw) * cosf(pitch), -sinf(yaw) * sinf(pitch), cosf(yaw) * cosf(pitch)};
}

typedef struct {
    OwFx *entries;
    uint32_t count, max;
} FxList;

static void add(FxList *list, OwFx entry) {
    if (entry.effect != 0 && list->count < list->max) list->entries[list->count++] = entry;
}

static void play_pair(FxList *list, int first, const T6CueEntry *entry, T6Vec3 direction, float age) {
    T6Vec3 at = entry->cue.position;
    for (int id = first; id <= first + 1; id++) {
        add(list, (OwFx){
            .effect = shared[id],
            .at = {.position = {at.x * MM, at.y * MM, at.z * MM}, .rotation = facing(direction), .scale = {1, 1, 1}},
            .age = age,
            .seed = entry->number,
        });
    }
}

// The game's hit sparks (FUN_001db96c): heavy clean hits add a critical burst by damage.
// (hole tk6-special-guard-spark :tags (tk6 effects) :sev polish) the special guard spark (id 13, when the attacker's move has flag 0x40000) and Azazel's own guard effect are not played.
// (hole tk6-character-hit-effects :tags (tk6 effects) :needs (tk6-costume-effects)) a heavy hit's effect from the attacker's own library (FUN_001b3e34) is not played.
static void hit_effects(FxList *list, const T6CueEntry *entry, float age) {
    T6Vec3 direction = entry->cue.direction;
    int damage = entry->cue.value;
    switch ((T6Spark)entry->cue.id) {
    case T6_SPARK_CLEAN:
        play_pair(list, EFFECT_HIT, entry, direction, age);
        if (damage < CRITICAL_DAMAGE) break;
        play_pair(list, damage >= 23 ? EFFECT_CRITICAL_HEAVY : damage == 22 ? EFFECT_CRITICAL_22 : EFFECT_CRITICAL_LIGHT, entry, direction, age);
        break;
    case T6_SPARK_GUARD: play_pair(list, EFFECT_GUARD, entry, direction, age); break;
    case T6_SPARK_TOUCH: play_pair(list, EFFECT_TOUCH, entry, direction, age); break;
    }
}

// Rage coming on bursts flames and heat haze off both hands, once, on the frame it comes on (FUN_001b9b4c: P+0x388 bit 43
// set, bit 42 = last frame's bit 43 clear). Not in game modes 0x14, 0x15 or those in mask 0xe583.
// (hole tk6-rage-sound :tags (tk6 audio)) the burst's sound 0x8e5 (the juice-up) and pad rumble 0x100 are not played.
static void rage_hands(FxList *list, const T6View *view, int side, uint32_t node) {
    if (state.rage_since[side] < 0 || node == 0) return;
    int64_t frames = (int64_t)view->frame - state.rage_since[side];
    if (frames >= RAGE_BURST_FRAMES) return;
    for (int hand = 0; hand < 2; hand++) {
        add(list, (OwFx){
            .effect = shared[EFFECT_RAGE_HANDS],
            .node = node,
            .bone = hand == 0 ? JOINT_RIGHT_HAND : JOINT_LEFT_HAND,
            .at = {.position = {HAND_REACH, 0, 0}, .rotation = {0, 0, 0, 1}, .scale = {1, 1, 1}},
            .age = (float)frames / 60.0f,
            .seed = (uint32_t)state.rage_since[side] * 4 + (uint32_t)(side * 2 + hand),
        });
    }
}

// A glow level climbs one a frame while its state holds and drops five after (FUN_0028f794).
static int step_level(int level, bool on) {
    return on ? (level < GLOW_LEVEL_MAX ? level + GLOW_RISE : level) : (level <= GLOW_FALL ? 1 : level - GLOW_FALL);
}

static void step_levels(const T6View *view) {
    if (view->frame == state.frame) return;
    state.frame = view->frame;
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        const T6ViewFighter *fighter = &view->fighters[side];
        bool raging = fighter->in_rage && fighter->health > 0;
        if (!raging) state.rage_since[side] = -1;
        else if (state.rage_since[side] < 0) state.rage_since[side] = view->frame;
        state.glow_level[side][0] = step_level(state.glow_level[side][0], fighter->counter_charged);
        state.glow_level[side][1] = step_level(state.glow_level[side][1], raging);
    }
}

// The costume's trails whose state shows, faded by its level.
// (hole tk6-glow-timed :tags (tk6 effects) :sev polish) mode 5 trails (3 records: a timer window and one move) are not shown.
static void glow_trails(FxList *list, int side, uint32_t node) {
    if (node == 0) return;
    for (int index = 0; index < glow[side].count; index++) {
        const GlowTrail *trail = &glow[side].trails[index];
        float fade = 0;
        if (trail->mode != GLOW_ALWAYS) {
            if (trail->mode == GLOW_TIMED) continue;
            bool rage = trail->mode == GLOW_RAGE || trail->mode == GLOW_RAGE_ALONG;
            int level = state.glow_level[side][rage];
            if (level < GLOW_LEVEL_SHOWN) continue;
            fade = 1 - (float)(level - 1) / (GLOW_LEVEL_MAX - 1);
        }
        add(list, (OwFx){
            .effect = trail->effect,
            .node = node,
            .bone = trail->joint,
            .at = {.rotation = {0, 0, 0, 1}, .scale = {1, 1, 1}},
            .seed = (uint32_t)(side * GLOW_TRAILS_MAX + index),
            .fade = fade,
        });
    }
}

uint32_t t6_effects(const T6View *view, const uint32_t fighter_nodes[T6_FIGHTER_COUNT], OwFx *entries, uint32_t max) {
    FxList list = {entries, 0, max};
    step_levels(view);
    for (uint32_t index = 0; index < view->cue_count; index++) {
        const T6CueEntry *entry = &view->cues[index];
        if (entry->cue.kind == T6_CUE_HIT) hit_effects(&list, entry, (float)(view->frame - entry->frame) / 60.0f);
    }
    // (hole tk6-property-effects :tags (tk6 effects)) the effect properties (T6_CUE_FX) play nothing: which shared ids or own-library effects each property spawns is not traced.
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        rage_hands(&list, view, side, fighter_nodes[side]);
        glow_trails(&list, side, fighter_nodes[side]);
    }
    return list.count;
}
