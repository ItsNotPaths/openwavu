// Item projectiles (tk6decomp docs/effect_hitboxes.md): a costume item flies off as a point with a start, a velocity and a
// gravity, and hits like a move until it hits once, its life runs out or it falls under the floor.
#ifndef T6_PROJECTILE_H
#define T6_PROJECTILE_H

#include <stdbool.h>
#include <stdint.h>

#include "sim/vec.h"

enum { T6_PROJECTILES = 5 };

typedef struct {
    uint8_t kind;          // the effect kind (property 0x8140)
    int16_t life;          // frames left; > 0 = live
    int16_t flight;        // frames the item still moves
    int16_t damage;       // 0: a harmless touch
    int16_t delay;         // frames before it can hit; T6_PROJECTILE_SPENT: never again
    uint16_t hit_level;    // the heights it hits, as a move's
    uint16_t reaction, air_reaction;  // reaction lists of the attacker's move set; air 0: the ground one
    T6Vec3 point_before, point;       // the hit test runs this segment: last frame to this frame
    T6Vec3 position, velocity;        // the item: mm, mm a frame
    float gravity;                    // taken off velocity.y each frame
} T6Projectile;

// What the next spawn copies: set by properties, kept across moves, partly reset by a round start.
typedef struct {
    uint16_t reaction, air_reaction;
    int16_t life, damage, yaw, delay;
    uint16_t hit_level;
    uint8_t bone;                     // the bone the item starts at
    float forward_speed, up_speed, gravity;
    T6Projectile entry[T6_PROJECTILES];
} T6Projectiles;

enum : int16_t { T6_PROJECTILE_SPENT = 30000 };

struct T6Fighter;
struct T6World;

void t6_projectiles_reset(T6Projectiles *projectiles);  // a round start
// A projectile property; false: not one.
bool t6_projectile_property(struct T6Fighter *f, uint16_t id, uint32_t value);
void t6_projectiles_step(const struct T6World *w, struct T6Fighter *f);  // move each live entry, age it
void t6_projectile_landed(struct T6Fighter *attacker, int32_t entry);    // what an entry does after it hits

#endif
