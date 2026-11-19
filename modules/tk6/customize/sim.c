// Stock TK6 customize sim (customize.wasm): side 0's pad steps a menu over the fighter's shop items and dresses the
// loadout, starting from what the loadout wears. Button 3 or Start is done: the view says so, and the match ends as winner 0
// a few ticks later, once the presenter has saved the outfit. Button 4 backs out at once (winner -1).
#include <string.h>

#include "customize/shop.h"
#include "customize/view.h"
#include "openwavu.h"
#include "ow_db.h"
#include "sqlite3.h"

static const char DB_PATH[] = "tk6.db";
static const uint32_t SAVE_TICKS = 8;  // ticks between done and the match end; the presenter saves in a frame between

static T6Shop shop;  // read at init, never changed
static T6CustomizeView view;
static uint8_t base_colours[T6_COLOUR_CHANNELS];  // the costume's own
static uint32_t held = ~0u;  // a button held from the app's pick is not a press
static enum { EDITING, SAVING, ENDED } phase;  // SAVING: done, waiting SAVE_TICKS for the presenter
static uint32_t saving_ticks;

static int32_t fail(const char *why) {
    ow_log((OwStr){(uint32_t)strlen(why), why});
    return 1;
}

OW_EXPORT(ow_sim_init) int32_t ow_sim_init(void) {
    view.version = T6_CUSTOMIZE_VIEW_VERSION;
    if (ow_loadout(0, &view.loadout, sizeof view.loadout) != (int32_t)sizeof view.loadout) return fail("customize: the loadout does not read");
    view.loadout.character[T6_NAME_BYTES - 1] = 0;
    sqlite3 *db = ow_db_open(DB_PATH, sizeof DB_PATH - 1);
    if (!db) return fail("customize: the db does not open");
    t6_costume_colours(db, view.loadout.character, view.loadout.costume, base_colours);
    const char *failed = t6_shop_load(db, view.loadout.character, &shop);
    if (failed) return fail(failed);
    sqlite3_close(db);
    t6_shop_chosen(&shop, &view.loadout, view.chosen);
    t6_shop_dress(&shop, view.chosen, base_colours, &view.loadout);
    return 0;
}

// Up and down pick the row, left and right its item.
static void step_menu(uint32_t pressed) {
    uint32_t rows = (uint32_t)shop.category_count;
    if (pressed & OW_PAD_UP) view.row = (view.row + rows - 1) % rows;
    if (pressed & OW_PAD_DOWN) view.row = (view.row + 1) % rows;
    if (pressed & (OW_PAD_LEFT | OW_PAD_RIGHT)) {
        int category = shop.categories[view.row];
        view.chosen[category] = (int16_t)t6_shop_next(&shop, category, view.chosen[category], pressed & OW_PAD_LEFT ? -1 : 1);
        t6_shop_dress(&shop, view.chosen, base_colours, &view.loadout);
    }
}

OW_EXPORT(ow_sim_step) void ow_sim_step(uint32_t pad0, uint32_t pad1) {
    (void)pad1;
    uint32_t pressed = pad0 & ~held;
    held = pad0;
    switch (phase) {
    case ENDED: return;
    case SAVING:
        if (++saving_ticks < SAVE_TICKS) return;
        phase = ENDED;
        ow_event(OW_EVENT_MATCH_END, 0, 0);
        return;
    case EDITING: break;
    }
    if (shop.category_count > 0) step_menu(pressed);
    if (pressed & (OW_PAD_BUTTON_3 | OW_PAD_START)) {
        view.done = 1;
        phase = SAVING;
    } else if (pressed & OW_PAD_BUTTON_4) {
        phase = ENDED;
        ow_event(OW_EVENT_MATCH_END, -1, 0);
    }
}

extern uint8_t __global_base[], __data_end[];  // set by the linker
OW_EXPORT(ow_sim_state) void *ow_sim_state(void) { return __global_base; }
OW_EXPORT(ow_sim_state_size) uint32_t ow_sim_state_size(void) { return (uint32_t)(__data_end - __global_base); }
OW_EXPORT(ow_sim_view) const void *ow_sim_view(void) { return &view; }
OW_EXPORT(ow_sim_view_size) uint32_t ow_sim_view_size(void) { return sizeof view; }
