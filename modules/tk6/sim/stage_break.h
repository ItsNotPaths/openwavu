// Floor and wall breaks (tk6decomp docs/data.md "Floor break detail" .. "Wall break"). A knockdown on a floor break area
// drops both fighters one floor level; a break hit takes a wall's health, and a wall with none left is gone. The level
// and the walls stay so for the match (T6World.floor_level, wall_damage).
#ifndef T6_STAGE_BREAK_H
#define T6_STAGE_BREAK_H

#include <stdbool.h>
#include <stdint.h>

#include "sim/world.h"

enum { T6_WALL_BREAK_POWER = 100000 };  // the hit power of the wall break property: the game's own big power

// Drops the fighters one level if the floor can break (forced: anywhere, after a wall break).
void t6_floor_break(T6World *w, T6Fighter *victim, T6Fighter *opponent, int32_t value, bool forced);
// The wall break property on f: the wall a hit last pushed f into takes T6_WALL_BREAK_POWER; if it breaks, the floor
// breaks `frames` later.
void t6_wall_break(T6World *w, T6Fighter *f, int32_t frames);
// Once an update, before the properties: a new floor break try, and the forced floor breaks count down (FUN_001b9b4c).
void t6_break_pass(T6World *w);

#endif
