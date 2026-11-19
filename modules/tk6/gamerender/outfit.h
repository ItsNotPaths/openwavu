// What a fighter wears as scene nodes: the body, a part per worn slot, and the body meshes the worn items cover. The
// match presenter and the customize screen draw it alike.
#ifndef T6_OUTFIT_H
#define T6_OUTFIT_H

#include "loadout.h"
#include "ow_scene.h"
#include "sim/worn.h"

enum { T6_OUTFIT_PARTS_MAX = 1 + T6_WORN_SLOTS, T6_OUTFIT_HIDDEN_MAX = 64 };
enum { T6_TEXTURE_CHANNELS = T6_COLOUR_CHANNELS + 1 };  // the part colour channels, then the body's own set
static_assert(T6_TEXTURE_CHANNELS == sizeof ((OwNode){}).texture_sets);

typedef struct {
    char id[32];   // the scene node's
    char row[32];  // the part row's
    uint32_t asset;
    uint8_t texture_sets[T6_TEXTURE_CHANNELS];  // per colour channel: the item's own colours, else the loadout's
} T6OutfitPart;

typedef struct {
    char id[32];           // the scene node's
    uint32_t asset, node;  // node: glb node index + 1
} T6OutfitHidden;

typedef struct {
    T6OutfitPart parts[T6_OUTFIT_PARTS_MAX];  // the body first
    int part_count;
    T6OutfitHidden hidden[T6_OUTFIT_HIDDEN_MAX];
    int hidden_count;
} T6Outfit;

typedef struct sqlite3 sqlite3;
// The ow_asset id of a pack path; 0 for none.
uint32_t t6_asset_of(const unsigned char *path);
// side names the nodes ("1:kazuya_body"), so two fighters in one outfit stay apart.
void t6_outfit_load(sqlite3 *db, int side, const T6Loadout *loadout, const T6WornSlot worn[T6_WORN_SLOTS], T6Outfit *out);
// The parts as nodes from template (transform, pose, flags), then the hidden body meshes; returns how many, at most max.
uint32_t t6_outfit_nodes(const T6Outfit *outfit, OwNode template, OwNode *nodes, uint32_t max);

#endif
