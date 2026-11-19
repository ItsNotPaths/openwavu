// The stock TK6 loadout: one side's pick, in the pack's own format. app.wasm makes it, the sim reads it at init
// (ow_loadout) and checks it against the db.
#ifndef T6_LOADOUT_H
#define T6_LOADOUT_H

#include <stdint.h>

enum { T6_NAME_BYTES = 32, T6_ITEM_CATEGORIES = 23, T6_COLOUR_CHANNELS = 3 };

typedef struct {
    char character[T6_NAME_BYTES];  // a db character id, NUL-terminated
    uint32_t costume;               // 1 = the first
    uint16_t shop_items[T6_ITEM_CATEGORIES];  // shop_item item numbers worn over the costume, 0 = none
    uint8_t colours[T6_COLOUR_CHANNELS];      // the texture set of each part colour channel (costume_colour, shop_item colour_n)
} T6Loadout;

// A saved outfit: a T6Loadout as the save outfits/<character>/<number>. The app puts the name customize saves to in the
// save T6_OUTFIT_TARGET.
#define T6_OUTFITS "outfits/"
#define T6_OUTFIT_TARGET "customize/target"
enum { T6_OUTFIT_NAME_BYTES = 64 };

#endif
