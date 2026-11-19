// Stock TK6 customize sim (customize.wasm): side 0's pad steps a menu over the fighter's shop items and dresses the
// loadout. Button 3 or Start ends it as done (winner 0), button 4 as backed out (winner -1).
#include <string.h>

#include "customize/shop.h"
#include "customize/view.h"
#include "openwavu.h"
#include "ow_db.h"
#include "sqlite3.h"

static const char DB_PATH[] = "tk6.db";

static T6Shop shop;  // read at init, never changed
static T6CustomizeView view;
static uint8_t base_colours[T6_COLOUR_CHANNELS];  // the costume's, from the loadout the app gave
static uint32_t held = ~0u;  // a button held from the app's pick is not a press
static bool ended;

OW_EXPORT(ow_sim_init) int32_t ow_sim_init(void) {
    view.version = T6_CUSTOMIZE_VIEW_VERSION;
    if (ow_loadout(0, &view.loadout, sizeof view.loadout) != (int32_t)sizeof view.loadout) return 1;
    view.loadout.character[T6_NAME_BYTES - 1] = 0;
    memcpy(base_colours, view.loadout.colours, sizeof base_colours);
    sqlite3 *db = ow_db_open(DB_PATH, sizeof DB_PATH - 1);
    if (!db) return 1;
    const char *failed = t6_shop_load(db, view.loadout.character, &shop);
    sqlite3_close(db);
    if (failed) return 1;
    for (int category = 0; category < T6_ITEM_CATEGORIES; category++) view.chosen[category] = -1;
    t6_shop_dress(&shop, view.chosen, base_colours, &view.loadout);
    return 0;
}

OW_EXPORT(ow_sim_step) void ow_sim_step(uint32_t pad0, uint32_t pad1) {
    (void)pad1;
    uint32_t pressed = pad0 & ~held;
    held = pad0;
    if (ended || shop.category_count == 0) return;
    uint32_t rows = (uint32_t)shop.category_count;
    if (pressed & OW_PAD_UP) view.row = (view.row + rows - 1) % rows;
    if (pressed & OW_PAD_DOWN) view.row = (view.row + 1) % rows;
    if (pressed & (OW_PAD_LEFT | OW_PAD_RIGHT)) {
        int category = shop.categories[view.row];
        view.chosen[category] = (int16_t)t6_shop_next(&shop, category, view.chosen[category], pressed & OW_PAD_LEFT ? -1 : 1);
        t6_shop_dress(&shop, view.chosen, base_colours, &view.loadout);
    }
    if (pressed & (OW_PAD_BUTTON_3 | OW_PAD_START | OW_PAD_BUTTON_4)) {
        ended = true;
        ow_event(OW_EVENT_MATCH_END, pressed & OW_PAD_BUTTON_4 ? -1 : 0, 0);
    }
}

extern uint8_t __global_base[], __data_end[];  // set by the linker
OW_EXPORT(ow_sim_state) void *ow_sim_state(void) { return __global_base; }
OW_EXPORT(ow_sim_state_size) uint32_t ow_sim_state_size(void) { return (uint32_t)(__data_end - __global_base); }
OW_EXPORT(ow_sim_view) const void *ow_sim_view(void) { return &view; }
OW_EXPORT(ow_sim_view_size) uint32_t ow_sim_view_size(void) { return sizeof view; }
