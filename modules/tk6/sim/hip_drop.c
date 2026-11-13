#include "sim/hip_drop.h"

#include <math.h>

#include "sim/math.h"
#include "sim/stage.h"

// smoothed toward asin of the floor's rise over the distance from `from` to the base point at `level`
static float drop_twist(float twist, const T6Vec4 *from, T6Vec3 base, float level, float origin_y) {
    T6Vec4 from_floor = *from, base_at = {{base.x, level, base.z, 0.0f}}, reach;
    from_floor.y = origin_y;
    t6_vec_subtract(&reach, &base_at, &from_floor);
    float sine =  // sine of the floor slope = floor rise over the distance
        t6_asin((level - origin_y) / t6_length3(reach.x, reach.y, reach.z));
    float add;
    if (!(sine <= 1.0f)) add = 0.2f;  // if the sine is over 1 (or not a number), add 0.2
    else if (sine < -1.0f) add = -0.2f;  // if the sine is under minus 1, add minus 0.2
    else add = sine * 0.2f;  // else add 0.2 of the sine
    return fmaf(twist, 0.8f, add);  // keep 0.8 of the old twist and add the new amount
}

// take the candidate (floor level y) when it beats `best` and the drop; the code's two compare forms differ on NaN
static void raise_drop(float *best, float *level, float candidate, float y, float drop, bool nan_takes) {
    bool beats =  // beats = candidate is higher than best (compare form depends on nan_takes)
        nan_takes ? !(*best >= candidate) : *best < candidate;
    if (beats && !(candidate <= drop)) {  // if it beats best and is above the drop
        *best = candidate;
        *level = y;
    }
}

// the drop the body should have this frame (T6HipDrop)
static void update_drop(const T6LimbRig *limb_rig, T6LimbBody *body) {
    T6LimbState *limbs = limb_rig->state;
    const T6LimbEnv *env = &limb_rig->world->limb_env;
    const T6Floor *env_floor = &env->floor;
    const T6Bone *rig_bones = t6_limb_bones(limb_rig);
    T6HipDrop *hip = &limbs->drop;
    float right_foot_up = rig_bones[16].world.m[0][1], left_foot_up = rig_bones[20].world.m[0][1];  // how much the feet point up
    float low = right_foot_up < left_foot_up ? right_foot_up : left_foot_up;
    float bias = (low + low) + 1.0f;  // char 13 would take 0 here, but its check always says no
    if (bias < 0.0f) bias = limbs->heights.leg_reach * -bias;  // if the bias is negative, scale it by the leg reach
    // The drop heights are over the level's floor (the game's code has its floor at 0); the drop is an offset of the base.
    float floor = t6_level_floor(limb_rig->world);
    float origin = env_floor->origin_y - floor, body_y = body->position_y - floor;
    float target =  // target = the opponent's last drop if set, else the floor at the stage origin
        body->hip_drop_from_opponent ? limb_rig->opponent->drop_last : origin;
    if (env->hip_bias) target += bias;  // if hip bias is on, add the foot bias to the target
    if (target < 0.0f) {  // if the target is under the floor
        target = origin;
        if (!(target >= 0.0f)) target = 0.0f;
    }

    float y = hip->height + body_y;  // y = last drop height plus the body's height
    hip->height = y;
    if (env->hip_snap || limb_rig->drop->reset) {  // if a round reset forces a snap or the drop was reset
        hip->height = target;
        limb_rig->drop->reset = 0;
    } else if (target >= y) {  // else if the target is at or above y (the floor rises)
        hip->fall_speed = 0.0f;
        hip->height = fmaf(y, 0.2f, target * 0.8f);  // height = 0.2 of y plus 0.8 of the target
    } else {
        hip->fall_speed = hip->fall_speed - 6.5333333f;  // fall speed grows by 6.5333
        if (target > hip->fall_speed + y)  // if the fall would pass the target, land exactly on it
            hip->fall_speed = target - y;
        hip->height = y + hip->fall_speed;
    }

    // the floor under the base, the shins against the stage floor
    T6FloorCache *hips_floor = &limbs->floor[LIMB_HIPS];
    T6Vec3 base = mat4_translation(&limb_rig->rig->root.local);  // the base position
    T6StageHeight under = t6_stage_height(limb_rig->world, base);  // floor height and material under the base
    hips_floor->y = under.y;
    hips_floor->kind = t6_floor_cache_kind(under.material);
    // highest of: the floor under the base + 140, the shins over the stage floor + 130 (upright, no state bits)
    float best = env_floor->none_y, level = env_floor->none_y;  // best and level start at the no-floor height
    raise_drop(&best, &level,  // candidate: floor under the base minus base y plus 140
        (hips_floor->y - base.y) + 140.0f, hips_floor->y, hip->height, true);
    if (!(fabsf(rig_bones[13].world.m[0][1]) >= 0.707106769f) &&  // pelvis x axis over 45 degrees off vertical and body state 0
        body->state == 0) {
        float ground_y = env_floor->origin_y;
        raise_drop(&best, &level,  // candidate from the right shin: floor minus its height plus 130
            (ground_y - rig_bones[15].world.m[3][1]) + 130.0f, ground_y, hip->height, true);
        raise_drop(&best, &level,  // same for the left shin, other compare form
            (ground_y - rig_bones[19].world.m[3][1]) + 130.0f, ground_y, hip->height, false);
    }
    if (best <= 0.0f) {  // if no candidate won
        hip->pelvis_twist = hip->pelvis_twist * 0.8f;  // pelvis twist fades by 0.8
        hip->spine_twist = hip->spine_twist * 0.8f;
    } else {  // else a floor candidate won
        limbs->below[0] |= 1u << LIMB_HIPS;  // mark the hips as near the floor
        hip->height = best;
        hip->fall_speed = -6.5333333f;
        hip->pelvis_twist = drop_twist(hip->pelvis_twist,  // pelvis twist follows the floor slope, measured from the left foot
            (const T6Vec4 *)rig_bones[20].world.m[3], base, level, env_floor->origin_y);
        hip->spine_twist = drop_twist(hip->spine_twist,  // spine twist follows the floor slope, measured from the neck
            (const T6Vec4 *)rig_bones[3].world.m[3], base, level, env_floor->origin_y);
    }
    hip->height = hip->height - body_y;  // store the height without the body's height
}

void t6_limb_drop(const T6LimbRig *limb_rig, T6LimbBody *body) {
    T6LimbState *limbs = limb_rig->state;
    T6FloorCache *hips_floor = &limbs->floor[LIMB_HIPS];
    T6HipDrop *hip = &limbs->drop;
    if (body->move->flags & 8) {  // the drop follows the floor under the anchor
        T6Vec4 anchor = {{body->anchor_x, 0.0f, body->anchor_z, 0.0f}};  // y, w: stack leftovers in the game
        T6StageHeight floor = t6_stage_height(limb_rig->world, vec3_of(anchor));
        hips_floor->y = hip->height = floor.y;  // drop height and cache height = the floor under the anchor
        hips_floor->kind = t6_floor_cache_kind(floor.material);
        if (t6_floor_cache_special(hips_floor->kind))  // if that floor is the special floor, look up its height
            hips_floor->special_y = t6_stage_special(limb_rig->world, vec3_of(anchor), T6_SPECIAL_FLOOR_LIST);
        return;
    }
    if (!limb_rig->paused) update_drop(limb_rig, body);  // if not paused, update the drop height
    T6Rig *rig = limb_rig->rig;
    rig->root.local.m[3][1] = rig->root.local.m[3][1] + hip->height;  // raise the base's local y by the drop height
    rig->root.world.m[3][1] = rig->root.world.m[3][1] + hip->height;
    if (limb_rig->skeleton == 1) limb_rig->drop->drop_b = hip->height;  // on skeleton B, remember this drop
    if (t6_floor_cache_special(hips_floor->kind)) {  // if the hips stand on the special floor
        hips_floor->special_y =  // look up the special floor height under the base
            t6_stage_special(limb_rig->world, mat4_translation(&rig->root.local), T6_SPECIAL_FLOOR_LIST);
        if (!(rig->root.local.m[3][1] >= hips_floor->special_y + 140.0f))  // under special floor plus 140: mark hips near it
            limbs->below_special[0] |= 1u << LIMB_HIPS;
    }
}
