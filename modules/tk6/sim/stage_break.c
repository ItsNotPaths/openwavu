#include "sim/stage_break.h"

#include "sim/fighter.h"
#include "sim/properties.h"
#include "sim/round.h"
#include "sim/stage.h"
#include "sim/state.h"
#include "sim/transition.h"

enum { CLASS_FLOOR_FALL = 20 };  // the state class both fighters take (P+0x227 = 0x14, P+0x10c = 0xa000)

static void send(T6World *w, T6StageCue id, uint32_t value) {
    t6_cue_add(&w->cues, w->frame, (T6Cue){.kind = T6_CUE_STAGE, .id = id, .value = value, .owner = T6_NOBODY});
}

// The fall move (FUN_001ac074): on its feet, or the victim's opponent, the plain fall; the victim down or in the air one by
// how it lies and the break property's value.
static uint16_t fall_alias(const T6Fighter *f, bool victim, int32_t value) {
    if (!victim || !(f->state & (STATE_HURT_4 | STATE_LAUNCHED))) return T6_ALIAS_FLOOR_FALL;
    return (uint16_t)(T6_ALIAS_FLOOR_FALL_OFF_FEET + ((f->state & STATE_DOWNED) ? 1 : 0) + (value != 0 ? 2 : 0));
}

// The fall starts at the next move change (TRANSITION_DROP); the floor is already the lower level's, so gravity pulls the
// fighter down from this update on, one frame before the game's (it moves its floor height with the fall move).
static void drop(T6World *w, T6Fighter *f, bool victim, int32_t value) {
    uint16_t alias = fall_alias(f, victim, value);
    f->pending_id = (int16_t)alias;
    f->pending_id_high = 1;
    f->pending_move = t6_move_lookup(w, f, alias);
    f->pending_frame = 1;
    f->transition = t6_transition_filter(w, f, t6_transition(TRANSITION_DROP, START_YAW_TO_FACING, MOTION_NONE));
    f->state = f->state_copy = t6_state_of(CLASS_FLOOR_FALL, 0);
    f->state_class = CLASS_FLOOR_FALL;
    f->pushback_frames = 0;  // no pushback carries into the fall
    f->pushback_curve_frames = 0;
}

// No floor or wall breaks once a fighter is knocked out.
static bool knocked_out(const T6World *w) {
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) if (w->fighters[side]->health == 0) return true;
    return false;
}

void t6_floor_break(T6World *w, T6Fighter *victim, T6Fighter *opponent, int32_t value, bool forced) {
    if (w->floor_break_tested || knocked_out(w)) return;
    w->floor_break_tested = true;
    if (w->floor_level + 1 >= w->stage->level_count) return;  // no level below
    // Our fix, not the original game: the game tests the floor under the opponent (FUN_001b1e10 reads P+0x90's
    // model point), which seems to be a bug in the original; the floor under the victim is the floor that breaks.
    if (!forced && !t6_floor_breaks_under(w, victim->base_position)) return;
    w->floor_level++;
    t6_round_floor_origin(w);  // the limbs' floor is the new level's
    drop(w, victim, true, value);
    if (opponent) drop(w, opponent, false, value);
    send(w, T6_STAGE_FLOOR_BREAK, (uint32_t)w->floor_level);
}

void t6_wall_break(T6World *w, T6Fighter *f, int32_t frames) {
    if (knocked_out(w) || f->last_wall < 0 || !t6_wall_present(w, f->last_wall)) return;
    int32_t *damage = &w->wall_damage[f->last_wall];
    *damage = *damage > INT32_MAX - T6_WALL_BREAK_POWER ? INT32_MAX : *damage + T6_WALL_BREAK_POWER;
    if (t6_wall_present(w, f->last_wall)) return;  // it still stands
    f->wall_break_fired = 1;
    if (frames > 0) f->floor_break_frames = (int16_t)frames;
    send(w, T6_STAGE_WALL_BREAK, (uint32_t)f->last_wall);
}

void t6_break_pass(T6World *w) {
    w->floor_break_tested = false;
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        T6Fighter *f = w->fighters[side];
        if (f->floor_break_frames <= 0 || --f->floor_break_frames > 0) continue;
        t6_floor_break(w, f, t6_object(w, f->opponent), 0, true);
    }
}
