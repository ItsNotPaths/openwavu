// A character's shop items for the customize screen (shop_item rows), read the same way by its sim and presenter.
#ifndef T6_SHOP_H
#define T6_SHOP_H

#include <stdint.h>

#include "loadout.h"

enum { T6_SHOP_ITEMS_MAX = 1024, T6_SHOP_NAME_BYTES = 48 };

typedef struct {
    char name[T6_SHOP_NAME_BYTES];
    uint16_t item_number;
    uint8_t category;
    int16_t colours[T6_COLOUR_CHANNELS];  // -1: the record leaves the channel alone
} T6ShopItem;

typedef struct {
    T6ShopItem items[T6_SHOP_ITEMS_MAX];  // by category, then shop order; one per item number (the sim wears the first)
    int count;
    char category_names[T6_ITEM_CATEGORIES][T6_SHOP_NAME_BYTES];  // empty: the character has none of it
    uint8_t categories[T6_ITEM_CATEGORIES];  // the screen's rows: the categories that have items
    int category_count;
} T6Shop;

typedef struct sqlite3 sqlite3;
// NULL or the failure.
const char *t6_shop_load(sqlite3 *db, const char *character, T6Shop *out);
// The category's item after chosen (-1: the costume's own) going step (+1, -1); past either end is the costume's own.
int t6_shop_next(const T6Shop *shop, int category, int chosen, int step);
// The shop items the loadout wears as chosen indexes, -1 where it wears the costume's own.
void t6_shop_chosen(const T6Shop *shop, const T6Loadout *loadout, int16_t chosen[T6_ITEM_CATEGORIES]);
// The costume's own colours (costume_colour); set 0 without a row.
void t6_costume_colours(sqlite3 *db, const char *character, uint32_t costume, uint8_t colours[T6_COLOUR_CHANNELS]);
// The loadout's shop items and colours: base_colours (the costume's), then those the chosen records set.
void t6_shop_dress(const T6Shop *shop, const int16_t chosen[T6_ITEM_CATEGORIES], const uint8_t base_colours[T6_COLOUR_CHANNELS],
                   T6Loadout *loadout);

#endif
