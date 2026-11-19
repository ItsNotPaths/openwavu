// Stock TK6 presenter (gamerender.wasm): scene fx entries rebuilt every frame from the view: the hit sparks and effect
// properties of the cue ring, the rage burst at both hands and the costume's glow trails. Only the rage start and the glow levels are kept
// here; a rollback moves them a little.
// Outside rollback. tk6decomp docs/data.md "Rage and ki charge looks", "Effect elements".
#include <math.h>
#include <stdio.h>

#include "gamerender/presenter.h"
#include "sim/properties.h"
#include "sqlite3.h"

// The game's shared effect ids (effects/common/<id>.fx).
enum {
    EFFECT_HIT = 0,             // and 1: every clean hit
    EFFECT_CRITICAL_LIGHT = 5,  // and 6: 20 damage and over
    EFFECT_CRITICAL_22 = 7,     // and 8: 22 damage
    EFFECT_CRITICAL_HEAVY = 9,  // and 10: 23 damage and over
    EFFECT_GUARD = 11,          // and 12
    EFFECT_SPECIAL_GUARD = 13,
    EFFECT_TOUCH = 15,          // and 16: a hit that makes no reaction
    EFFECT_SMOKE = 17,
    EFFECT_DUST = 23,
    EFFECT_RAGE_HANDS = 27,
    SHARED_EFFECTS = 36,
};
enum { CRITICAL_DAMAGE = 20, RAGE_BURST_FRAMES = 40 };  // the burst's flames live 10 frames, its haze 18
enum { COSTUME_EFFECTS_MAX = 32 };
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

// The effects of the worn effect items by row (item_effect).
static struct {
    struct {
        int row;
        uint32_t effect;  // asset id
    } effects[COSTUME_EFFECTS_MAX];
    int count;
} costume[T6_FIGHTER_COUNT];

static struct {
    uint32_t frame;  // the view frame the starts and levels below were last stepped on
    int64_t rage_since[T6_FIGHTER_COUNT];  // view frame rage came on; -1 = off
    int glow_level[T6_FIGHTER_COUNT][GLOW_STATES];  // 1..GLOW_LEVEL_MAX
} state;

// Each worn item once: the slots repeat an item per part.
static int worn_items(const T6ViewFighter *fighter, int32_t items[T6_WORN_SLOTS]) {
    int count = 0;
    for (int slot = 0; slot < T6_WORN_SLOTS; slot++) {
        int32_t item = fighter->worn[slot].item;
        bool seen = item == 0;
        for (int at = 0; at < count && !seen; at++) seen = items[at] == item;
        if (!seen) items[count++] = item;
    }
    return count;
}

static void load_glow_trails(sqlite3 *db, int side, const T6ViewFighter *fighter) {
    glow[side].count = 0;
    sqlite3_stmt *rows;
    const char *query = "SELECT effect, joint, mode FROM item_glow_trail JOIN item ON item.key = item_glow_trail.item "
                        "WHERE item.rowid = ?1 ORDER BY trail";
    if (sqlite3_prepare_v2(db, query, -1, &rows, NULL) != SQLITE_OK) return;
    int32_t items[T6_WORN_SLOTS];
    int item_count = worn_items(fighter, items);
    for (int at = 0; at < item_count; at++) {
        sqlite3_reset(rows);
        sqlite3_bind_int(rows, 1, items[at]);
        while (sqlite3_step(rows) == SQLITE_ROW && glow[side].count < GLOW_TRAILS_MAX) {
            glow[side].trails[glow[side].count++] = (GlowTrail){
                .effect = t6_asset_of(sqlite3_column_text(rows, 0)),
                .joint = (uint32_t)sqlite3_column_int(rows, 1),
                .mode = (GlowMode)sqlite3_column_int(rows, 2),
            };
        }
    }
    sqlite3_finalize(rows);
}

static void load_costume_effects(sqlite3 *db, int side, const T6ViewFighter *fighter) {
    costume[side].count = 0;
    sqlite3_stmt *rows;
    const char *query = "SELECT row, effect FROM item_effect JOIN item ON item.key = item_effect.item WHERE item.rowid = ?1";
    if (sqlite3_prepare_v2(db, query, -1, &rows, NULL) != SQLITE_OK) return;
    int32_t items[T6_WORN_SLOTS];
    int item_count = worn_items(fighter, items);
    for (int at = 0; at < item_count; at++) {
        sqlite3_reset(rows);
        sqlite3_bind_int(rows, 1, items[at]);
        while (sqlite3_step(rows) == SQLITE_ROW && costume[side].count < COSTUME_EFFECTS_MAX) {
            costume[side].effects[costume[side].count].row = sqlite3_column_int(rows, 0);
            costume[side].effects[costume[side].count++].effect = t6_asset_of(sqlite3_column_text(rows, 1));
        }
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
        load_glow_trails(db, side, &view->fighters[side]);
        load_costume_effects(db, side, &view->fighters[side]);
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

static void play_asset(FxList *list, uint32_t effect, const T6CueEntry *entry, T6Vec3 direction, float age) {
    T6Vec3 at = entry->cue.position;
    add(list, (OwFx){
        .effect = effect,
        .at = {.position = {at.x * MM, at.y * MM, at.z * MM}, .rotation = facing(direction), .scale = {1, 1, 1}},
        .age = age,
        .seed = entry->number,
    });
}

static void play(FxList *list, int id, const T6CueEntry *entry, T6Vec3 direction, float age) {
    if (id >= 0 && id < SHARED_EFFECTS) play_asset(list, shared[id], entry, direction, age);
}

static void play_pair(FxList *list, int first, const T6CueEntry *entry, T6Vec3 direction, float age) {
    play(list, first, entry, direction, age);
    play(list, first + 1, entry, direction, age);
}

// Every effect of a row of who's costume effects (FUN_001b37cc).
static void play_row(FxList *list, T6Who who, int row, const T6CueEntry *entry, float age) {
    int side = who == T6_SIDE_1 ? 0 : who == T6_SIDE_2 ? 1 : -1;
    if (side < 0) return;
    for (int index = 0; index < costume[side].count; index++)
        if (costume[side].effects[index].row == row) play_asset(list, costume[side].effects[index].effect, entry, (T6Vec3){}, age);
}

static T6Who other(T6Who who) { return who == T6_SIDE_1 ? T6_SIDE_2 : who == T6_SIDE_2 ? T6_SIDE_1 : T6_NOBODY; }

// The game's hit sparks (FUN_001db96c): heavy clean hits add a critical burst by damage and the attacker's costume row 0
// (the row is a byte of the defender, P+0x230, which no move of the roster sets).
// (hole tk6-special-guard-spark :tags (tk6 effects) :sev polish) the special guard spark (id 13, when the attacker's move has flag 0x40000) and Azazel's own guard effect are not played.
static void hit_effects(FxList *list, const T6CueEntry *entry, float age) {
    T6Vec3 direction = entry->cue.direction;
    int damage = entry->cue.value;
    switch ((T6Spark)entry->cue.id) {
    case T6_SPARK_CLEAN:
        play_pair(list, EFFECT_HIT, entry, direction, age);
        if (damage < CRITICAL_DAMAGE) break;
        play_row(list, entry->cue.owner, 0, entry, age);
        play_pair(list, damage >= 23 ? EFFECT_CRITICAL_HEAVY : damage == 22 ? EFFECT_CRITICAL_22 : EFFECT_CRITICAL_LIGHT, entry, direction, age);
        break;
    case T6_SPARK_GUARD: play_pair(list, EFFECT_GUARD, entry, direction, age); break;
    case T6_SPARK_TOUCH: play_pair(list, EFFECT_TOUCH, entry, direction, age); break;
    }
}

// The effect properties' pass-1 handlers (FUN_001b4ba0 jump table 0x1b4cf8, sim ids): shared effects and rows of the
// fighter's or the opponent's costume effects at the anchor the sim placed. Direction: none (the game's P+0xac8 is not read).
// (hole tk6-floor-dust :tags (tk6 effects)) the dust (0x8009) also plays the stage's effect for the floor kind under the fighter (FUN_00178e74, P+0x70c); stage effect libraries are not imported.
// (hole tk6-ap-effects :tags (tk6 effects) :sev polish) 0x8016, 0x8017 (shared ids 0x150, 0x151: thunder) play for scenario items only (FUN_001b2fa8); 0x8014, 0x8015, 0x8018 (FUN_001b32bc, FUN_001b2cb4) are not traced.
// (hole tk6-effect-direction :tags (tk6 effects) :sev polish) 0x8032, 0x8033 (an effect direction from angles) and 0x8038 are not played.
static void property_effects(FxList *list, const T6CueEntry *entry, float age) {
    T6Vec3 none = {};
    T6Who self = entry->cue.key.side;
    int low_byte = entry->cue.value & 0xff;
    switch (entry->cue.id - T6_PROPERTY_BASE) {
    case 0x09: play(list, EFFECT_DUST, entry, none, age); break;
    case 0x19: play_row(list, self, 0, entry, age); break;
    case 0x1a: play_row(list, other(self), 0, entry, age); break;
    case 0x1b: play_row(list, other(self), low_byte, entry, age); break;
    case 0x1d: play_row(list, self, low_byte, entry, age); break;
    case 0x1e: play_pair(list, EFFECT_HIT, entry, none, age); break;
    case 0x1f: play_pair(list, EFFECT_TOUCH, entry, none, age); break;
    case 0x20: play(list, EFFECT_SMOKE, entry, none, age); break;
    case 0x21: play(list, EFFECT_SPECIAL_GUARD, entry, none, age); break;
    case 0x2b: case 0x2c: play(list, low_byte, entry, none, age); break;  // over 0x23: FUN_001d4ea8, not traced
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
        float age = (float)(view->frame - entry->frame) / 60.0f;
        if (entry->cue.kind == T6_CUE_HIT) hit_effects(&list, entry, age);
        if (entry->cue.kind == T6_CUE_FX) property_effects(&list, entry, age);
    }
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        rage_hands(&list, view, side, fighter_nodes[side]);
        glow_trails(&list, side, fighter_nodes[side]);
    }
    return list.count;
}
