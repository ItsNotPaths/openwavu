// What a TK6 loadout wears, by the sim's own t6_wear. Usage: tk6_wear tk6.db character costume [shop item ...]
// Prints "slot slot= file_slot= kind=" per filled slot (file_slot -1: no model), then "kinds K ..." for every worn kind.
#include <stdio.h>
#include <stdlib.h>

#include "gameplay/wear.h"

int main(int count, char **arguments) {
    if (count < 4 || count - 4 > T6_ITEM_CATEGORIES) {
        fprintf(stderr, "usage: tk6_wear tk6.db character costume [shop item ...]\n");
        return 2;
    }
    sqlite3 *db;
    if (sqlite3_open_v2(arguments[1], &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) return 1;
    T6Loadout loadout = {.costume = (uint32_t)atoi(arguments[3])};
    snprintf(loadout.character, sizeof loadout.character, "%s", arguments[2]);
    for (int pick = 4; pick < count; pick++) loadout.shop_items[pick - 4] = (uint16_t)strtol(arguments[pick], NULL, 0);
    T6Worn worn;
    const char *failed = t6_wear(db, &loadout, &worn);
    if (failed) {
        fprintf(stderr, "%s\n", failed);
        return 1;
    }
    sqlite3_stmt *part;
    sqlite3_prepare_v2(db, "SELECT coalesce(file_slot, -1), kind FROM item_part JOIN item ON item.key = item_part.item "
                           "WHERE item.rowid = ?1 AND item_part.number = ?2", -1, &part, NULL);
    for (int slot = 0; slot < T6_WORN_SLOTS; slot++) {
        if (!worn.slots[slot].item) continue;
        sqlite3_reset(part);
        sqlite3_bind_int(part, 1, worn.slots[slot].item);
        sqlite3_bind_int(part, 2, worn.slots[slot].part);
        if (sqlite3_step(part) == SQLITE_ROW) printf("slot slot=%d file_slot=%d kind=%d\n", slot, sqlite3_column_int(part, 0), sqlite3_column_int(part, 1));
    }
    sqlite3_finalize(part);
    printf("kinds");
    for (uint32_t kind = 0; kind < T6_PART_KINDS; kind++)
        if (t6_wears_kind(worn.kinds, kind)) printf(" %u", kind);
    printf("\n");
    sqlite3_close(db);
    return 0;
}
