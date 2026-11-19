#include <stdio.h>
#include <string.h>

#include "customize/shop.h"
#include "sqlite3.h"

const char *t6_shop_load(sqlite3 *db, const char *character, T6Shop *out) {
    *out = (T6Shop){};
    sqlite3_stmt *rows;
    const char *query = "SELECT shop_item.name, item_number, item_category.code, item_category.name, shop_item.colour_0, shop_item.colour_1, shop_item.colour_2 "
                        "FROM shop_item JOIN item ON item.key = shop_item.item JOIN item_category ON item_category.name = item.category "
                        "WHERE shop_item.character = ?1 GROUP BY item_number ORDER BY item_category.code, min(shop_item.number)";
    if (sqlite3_prepare_v2(db, query, -1, &rows, NULL) != SQLITE_OK) return sqlite3_errmsg(db);
    sqlite3_bind_text(rows, 1, character, -1, SQLITE_STATIC);
    while (out->count < T6_SHOP_ITEMS_MAX && sqlite3_step(rows) == SQLITE_ROW) {
        int category = sqlite3_column_int(rows, 2);
        if (category < 0 || category >= T6_ITEM_CATEGORIES) continue;
        T6ShopItem *item = &out->items[out->count++];
        snprintf(item->name, sizeof item->name, "%s", (const char *)sqlite3_column_text(rows, 0));
        item->item_number = (uint16_t)sqlite3_column_int(rows, 1);
        item->category = (uint8_t)category;
        for (int channel = 0; channel < T6_COLOUR_CHANNELS; channel++)
            item->colours[channel] = sqlite3_column_type(rows, 4 + channel) == SQLITE_NULL ? -1 : (int16_t)sqlite3_column_int(rows, 4 + channel);
        if (!out->category_names[category][0]) {
            snprintf(out->category_names[category], sizeof out->category_names[category], "%s", (const char *)sqlite3_column_text(rows, 3));
            out->categories[out->category_count++] = (uint8_t)category;
        }
    }
    sqlite3_finalize(rows);
    return NULL;
}

int t6_shop_next(const T6Shop *shop, int category, int chosen, int step) {
    int from = chosen >= 0 ? chosen + step : step > 0 ? 0 : shop->count - 1;
    for (int at = from; at >= 0 && at < shop->count; at += step)
        if (shop->items[at].category == category) return at;
    return -1;
}

void t6_shop_chosen(const T6Shop *shop, const T6Loadout *loadout, int16_t chosen[T6_ITEM_CATEGORIES]) {
    for (int category = 0; category < T6_ITEM_CATEGORIES; category++) chosen[category] = -1;
    for (int at = 0; at < shop->count; at++) {
        const T6ShopItem *item = &shop->items[at];
        if (item->item_number == loadout->shop_items[item->category] && chosen[item->category] < 0) chosen[item->category] = (int16_t)at;
    }
}

void t6_costume_colours(sqlite3 *db, const char *character, uint32_t costume, uint8_t colours[T6_COLOUR_CHANNELS]) {
    memset(colours, 0, T6_COLOUR_CHANNELS);
    sqlite3_stmt *row;
    if (sqlite3_prepare_v2(db, "SELECT colour_0, colour_1, colour_2 FROM costume_colour WHERE character = ?1 AND costume = ?2", -1, &row, NULL) != SQLITE_OK) return;
    sqlite3_bind_text(row, 1, character, -1, SQLITE_STATIC);
    sqlite3_bind_int(row, 2, (int)costume);
    if (sqlite3_step(row) == SQLITE_ROW) {
        for (int channel = 0; channel < T6_COLOUR_CHANNELS; channel++) colours[channel] = (uint8_t)sqlite3_column_int(row, channel);
    }
    sqlite3_finalize(row);
}

void t6_shop_dress(const T6Shop *shop, const int16_t chosen[T6_ITEM_CATEGORIES], const uint8_t base_colours[T6_COLOUR_CHANNELS],
                   T6Loadout *loadout) {
    memset(loadout->shop_items, 0, sizeof loadout->shop_items);
    memcpy(loadout->colours, base_colours, sizeof loadout->colours);
    for (int category = 0; category < T6_ITEM_CATEGORIES; category++) {
        if (chosen[category] < 0) continue;
        const T6ShopItem *item = &shop->items[chosen[category]];
        loadout->shop_items[category] = item->item_number;
        for (int channel = 0; channel < T6_COLOUR_CHANNELS; channel++)
            if (item->colours[channel] >= 0) loadout->colours[channel] = (uint8_t)item->colours[channel];
    }
}
