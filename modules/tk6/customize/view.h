// The customize sim's view (customize.wasm -> customize_render.wasm): the loadout as dressed so far and the menu.
#ifndef T6_CUSTOMIZE_VIEW_H
#define T6_CUSTOMIZE_VIEW_H

#include <stdint.h>

#include "loadout.h"

enum { T6_CUSTOMIZE_VIEW_VERSION = 1 };

typedef struct {
    uint32_t version;  // T6_CUSTOMIZE_VIEW_VERSION
    T6Loadout loadout;
    uint32_t row;                         // the cursor: an index into the shop's categories
    int16_t chosen[T6_ITEM_CATEGORIES];   // shop item index per category, -1: the costume's own
} T6CustomizeView;

#endif
