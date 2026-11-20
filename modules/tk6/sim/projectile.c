#include "sim/projectile.h"

#include <stddef.h>

#include "sim/bones.h"
#include "sim/fighter.h"
#include "sim/properties.h"
#include "sim/stage.h"

enum : uint16_t {
    PROP_PROJECTILE_BONE = T6_PROPERTY_BASE + 374,  // TK6 0x8125
    PROP_PROJECTILE_FORWARD_SPEED,                   // 0x8129
    PROP_PROJECTILE_UP_SPEED,                        // 0x812a
    PROP_PROJECTILE_REACTION,                        // 0x812b
    PROP_PROJECTILE_AIR_REACTION,                    // 0x812c: 0 keeps the old one
    PROP_PROJECTILE_LIFE,                            // 0x812d
    PROP_PROJECTILE_DAMAGE,                          // 0x812e
    PROP_PROJECTILE_HIT_LEVEL,                       // 0x812f
    PROP_PROJECTILE_GRAVITY,                         // 0x8130: value / 4096
    PROP_PROJECTILE_YAW,                             // 0x8132
    PROP_PROJECTILE_DELAY,                           // 0x8133
    PROP_PROJECTILE_SPENT,                           // 0x8137: entries of the kind never hit again
    PROP_PROJECTILE_SPAWN,                           // 0x8140: value = the kind
};

enum {
    DEFAULT_LIFE = 120,
    DEFAULT_GRAVITY = 6,
    GUN_FLIGHT = 60,
    ITEM_FLIGHT = 181,
    BELOW_FLOOR = 100,  // a thrown item falling this far under the floor is done
    REPEAT_DELAY = 20,
    NO_BONE = 0xff,
    KIND_EVERY = 0x60,     // property 0x8137: all entries
    KIND_PENGUIN = 0x60,   // spawns only with Lili's penguin count
    KIND_AZAZEL = 0x2e,    // never hits: his hits use the part point
};

typedef enum : uint8_t {
    FLIGHT_FREE,    // moves ITEM_FLIGHT frames; the entry life ends it
    FLIGHT_GUN,     // the shot ends after GUN_FLIGHT frames
    FLIGHT_THROWN,  // ends after ITEM_FLIGHT frames or under the floor
} Flight;

typedef enum : uint8_t {
    AFTER_HIT_END,
    AFTER_HIT_REPEAT,    // hits again after REPEAT_DELAY frames
    AFTER_HIT_FLY_ON,    // flies on, never hits again
    AFTER_HIT_END_PAIR,  // ends both of a pair (Miguel's two guns)
} AfterHit;

// (hole tk6-projectile-gaps :tags (tk6 sim effects) :sev polish) left out: the sphere tests (Kuma 0x0d/0x0e r + 150, Baek 0x1d r + 300), Kuma's yaw base (P+0xba), Xiaoyu's MagicStick and the Stalker motions, properties 0x8136 (stop) and 0x813c..0x813f (a bone point), the item's offset from its bone, and the both-sides move change that zeroes every hit level; the presenter does not move the item part (attach 0x8126, detach 0x8127, flight).
// The game's rules per kind (code, not data). aim_from/aim_to: a level direction between two bones times the forward speed.
typedef struct {
    uint8_t kind;
    Flight flight;
    AfterHit after_hit;
    uint8_t start_bone, aim_from, aim_to;
} KindRule;

static const KindRule KIND_RULES[] = {
    {0x02, FLIGHT_GUN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},          // Lei
    {0x04, FLIGHT_GUN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},          // Yoshimitsu
    {0x0f, FLIGHT_GUN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},          // Bryan
    {0x28, FLIGHT_GUN, AFTER_HIT_END_PAIR, NO_BONE, NO_BONE, NO_BONE},     // Miguel
    {0x29, FLIGHT_GUN, AFTER_HIT_END_PAIR, NO_BONE, NO_BONE, NO_BONE},
    {0x2a, FLIGHT_GUN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},          // Eleonor
    {0x06, FLIGHT_THROWN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},       // Nina's knives
    {0x07, FLIGHT_THROWN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},
    {0x08, FLIGHT_THROWN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},       // Hwoarang
    {0x0d, FLIGHT_THROWN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},       // Kuma
    {0x0e, FLIGHT_THROWN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},
    {0x18, FLIGHT_THROWN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},       // Anna
    {0x1d, FLIGHT_THROWN, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE},       // Baek
    {0x37, FLIGHT_FREE, AFTER_HIT_REPEAT, NO_BONE, NO_BONE, NO_BONE},
    {0x5d, FLIGHT_FREE, AFTER_HIT_REPEAT, NO_BONE, NO_BONE, NO_BONE},      // Raven
    {0x40, FLIGHT_FREE, AFTER_HIT_FLY_ON, NO_BONE, NO_BONE, NO_BONE},      // Nina
    {0x55, FLIGHT_FREE, AFTER_HIT_FLY_ON, NO_BONE, NO_BONE, NO_BONE},      // Anna
    {0x58, FLIGHT_FREE, AFTER_HIT_FLY_ON, NO_BONE, NO_BONE, NO_BONE},      // Asuka
    {0x56, FLIGHT_FREE, AFTER_HIT_FLY_ON, BONE_L_HAND, NO_BONE, NO_BONE},  // Wang
    {0x4a, FLIGHT_FREE, AFTER_HIT_END, BONE_L_HAND, BONE_R_HAND, BONE_L_HAND},            // Bryan's gatling
    {0x66, FLIGHT_FREE, AFTER_HIT_FLY_ON, BONE_R_HAND, BONE_R_UPPER_ARM, BONE_R_HAND},    // Dragunov
    {0x6e, FLIGHT_FREE, AFTER_HIT_FLY_ON, BONE_R_HAND, BONE_R_UPPER_ARM, BONE_R_HAND},    // Lars
    {0x69, FLIGHT_FREE, AFTER_HIT_END, BONE_NECK, NO_BONE, NO_BONE},       // Zafina
    {0x6a, FLIGHT_FREE, AFTER_HIT_END, BONE_NECK, NO_BONE, NO_BONE},
};

static KindRule rule_of(uint8_t kind) {
    for (size_t index = 0; index < sizeof KIND_RULES / sizeof *KIND_RULES; index++)
        if (KIND_RULES[index].kind == kind) return KIND_RULES[index];
    return (KindRule){kind, FLIGHT_FREE, AFTER_HIT_END, NO_BONE, NO_BONE, NO_BONE};
}

void t6_projectiles_reset(T6Projectiles *projectiles) {
    projectiles->reaction = 0;
    projectiles->air_reaction = 0;
    projectiles->life = 0;
    projectiles->yaw = 0;
    projectiles->delay = 0;
    projectiles->forward_speed = 0;
    projectiles->gravity = DEFAULT_GRAVITY;
    for (int index = 0; index < T6_PROJECTILES; index++) projectiles->entry[index] = (T6Projectile){};
}

static T6Vec3 bone_position(const T6Fighter *f, uint8_t bone) {
    if (bone >= T6_BONES_B) bone = BONE_HIPS;
    const float *row = f->rig.bones_b[bone].world.m[3];
    return (T6Vec3){row[0], row[1], row[2]};
}

static T6Vec3 start_velocity(const T6Fighter *f, const T6Projectiles *projectiles, KindRule rule) {
    if (rule.aim_from != NO_BONE) {
        T6Vec3 level = vec3_subtract(bone_position(f, rule.aim_to), bone_position(f, rule.aim_from));
        level.y = 0;
        T6Vec4 direction, level4 = vec4_of(level, 0);
        t6_vec_normalize(&direction, &level4);
        return (T6Vec3){direction.v[0] * projectiles->forward_speed, projectiles->up_speed, direction.v[2] * projectiles->forward_speed};
    }
    T6Mat4 turn;
    t6_mat_identity(&turn);
    t6_mat_rotate_y(&turn, projectiles->yaw + f->facing);
    T6Vec4 velocity, local = {{0, projectiles->up_speed, projectiles->forward_speed, 0}};
    t6_vec_times_mat(&velocity, &local, &turn);
    return (T6Vec3){velocity.v[0], velocity.v[1], velocity.v[2]};
}

static void spawn(T6Fighter *f, uint8_t kind) {
    T6Projectiles *projectiles = &f->projectiles;
    // (hole tk6-penguins :tags (tk6 sim) :sev gap) Lili's penguins (kind 0x60 and one more per counted penguin, 0x61..0x64) need her counter (property 0x8142, block +0x30) and the Lili_Pengwin motion: never spawned.
    if (kind == KIND_PENGUIN) return;
    T6Projectile *entry = NULL;
    for (int index = 0; index < T6_PROJECTILES && entry == NULL; index++)
        if (projectiles->entry[index].life < 1) entry = &projectiles->entry[index];
    if (entry == NULL) return;
    KindRule rule = rule_of(kind);
    *entry = (T6Projectile){
        .kind = kind,
        .life = projectiles->life < 1 ? DEFAULT_LIFE : projectiles->life,
        .flight = rule.flight == FLIGHT_GUN ? GUN_FLIGHT : ITEM_FLIGHT,
        .damage = projectiles->damage,
        .delay = projectiles->delay,
        .hit_level = kind == KIND_AZAZEL ? 0 : projectiles->hit_level,
        .reaction = projectiles->reaction,
        .air_reaction = projectiles->air_reaction,
        .point_before = f->position,
        .point = f->position,
        .position = bone_position(f, rule.start_bone != NO_BONE ? rule.start_bone : projectiles->bone),
        .velocity = start_velocity(f, projectiles, rule),
        .gravity = projectiles->gravity,
    };
}

static void spend_kind(T6Projectiles *projectiles, uint8_t kind) {
    for (int index = 0; index < T6_PROJECTILES; index++)
        if (kind == KIND_EVERY || projectiles->entry[index].kind == kind) projectiles->entry[index].delay = T6_PROJECTILE_SPENT;
}

bool t6_projectile_property(T6Fighter *f, uint16_t id, uint32_t value) {
    T6Projectiles *projectiles = &f->projectiles;
    switch (id) {
    case PROP_PROJECTILE_BONE: projectiles->bone = (uint8_t)value; break;
    case PROP_PROJECTILE_FORWARD_SPEED: projectiles->forward_speed = (float)(int32_t)value; break;
    case PROP_PROJECTILE_UP_SPEED: projectiles->up_speed = (float)(int32_t)value; break;
    case PROP_PROJECTILE_REACTION: projectiles->reaction = (uint16_t)value; break;
    case PROP_PROJECTILE_AIR_REACTION: if (value != 0) projectiles->air_reaction = (uint16_t)value; break;
    case PROP_PROJECTILE_LIFE: projectiles->life = (int16_t)value; break;
    case PROP_PROJECTILE_DAMAGE: projectiles->damage = (int16_t)value; break;
    case PROP_PROJECTILE_HIT_LEVEL: projectiles->hit_level = (uint16_t)value; break;
    case PROP_PROJECTILE_GRAVITY: projectiles->gravity = (float)((int32_t)value / 4096); break;
    case PROP_PROJECTILE_YAW: projectiles->yaw = (int16_t)value; break;
    case PROP_PROJECTILE_DELAY: projectiles->delay = (int16_t)value; break;
    case PROP_PROJECTILE_SPENT: spend_kind(projectiles, (uint8_t)value); break;
    case PROP_PROJECTILE_SPAWN: spawn(f, (uint8_t)value); break;
    default: return false;
    }
    return true;
}

void t6_projectiles_step(const T6World *w, T6Fighter *f) {
    for (int index = 0; index < T6_PROJECTILES; index++) {
        T6Projectile *entry = &f->projectiles.entry[index];
        if (entry->life < 1) continue;
        entry->point_before = entry->point;
        entry->point = entry->position;
        Flight flight = rule_of(entry->kind).flight;
        if (entry->flight > 0) {
            entry->position = vec3_add(entry->position, entry->velocity);
            entry->velocity.y -= entry->gravity;
            entry->flight--;
        }
        bool fell = flight == FLIGHT_THROWN && entry->point.y < t6_level_floor(w) - BELOW_FLOOR;
        if (fell || (entry->flight == 0 && flight != FLIGHT_FREE)) entry->life = 0;
        if (entry->delay > 0) entry->delay--;
        entry->life--;
    }
}

void t6_projectile_landed(T6Fighter *attacker, int32_t index) {
    T6Projectile *entry = &attacker->projectiles.entry[index];
    switch (rule_of(entry->kind).after_hit) {
    case AFTER_HIT_END: entry->life = 0; break;
    case AFTER_HIT_REPEAT: entry->delay = REPEAT_DELAY; break;
    case AFTER_HIT_FLY_ON: entry->delay = T6_PROJECTILE_SPENT; break;
    case AFTER_HIT_END_PAIR:
        for (int other = 0; other < T6_PROJECTILES; other++)
            if (rule_of(attacker->projectiles.entry[other].kind).after_hit == AFTER_HIT_END_PAIR) attacker->projectiles.entry[other].life = 0;
        break;
    }
}
