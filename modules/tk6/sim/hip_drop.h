#pragma once

#include "sim/limb.h"

// Hip drop: lowers the body (base y, root world y) toward the floor target and sets the pelvis and spine
// twists (T6HipDrop). The limb_env's `hip_bias` adds the foot height to the target.
void t6_limb_drop(const T6LimbRig *limb_rig, T6LimbBody *body);
