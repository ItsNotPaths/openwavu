#include "sim/bones.h"
#include "sim/hit.h"

#include <math.h>
#include <stddef.h>

#include "sim/constants.h"
#include "sim/fighter.h"
#include "sim/guard.h"
#include "sim/math.h"
#include "sim/shot.h"
#include "sim/state.h"

static const T6Vec4 *bone_point(const T6Bone *bones, int32_t bone) { return (const T6Vec4 *)bones[bone].world.m[3]; }

// --- hitbox points

// Bones whose hitbox points take the limb offset that the aim of a hand or foot hitbox leaves (limb.c).
static const struct { uint8_t bone, limb; } LIMB_OF_BONE[] = {
    {BONE_R_FOOT, LIMB_R_FOOT}, {BONE_L_FOOT, LIMB_L_FOOT}, {BONE_R_HAND, LIMB_R_HAND},
    {BONE_L_HAND, LIMB_L_HAND}, {BONE_NECK, LIMB_NECK},     {BONE_HEAD, LIMB_HEAD},
};

// A bone point is pushed away from (or toward) the limb's aim in x and z, by the offset's sign in y
void t6_limb_offset(const T6LimbState *limbs, T6HitPoint point, T6Vec4 *position) {
    if (point.kind != HIT_POINT_BONE) return;  // only bone points take a limb offset
    for (size_t entry = 0; entry < sizeof LIMB_OF_BONE / sizeof *LIMB_OF_BONE; entry++) {  // find the limb that moves this bone
        if (LIMB_OF_BONE[entry].bone != point.index) continue;  // not this bone, try the next
        const float *offset = limbs->limb[LIMB_OF_BONE[entry].limb].offset.v;  // how far the limb aim moved it
        float sign = 1.0f;
        if (offset[1] > 0.0f) sign = -1.0f;  // offset up in y flips the direction
        position->x += sign * offset[0];  // shift the point sideways by the aim
        position->z += sign * offset[2];  // and the same in depth
        return;
    }
}

// The point itself; a point of no kind keeps the previous one
static const T6Vec4 *point_at(T6HitPoint point, const T6Vec4 *previous, const T6Bone *bones, const T6SpecialPoints *special) {
    switch (point.kind) {
    case HIT_POINT_BONE: return bone_point(bones, point.index);  // point on a bone of the body
    case HIT_POINT_SPECIAL: return &special->point[point.index];  // one of the character's special points
    case HIT_POINT_FIXED: return &special->fixed[point.index];  // one of the fixed body points
    case HIT_POINT_SHOT: return &special->shot.tip;
    default: return previous;  // no point of its own: reuse the previous one
    }
}

// point plus its limb offset; `*carried` carries the point over to the kinds without one
static T6Vec3 hitbox_point(T6HitPoint point, const T6Vec4 **carried, const T6Fighter *f) {
    *carried = point_at(point, *carried, f->rig.bones_b, &f->special);  // pick the point, remembering it for next time
    T6Vec4 position = **carried;
    t6_limb_offset(&f->limbs, point, &position);  // apply the limb aim offset
    return vec3_of(position);
}

// One-bone hitboxes start where the bone was before the motion step.
void t6_hitbox_starts(T6Fighter *f, const T6Move *move) {
    if (f->kind != 0) return;  // only fighters, not extras
    const T6Vec4 *carried = bone_point(f->rig.bones_b, BONE_HIPS);  // start from the hips if the first slot has no point
    for (int32_t slot = 0; slot < f->hitbox_slots; slot++) {  // loop through the hitbox slots of the move
        const T6HitPair *pair = &move->hit_pair[slot];
        if (pair->start.kind == HIT_POINT_NONE)  // no start point: start where the end bone was before the motion step
            f->hit.segment[slot].start = hitbox_point(pair->end, &carried, f);
    }
}

// Ends in the new pose; a two-bone hitbox also takes its start from the partner point.
static void hitbox_ends(T6Fighter *f, const T6Move *move) {
    const T6Vec4 *carried = bone_point(f->rig.bones_b, BONE_HIPS);  // a point of no kind starts from the hips
    for (int32_t slot = 0; slot < f->hitbox_slots; slot++) {  // loop through the hitbox slots of the move
        const T6HitPair *pair = &move->hit_pair[slot];
        f->hit.segment[slot].end = hitbox_point(pair->end, &carried, f);  // the end of each segment is the bone in the new pose
        if (pair->start.kind != HIT_POINT_NONE)  // two-point hitbox: the start comes from its own point
            f->hit.segment[slot].start = hitbox_point(pair->start, &carried, f);
    }
}

// --- special points

// identity, then RotY on the matrix stack, then times identity: the code's yaw matrix
static void yaw_matrix(T6Mat4 *matrix, int32_t angle) {  // turn the matrix by a yaw angle
    T6Mat4 identity;
    t6_mat_identity(&identity);
    t6_mat_identity(matrix);
    t6_mat_rotate_y(matrix, angle);
    t6_mat_multiply(matrix, &identity);
}

// offset * (yaw rotation, translated to `origin`)
static void yaw_point(T6Vec4 *out, int32_t angle, const T6Vec4 *origin, T6Vec4 offset) {
    T6Mat4 matrix;
    yaw_matrix(&matrix, angle);
    for (int lane = 0; lane < 4; lane++) matrix.m[3][lane] = origin->v[lane];  // put the origin in the translation row
    t6_vec_times_mat(out, &offset, &matrix);  // offset turned by the yaw, moved to the origin
}

// The fixed points of the character (its body_points row)
static void apply_body_points(const T6BodyPoints *points, const T6Bone *bones, int32_t facing, T6SpecialPoints *special) {
    for (uint32_t index = 0; index < points->count; index++) {
        const T6BodyPoint *body_point = &points->point[index];
        T6Vec4 offset = vec4_of(body_point->offset, 1);
        if (body_point->yawed) yaw_point(&special->fixed[index], facing, bone_point(bones, body_point->bone), offset);
        else t6_vec_times_mat(&special->fixed[index], &offset, &bones[body_point->bone].world);  // offset moved by bone pose
    }
}

typedef enum { YAW_FACING, YAW_LOOK, YAW_BODY } YawSource;

// An offset ahead of or behind a bone, turned by the facing, the look or the body direction.
static const struct { uint8_t slot, bone; YawSource yaw; float offset_z; } YAWED_POINTS[] = {
    {SPECIAL_HEAD_AHEAD, BONE_HEAD_END, YAW_FACING, 200.0f},
    {SPECIAL_CHEST_AHEAD, BONE_CHEST, YAW_FACING, 300.0f},
    {SPECIAL_CHEST_BEHIND, BONE_CHEST, YAW_LOOK, -300.0f},
    {SPECIAL_PELVIS_AHEAD, BONE_PELVIS, YAW_FACING, 800.0f},
    {SPECIAL_PELVIS_AHEAD_BODY, BONE_PELVIS, YAW_BODY, 800.0f},
};

// A point this far along the bone's own x: the tips of the fists.
static const struct { uint8_t slot, bone; float along_x; } TIP_POINTS[] = {
    {SPECIAL_L_HAND_TIP, BONE_L_HAND, 100.0f},
    {SPECIAL_R_HAND_TIP, BONE_R_HAND, 100.0f},
};

// Special points 3..5: a point this far below a foot.
static const struct { uint8_t slot, bone; float below; } FOOT_POINTS[] = {
    {SPECIAL_L_FOOT_LOW, BONE_L_FOOT, 350.0f},
    {SPECIAL_L_FOOT_HIGH, BONE_L_FOOT, 200.0f},
    {SPECIAL_R_FOOT_HIGH, BONE_R_FOOT, 200.0f},
};

static void special_points(T6Fighter *f) {
    const T6Bone *bones = f->rig.bones_b;
    T6SpecialPoints *special = &f->special;
    int32_t yaw[] = {[YAW_FACING] = t6_rad_to_angle_round(t6_angle65535_to_rad(f->facing)),  // turn angles: facing, look
                     [YAW_LOOK] = t6_rad_to_angle_round(f->look_yaw), [YAW_BODY] = t6_rad_to_angle_round(f->body_yaw)};
    for (size_t entry = 0; entry < sizeof YAWED_POINTS / sizeof *YAWED_POINTS; entry++) {  // loop through the bone-based points
        const T6Vec4 offset = {{0, 0, YAWED_POINTS[entry].offset_z, 1}};
        yaw_point(&special->point[YAWED_POINTS[entry].slot], yaw[YAWED_POINTS[entry].yaw],  // turn the offset, put it at the bone
                  bone_point(bones, YAWED_POINTS[entry].bone), offset);
    }
    for (size_t entry = 0; entry < sizeof FOOT_POINTS / sizeof *FOOT_POINTS; entry++) {  // loop through the foot points
        const T6Vec4 below = {{0, FOOT_POINTS[entry].below, 0, 1}};
        t6_vec_subtract(&special->point[FOOT_POINTS[entry].slot], bone_point(bones, FOOT_POINTS[entry].bone), &below);
    }
    for (size_t entry = 0; entry < sizeof TIP_POINTS / sizeof *TIP_POINTS; entry++) {  // loop through the tips
        const T6Vec4 along = {{TIP_POINTS[entry].along_x, 0, 0, 1}};
        t6_vec_times_mat(&special->point[TIP_POINTS[entry].slot], &along, &bones[TIP_POINTS[entry].bone].world);
    }
    apply_body_points(&f->body_points, bones, yaw[YAW_FACING], special);
    t6_shot_tip(f);
}

// --- hurtboxes and push points

// Property 0x8123 lifts two hurtboxes (FUN_001d62fc).
enum { RAISED_HURTBOX = 9, RAISED_TOP_HURTBOX = 13 };
static constexpr float RAISED_LIFT = 250.0f;
static constexpr float RAISED_TOP_LIFT = 400.0f;

static constexpr float PUSH_BEHIND = -300.0f;  // property 0x8096 (FUN_001d62fc)

static void hurtbox_centres(T6Fighter *f) {
    T6Hit *hit = &f->hit;
    const T6Body *body = &f->body;
    const T6Bone *bones = f->rig.bones_b;
    bool raised = f->raises_hurtboxes;
    for (int32_t hurtbox_index = 0; hurtbox_index < T6_HURTBOXES; hurtbox_index++) {  // loop through the hurtboxes of the body
        const T6HurtRow *row = &body->hurt[hurtbox_index];
        const float *bone_at = bone_point(bones, row->bone)->v;
        T6Hurtbox *hurtbox = &hit->hurtbox[hurtbox_index];
        hurtbox->x = bone_at[0];
        hurtbox->y = bone_at[1];
        hurtbox->z = bone_at[2];
        if (row->lift != 0.0f) hurtbox->y = bone_at[1] + row->lift;  // unlifted boxes keep a -0
        if (raised && hurtbox_index == RAISED_HURTBOX) hurtbox->y = bone_at[1] + RAISED_LIFT;
        if (raised && hurtbox_index == RAISED_TOP_HURTBOX) hurtbox->y = bone_at[1] + RAISED_TOP_LIFT;
    }
    int32_t facing = t6_rad_to_angle_round(t6_angle65535_to_rad(f->facing));
    for (int32_t push_index = 0; push_index < T6_PUSH_POINTS; push_index++) {  // loop through the push points of the body
        const T6Vec4 *bone_at = bone_point(bones, body->push[push_index].bone);
        T6Vec4 point = *bone_at;
        if (f->push_points_behind >> push_index & 1) yaw_point(&point, facing, bone_at, (T6Vec4){{0, 0, PUSH_BEHIND, 1}});
        for (int axis = 0; axis < 3; axis++) hit->push_point[push_index].v[axis] = point.v[axis];  // x, y, z; r stays
    }
}

void t6_hit_points(T6Fighter *f, const T6Move *move) {  // hitbox and hurtbox positions for this frame
    if (f->kind != 0) return;  // extras do not set them
    special_points(f);  // special points first, the hitbox ends read them
    hitbox_ends(f, move);
    hurtbox_centres(f);
}

// --- radii

static constexpr uint16_t ARM_HURTBOXES = 1 << 2 | 1 << 3 | 1 << 6 | 1 << 7;

void t6_hurtbox_radii(T6Fighter *f) {  // FUN_001d3e94
    if (f->kind != 0) return;  // extras keep their radii
    bool lying = t6_class_between(f->state_class, CLASS_LYING_FACE_UP, CLASS_LYING_FACE_DOWN);
    for (int32_t hurtbox_index = 0; hurtbox_index < T6_HURTBOXES; hurtbox_index++) {  // loop through the hurtboxes
        const T6HurtRow *row = &f->body.hurt[hurtbox_index];
        int32_t radius = lying ? row->lying_radius : row->radius;
        if (f->arms_unhittable && (ARM_HURTBOXES >> hurtbox_index & 1)) radius = 0;
        f->hit.hurtbox[hurtbox_index].radius = (float)radius;  // cylinder radius from the body table
        f->hit.hurtbox[hurtbox_index].radius_squared = (float)(radius * radius);  // hit detection compares against the squared radius
    }
}

T6Vec4 *t6_limb_offset_at(T6LimbState *table, int32_t slot, int32_t limb, int32_t skeleton) {
    return &table[2 * skeleton + slot].limb[limb].offset;  // limb offset of one limb in a skeleton's slot
}

void t6_attack_direction(T6Hit *hit) {
    hit->attack_direction =  // where the attack points: end of the first segment minus its start
        vec3_subtract(hit->segment[0].end, hit->segment[0].start);
}

void t6_incoming_direction(T6Hit *defender, const T6Hit *attacker) {
    defender->incoming_direction = attacker->attack_direction;  // the defender remembers which way the hit came from
}

// --- hit detection

void t6_hit_victims_clear(T6Fighter *f) {
    for (int target = 0; target < T6_HIT_TARGETS; target++) f->hit_targets[target] = -1;  // forget everyone this move has hit
}

void t6_hit_records_clear(const T6World *w, T6Fighter *f) {
    f->hit_taken = 0;  // clear the hit results of the frame
    f->hit_landed = 0;
    f->whiffed = 0;
    for (int record_index = 0; record_index < T6_HIT_RECORDS; record_index++) {  // loop through the hit records
        T6HitRecord *record = &f->records[record_index];
        record->base_damage = 0;
        record->final_damage = 0;
        record->attacker = (int16_t)t6_object_index(w, f);  // the record starts out owned by this fighter
        record->projectile = 0;
        record->flags &= ~T6_HIT_FLAGS;  // clear the result bits, keep the rest
    }
}

// (hole tk6-part-point :tags (tk6 sim) :sev gap) point code 0x32 (89 moves, mostly the shared weapon move near 26) is a worn part's point (special points block +0x78, the part of property 0x8128, its offset from 0x8131), not a list: nothing fills this table; tk6decomp effect_hitboxes.md.
const T6HitSegment *t6_effect_hitboxes(const T6EffectHitboxes *table, int32_t side, int32_t *count) {
    *count = table[side].count;  // hitboxes of the effect on this side
    return table[side].segment;
}

static const float FIXED_ONE = 4096.0f;
static const float FIXED_STEP = 0.000244140625f;  // 1 / 4096

// x, z of the segment from start, along direction, at height y
static void clip(T6Vec3 start, T6Vec3 direction, float y, float *x, float *z) {
    float fraction = ((y - start.y) * FIXED_ONE) / direction.y;  // how far down the segment the height is, in fixed units
    *z = fmaf(direction.z * fraction, FIXED_STEP, start.z);  // walk that far along z
    *x = fmaf(direction.x * fraction, FIXED_STEP, start.x);  // and along x
}

static bool segments_hit(const T6HitSegment *segment, int32_t count, const T6Fighter *defender, T6HitRecord *out) {
    if (count == 0 || defender->hit_lockout != 0) return false;  // nothing active, or defender locked out: no hit
    for (int32_t segment_index = 0; segment_index < count; segment_index++) {  // loop through the segments of the attack
        T6Vec3 start = segment[segment_index].start, end = segment[segment_index].end;
        T6Vec3 direction = vec3_subtract(end, start);
        float centre_x = (end.x + start.x) * 0.5f;  // middle of the segment in x
        float half_width_x = fabsf(direction.x) * 0.5f;  // half the segment's reach in x
        for (int16_t hurtbox_index = 0; hurtbox_index < T6_HURTBOXES; hurtbox_index++) {  // loop through the defender's hurtboxes
            const T6Hurtbox *hurtbox = &defender->hit.hurtbox[hurtbox_index];
            float radius = hurtbox->radius;
            if (fabsf(hurtbox->x - centre_x) > half_width_x + radius) continue;  // quick reject: too far off in x
            if (fabsf(hurtbox->z - (end.z + start.z) * 0.5f) > fmaf(fabsf(direction.z), 0.5f, radius))  // too far off in z
                continue;
            if (fabsf(hurtbox->y - (end.y + start.y) * 0.5f) > fmaf(fabsf(direction.y), 0.5f, radius))  // too far off in y
                continue;
            // the part of the segment inside the hurtbox's height, in XZ
            float start_x = start.x, start_z = start.z, end_x = end.x, end_z = end.z;
            float top = radius + hurtbox->y;  // the hurtbox is a cylinder: top and bottom heights
            float bottom = hurtbox->y - radius;
            if (end.y < start.y) {  // segment goes down: cut off the parts above the top and below the bottom
                if (start.y > top) clip(start, direction, top, &start_x, &start_z);
                if (end.y < bottom) clip(start, direction, bottom, &end_x, &end_z);
            } else if (end.y != start.y) {  // segment goes up: cut off the parts above the top and below the bottom
                if (end.y > top) clip(start, direction, top, &end_x, &end_z);
                if (start.y < bottom) clip(start, direction, bottom, &start_x, &start_z);
            }
            float edge_x = end_x - start_x;  // now compare in the ground plane: the cut segment against the cylinder circle
            float edge_z = end_z - start_z;
            float offset_z = start_z - hurtbox->z;
            float offset_x = start_x - hurtbox->x;
            float length = fmaf(edge_x, edge_x, edge_z * edge_z);
            float projection = -fmaf(edge_x, offset_x, offset_z * edge_z);
            float distance;
            if (length == 0.0f || projection < 0.0f) {  // no length, or the closest point is the start
                distance = fmaf(offset_x, offset_x, offset_z * offset_z);
            } else if (!(projection >= 0.0f) || !(length >= projection)) {  // the closest point is the end
                float nearest_x = end_x - hurtbox->x;
                float nearest_z = end_z - hurtbox->z;
                distance = fmaf(nearest_x, nearest_x, nearest_z * nearest_z);
            } else {  // the closest point is inside the segment
                float nearest_z = offset_z + (projection * edge_z) / length;
                float nearest_x = offset_x + (edge_x * projection) / length;
                distance = fmaf(nearest_x, nearest_x, nearest_z * nearest_z);
            }
            if (distance <= hurtbox->radius_squared) {  // segment touches the circle: it hits this hurtbox
                out->hurtbox = hurtbox_index;  // remember which hurtbox was hit
                out->point = end;  // hit point is the end of the segment
                out->direction = vec3_subtract(end, start);  // and the direction the segment travels
                return true;
            }
        }
    }
    return false;
}

bool t6_hit_geometry(const T6World *w, const T6Fighter *attacker, const T6Fighter *defender, T6HitRecord *out) {
    if (t6_move_at(w, attacker->move)->hit_pair[0].end.kind == HIT_POINT_EFFECT) {  // an effect move uses the effect hitboxes
        int32_t count;
        const T6HitSegment *segment = t6_effect_hitboxes(w->effect_hitboxes, attacker->side_index, &count);
        return segments_hit(segment, count, defender, out);
    }
    int32_t count = attacker->active_hitboxes;  // a normal move uses its own active hitboxes, capped
    if (count > T6_HIT_SEGMENTS) count = T6_HIT_SEGMENTS;
    return segments_hit(attacker->hit.segment, count, defender, out);
}

const T6Projectile *t6_record_projectile(const T6Fighter *attacker, const T6HitRecord *record) {
    return record->projectile == 0 ? NULL : &attacker->projectiles.entry[record->projectile - 1];
}

// Tested when the move's own hitboxes miss: each live projectile past its delay, at a height the defender can be hit.
static bool projectile_hits(T6Fighter *attacker, const T6Fighter *defender, T6HitRecord *record) {
    for (int32_t index = 0; index < T6_PROJECTILES; index++) {
        const T6Projectile *entry = &attacker->projectiles.entry[index];
        if (entry->life < 1 || entry->delay >= 1 || (entry->hit_level & defender->state & STATE_HURT_BITS) == 0) continue;
        T6HitSegment segment = {entry->point_before, entry->point};
        if (!segments_hit(&segment, 1, defender, record)) continue;
        record->projectile = (int8_t)(index + 1);
        t6_projectile_landed(attacker, index);
        return true;
    }
    return false;
}

// Lows miss a jumping fighter: in classes 23 and 25 while the window of their move runs (up to a few frames short of its end), in
// classes 24 and 26 while they are airborne.
static bool jumps_over_low(const T6Fighter *defender, const T6Move *defender_move) {
    bool window_class = defender->state_class == CLASS_JUMP_A || defender->state_class == CLASS_AIR_GUARD_FIRST;
    bool air_class = defender->state_class == CLASS_JUMP_B || defender->state_class == CLASS_AIR_GUARD_LAST;
    bool in_window = defender_move->window_start <= defender->frame && defender->frame <= (int32_t)defender_move->window_end - JUMP_WINDOW_END_CUT.ticks;
    return (window_class && in_window) || (air_class && defender->in_air_window != 0);
}

static bool low_attack(uint32_t level) { return level == HIT_LEVEL_LOW_A || level == HIT_LEVEL_LOW_B || level == HIT_LEVEL_LOW_C; }

// The heights at which the attacker's attack can hit the defender; none when they evade it.
static uint32_t reach(const T6Fighter *attacker, const T6Fighter *defender, const T6Move *defender_move) {
    uint32_t level = attacker->hit_level;  // the attack height
    if (low_attack(level) && jumps_over_low(defender, defender_move)) return 0;  // low attacks go over a jumping defender
    bool move_off_ground =  // the state of the move, not of the fighter
        defender->in_air_window != 0 || t6_state_has(defender_move->vuln, STATE_LAUNCHED);
    if (level == HIT_LEVEL_AIR_ONLY && !move_off_ground) return 0;  // an air-only attack needs a defender who is off the ground
    if (t6_class_between(defender->state_class, CLASS_UNHITTABLE_FIRST, CLASS_UNHITTABLE_LAST)) return 0;  // FUN_001be02c
    if (defender->stance_rule == STANCE_HELD_LOW) level |= STATE_HURT_1;  // a held low stance makes every attack hit low too
    return defender->state & level & STATE_HURT_BITS;  // the heights that both the attack and the defender's body allow
}

static T6HitRecord *free_record(T6Fighter *defender) {
    for (int record_index = 0; record_index < T6_HIT_RECORDS; record_index++)  // loop through the records of the defender
        if ((defender->records[record_index].flags & T6_HIT_LIVE) == 0)  // first record that is not live is free
            return &defender->records[record_index];
    return NULL;  // no free record
}

// A fighter that does not update (slow motion) stops the hits of every fighter.
static bool fighters_update(const T6World *w) {
    for (int side = 0; side < T6_FIGHTER_COUNT; side++)
        if (!w->fighters[side]->force_update && w->fighters[side]->update_divider == T6_UPDATE_INACTIVE)  // does not update
            return false;
    return true;
}

// A move hits each target once.
static bool already_hit(const T6World *w, const T6Fighter *attacker, const T6Fighter *defender) {
    for (int target = 0; target < T6_HIT_TARGETS; target++)
        if (t6_object(w, attacker->hit_targets[target]) == defender) return true;  // defender is already a target of this move
    return false;
}

static void land_hit(const T6World *w, T6Fighter *attacker, T6Fighter *defender, T6HitRecord *record) {
    for (int target = 0; target < T6_HIT_TARGETS && record->projectile == 0; target++) {  // loop through the targets of the attack
        if (attacker->hit_targets[target] < 0) {  // first empty slot
            attacker->hit_targets[target] = (int16_t)t6_object_index(w, defender);  // the move cannot hit them again
            break;
        }
    }
    defender->hit_taken = 1;  // defender took a hit
    defender->hit_this_move = 1;  // and remembers it for this move
    attacker->hit_landed = 1;  // attacker landed a hit
    attacker->landed_this_move = 1;  // landed in this move, kept until the move changes
    attacker->landed_since_move_start = 1;
    record->attacker = (int16_t)t6_object_index(w, attacker);  // the record belongs to the attacker
    record->flags |= T6_HIT_LIVE;  // mark the record as a real hit
    const T6Projectile *projectile = t6_record_projectile(attacker, record);
    int16_t damage = projectile ? projectile->damage : attacker->damage;
    if (damage != 0 || defender->in_air_window != 0)  // damaging or juggle hit: lock out more hits for a few frames
        defender->hit_lockout = (int16_t)HIT_LOCKOUT.ticks;
}

// The attack whiffs when its last active frame passes with no hit.
void t6_hit_register(T6World *w, T6Fighter *attacker, T6Fighter *defender) {
    const T6Move *attacker_move = t6_move_at(w, attacker->move);  // moves of both sides
    const T6Move *defender_move = t6_move_at(w, defender->move);
    T6HitRecord *record = free_record(defender);  // a free record for the hit
    bool updating = record != NULL && (attacker->kind != T6_KIND_FIGHTER || fighters_update(w));
    bool open = updating && !already_hit(w, attacker, defender);  // the hit can open: free record, target not yet hit
    if ((open && reach(attacker, defender, defender_move) != 0  // height and shape both fit: the hit lands
            && t6_hit_geometry(w, attacker, defender, record))
        || (updating && projectile_hits(attacker, defender, record)))
        land_hit(w, attacker, defender, record);
    if (attacker_move->last_active == attacker->frame && attacker->landed_this_move == 0)  // last active frame, nothing landed
        attacker->whiffed = 1;
}

void t6_hit_detection_pass(T6World *w) {
    T6Fighter *first = w->fighters[0], *second = w->fighters[1];  // the two fighters
    t6_hit_register(w, first, second);  // first attacks second
    t6_hit_register(w, second, first);  // second attacks first
    for (int32_t extra = 0; extra < t6_extra_count(w); extra++) {  // loop through the extra objects
        t6_hit_register(w, first, t6_extra_entry(w, extra));  // both fighters can hit each extra
        t6_hit_register(w, second, t6_extra_entry(w, extra));
    }
}

static void records_clear_of(T6World *w, T6Fighter *f) { t6_hit_records_clear(w, f); }
static void attack_direction_of(T6World *w, T6Fighter *f) { (void)w; t6_attack_direction(&f->hit); }
static void hitbox_starts_of(T6World *w, T6Fighter *f) { t6_hitbox_starts(f, t6_move_at(w, f->move)); }
static void hit_points_of(T6World *w, T6Fighter *f) {
    t6_hit_points(f, t6_move_at(w, f->move));
    t6_projectiles_step(w, f);
}

void t6_hit_records_pass(T6World *w) { t6_each_object(w, records_clear_of); }  // clear the hit records of all objects

static void results_clear_of(T6World *w, T6Fighter *f) {
    (void)w;
    f->ko = 0;  // clear the results of the frame for this object
    f->damage_absolute = 0;
    f->guarded = 0;
    f->clean_hit = 0;
    f->counter_hit = 0;
}

void t6_clear_results_pass(T6World *w) { t6_each_object(w, results_clear_of); }  // clear the results of all objects

void t6_attack_direction_pass(T6World *w) { t6_each_object(w, attack_direction_of); }  // attack direction of all objects

void t6_hitbox_starts_pass(T6World *w) { t6_each_object(w, hitbox_starts_of); }  // hitbox starts of all objects

void t6_hurtboxes_pass(T6World *w) { t6_each_object(w, hit_points_of); }  // hurtbox and hitbox points of all objects
