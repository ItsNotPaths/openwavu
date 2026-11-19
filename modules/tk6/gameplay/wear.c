// What a loadout wears, in the game's steps (tk6decomp docs/worn_parts.md 3): the costume's items, the shop picks over
// them, the hair rule, then the 72 slots by the remove and add rules.
#include "gameplay/wear.h"

#include <stdio.h>
#include <string.h>

enum {
    HEAD = 0, HAIR_BASE = 17, HAIR_FRONT_FIRST = 18, HAIR_FRONT_LAST = 20, HAIR_BACK = 21,
    ITEM_PARTS_MAX = 16, ITEM_RULES_MAX = 64,
};

typedef struct {
    int32_t number, slot, kind;
} Part;

typedef struct {
    bool adds;
    int64_t family;
    int32_t slot;
} Rule;

typedef struct {
    int64_t row;  // 0 = none
    int64_t family;
    int32_t hair_group;
    bool empties_slots;
    Part parts[ITEM_PARTS_MAX];
    uint32_t part_count;
    Rule rules[ITEM_RULES_MAX];
    uint32_t rule_count;
} Equipped;

static char failure[160];

static const char *fail(const char *what, int64_t row) {
    snprintf(failure, sizeof failure, "wear: %s (item row %lld)", what, (long long)row);
    return failure;
}

#define ITEM_OF_CATEGORY "SELECT item.rowid, item_category.code FROM item JOIN item_category ON item_category.name = item.category "

// Each item of the costume goes in its category; the file's last one wins (rowid order).
static const char *costume_items(sqlite3 *db, const char *character, const char *costume, int64_t equipped[T6_ITEM_CATEGORIES],
                                 int32_t only_category) {
    sqlite3_stmt *rows;
    const char *sql = ITEM_OF_CATEGORY "JOIN costume_item ON costume_item.item = item.key "
                      "WHERE costume_item.character = ?1 AND costume_item.costume = ?2 ORDER BY item.rowid";
    if (sqlite3_prepare_v2(db, sql, -1, &rows, NULL) != SQLITE_OK) return "wear: costume_item does not read";
    sqlite3_bind_text(rows, 1, character, -1, SQLITE_STATIC);
    sqlite3_bind_text(rows, 2, costume, -1, SQLITE_STATIC);
    while (sqlite3_step(rows) == SQLITE_ROW) {
        int32_t category = sqlite3_column_int(rows, 1);
        if (category < T6_ITEM_CATEGORIES && (only_category < 0 || category == only_category))
            equipped[category] = sqlite3_column_int64(rows, 0);
    }
    sqlite3_finalize(rows);
    return NULL;
}

static const char *shop_items(sqlite3 *db, const T6Loadout *loadout, int64_t equipped[T6_ITEM_CATEGORIES]) {
    sqlite3_stmt *row;
    const char *sql = ITEM_OF_CATEGORY "JOIN shop_item ON shop_item.item = item.key "
                      "WHERE shop_item.character = ?1 AND shop_item.item_number = ?2 LIMIT 1";
    if (sqlite3_prepare_v2(db, sql, -1, &row, NULL) != SQLITE_OK) return "wear: shop_item does not read";
    sqlite3_bind_text(row, 1, loadout->character, -1, SQLITE_STATIC);
    for (uint32_t pick = 0; pick < T6_ITEM_CATEGORIES; pick++) {
        if (loadout->shop_items[pick] == 0) continue;
        sqlite3_reset(row);
        sqlite3_bind_int(row, 2, loadout->shop_items[pick]);
        if (sqlite3_step(row) != SQLITE_ROW) continue;  // an unknown pick wears nothing
        int32_t category = sqlite3_column_int(row, 1);
        if (category < T6_ITEM_CATEGORIES) equipped[category] = sqlite3_column_int64(row, 0);
    }
    sqlite3_finalize(row);
    return NULL;
}

static const char *read_parts(sqlite3 *db, sqlite3_value *key, Equipped *out) {
    sqlite3_stmt *parts;
    if (sqlite3_prepare_v2(db, "SELECT number, slot, kind FROM item_part WHERE item = ?1 ORDER BY number", -1, &parts, NULL) != SQLITE_OK)
        return "wear: item_part does not read";
    sqlite3_bind_value(parts, 1, key);
    const char *failed = NULL;
    while (!failed && sqlite3_step(parts) == SQLITE_ROW) {
        if (out->part_count == ITEM_PARTS_MAX) failed = fail("too many parts", out->row);
        else out->parts[out->part_count++] = (Part){sqlite3_column_int(parts, 0), sqlite3_column_int(parts, 1), sqlite3_column_int(parts, 2)};
    }
    sqlite3_finalize(parts);
    return failed;
}

static const char *read_rules(sqlite3 *db, sqlite3_value *key, Equipped *out) {
    sqlite3_stmt *rules;
    if (sqlite3_prepare_v2(db, "SELECT adds, family, slot FROM item_slot_rule WHERE item = ?1 ORDER BY number", -1, &rules, NULL) != SQLITE_OK)
        return "wear: item_slot_rule does not read";
    sqlite3_bind_value(rules, 1, key);
    const char *failed = NULL;
    while (!failed && sqlite3_step(rules) == SQLITE_ROW) {
        if (out->rule_count == ITEM_RULES_MAX) failed = fail("too many slot rules", out->row);
        else out->rules[out->rule_count++] = (Rule){sqlite3_column_int(rules, 0) != 0, sqlite3_column_int64(rules, 1), sqlite3_column_int(rules, 2)};
    }
    sqlite3_finalize(rules);
    return failed;
}

static const char *read_item(sqlite3 *db, int64_t row, Equipped *out) {
    *out = (Equipped){.row = row};
    if (row == 0) return NULL;
    sqlite3_stmt *item;
    if (sqlite3_prepare_v2(db, "SELECT family, hair_group, empties_slots, key FROM item WHERE rowid = ?1", -1, &item, NULL) != SQLITE_OK)
        return "wear: item does not read";
    sqlite3_bind_int64(item, 1, row);
    const char *failed = NULL;
    if (sqlite3_step(item) != SQLITE_ROW) failed = fail("no such item", row);
    if (!failed) {
        out->family = sqlite3_column_int64(item, 0);
        out->hair_group = sqlite3_column_int(item, 1);
        out->empties_slots = sqlite3_column_int(item, 2) != 0;
        failed = read_parts(db, sqlite3_column_value(item, 3), out);
    }
    if (!failed) failed = read_rules(db, sqlite3_column_value(item, 3), out);
    sqlite3_finalize(item);
    return failed;
}

static bool any_equipped(const Equipped equipped[T6_ITEM_CATEGORIES], int32_t first, int32_t last) {
    for (int32_t category = first; category <= last; category++)
        if (equipped[category].row) return true;
    return false;
}

// Built hair wins over the costume's hair or a hat; hair pieces that do not fit together give the costume's head back.
static const char *hair_rule(sqlite3 *db, const T6Loadout *loadout, Equipped equipped[T6_ITEM_CATEGORIES]) {
    if (equipped[HEAD].row && any_equipped(equipped, HAIR_BASE, HAIR_BACK)) equipped[HEAD] = (Equipped){0};
    const Equipped *base = &equipped[HAIR_BASE], *back = &equipped[HAIR_BACK];
    bool fronts_without_base = !base->row && any_equipped(equipped, HAIR_FRONT_FIRST, HAIR_FRONT_LAST);
    bool back_differs = back->row && back->hair_group != (base->row ? base->hair_group : -1);
    if (!fronts_without_base && !back_differs) return NULL;
    for (int32_t category = HAIR_BASE; category <= HAIR_BACK; category++) equipped[category] = (Equipped){0};
    int64_t rows[T6_ITEM_CATEGORIES] = {0};
    const char *failed = costume_items(db, loadout->character, loadout->costume == 1 ? "1" : "2", rows, HEAD);
    return failed ? failed : read_item(db, rows[HEAD], &equipped[HEAD]);
}

static bool named_by_rule(const Equipped equipped[T6_ITEM_CATEGORIES], bool adds, int64_t family, int32_t slot) {
    for (int32_t category = 0; category < T6_ITEM_CATEGORIES; category++)
        for (uint32_t index = 0; index < equipped[category].rule_count; index++) {
            const Rule *rule = &equipped[category].rules[index];
            if (rule->adds == adds && rule->family == family && rule->slot == slot) return true;
        }
    return false;
}

// Two passes over the categories: parts no remove rule names, then parts an add rule names; a slot keeps its first
// part. Emblem items empty their slots last.
static void fill_slots(const Equipped equipped[T6_ITEM_CATEGORIES], T6Worn *out) {
    int32_t kinds[T6_WORN_SLOTS] = {0};
    for (int pass = 0; pass < 2; pass++) {
        bool adds = pass == 1;
        for (int32_t category = 0; category < T6_ITEM_CATEGORIES; category++) {
            const Equipped *item = &equipped[category];
            for (uint32_t index = 0; index < item->part_count; index++) {
                const Part *part = &item->parts[index];
                if (part->slot < 0 || part->slot >= T6_WORN_SLOTS || out->slots[part->slot].item) continue;
                if (named_by_rule(equipped, adds, item->family, part->slot) != adds) continue;
                out->slots[part->slot] = (T6WornSlot){(int32_t)item->row, (uint8_t)part->number};
                kinds[part->slot] = part->kind;
            }
        }
    }
    for (int32_t category = 0; category < T6_ITEM_CATEGORIES; category++) {
        if (!equipped[category].empties_slots) continue;
        for (uint32_t index = 0; index < equipped[category].part_count; index++) {
            int32_t slot = equipped[category].parts[index].slot;
            if (slot >= 0 && slot < T6_WORN_SLOTS) out->slots[slot] = (T6WornSlot){0};
        }
    }
    for (int32_t slot = 0; slot < T6_WORN_SLOTS; slot++)
        if (out->slots[slot].item && kinds[slot] >= 0 && kinds[slot] < T6_PART_KINDS)
            out->kinds[kinds[slot] / 32] |= 1u << kinds[slot] % 32;
}

const char *t6_wear(sqlite3 *db, const T6Loadout *loadout, T6Worn *out) {
    *out = (T6Worn){0};
    char costume[12];
    snprintf(costume, sizeof costume, "%u", loadout->costume);
    int64_t rows[T6_ITEM_CATEGORIES] = {0};
    const char *failed = costume_items(db, loadout->character, costume, rows, -1);
    if (!failed) failed = shop_items(db, loadout, rows);
    static Equipped equipped[T6_ITEM_CATEGORIES];
    for (int32_t category = 0; category < T6_ITEM_CATEGORIES && !failed; category++) failed = read_item(db, rows[category], &equipped[category]);
    bool customized = false;
    for (uint32_t pick = 0; pick < T6_ITEM_CATEGORIES; pick++) customized |= loadout->shop_items[pick] != 0;
    if (!failed && customized) failed = hair_rule(db, loadout, equipped);
    if (!failed) fill_slots(equipped, out);
    return failed;
}
