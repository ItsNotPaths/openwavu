#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include "gamerender/outfit.h"
#include "openwavu.h"
#include "sqlite3.h"

enum {
    BODY_CHANNEL = T6_COLOUR_CHANNELS,  // the body model's own sets: 1 paints hair on the scalp
    SCALP_HAIR_SET = 1,
};

uint32_t t6_asset_of(const unsigned char *path) {
    return path ? ow_asset((OwStr){(uint32_t)strlen((const char *)path), (const char *)path}) : 0;
}

// A part row's glb, once; texture_sets: its colour channels.
static void add_part(T6Outfit *outfit, int side, const unsigned char *row, const unsigned char *file, const uint8_t texture_sets[T6_TEXTURE_CHANNELS]) {
    for (int at = 0; at < outfit->part_count; at++)
        if (strcmp(outfit->parts[at].row, (const char *)row) == 0) return;
    if (outfit->part_count == T6_OUTFIT_PARTS_MAX) return;
    T6OutfitPart *part = &outfit->parts[outfit->part_count];
    snprintf(part->row, sizeof part->row, "%s", (const char *)row);
    snprintf(part->id, sizeof part->id, "%d:%s", side + 1, part->row);
    part->asset = t6_asset_of(file);
    memcpy(part->texture_sets, texture_sets, sizeof part->texture_sets);
    if (part->asset) outfit->part_count++;
}

// A body mesh a worn item covers, once.
static void hide_body_mesh(T6Outfit *outfit, uint32_t node) {
    const T6OutfitPart *body = &outfit->parts[0];
    for (int at = 0; at < outfit->hidden_count; at++)
        if (outfit->hidden[at].node == node) return;
    if (outfit->hidden_count == T6_OUTFIT_HIDDEN_MAX) return;
    T6OutfitHidden *hidden = &outfit->hidden[outfit->hidden_count++];
    hidden->asset = body->asset;
    hidden->node = node;
    snprintf(hidden->id, sizeof hidden->id, "%s/%u", body->id, node);
}

void t6_outfit_load(sqlite3 *db, int side, const T6Loadout *loadout, const T6WornSlot worn[T6_WORN_SLOTS], T6Outfit *out) {
    *out = (T6Outfit){};
    uint8_t palette[T6_TEXTURE_CHANNELS] = {};
    memcpy(palette, loadout->colours, T6_COLOUR_CHANNELS);
    sqlite3_stmt *rows;
    if (sqlite3_prepare_v2(db, "SELECT id, file FROM part WHERE character = ?1 AND slot = 'body'", -1, &rows, NULL) != SQLITE_OK) return;
    sqlite3_bind_text(rows, 1, loadout->character, -1, SQLITE_STATIC);
    if (sqlite3_step(rows) == SQLITE_ROW) add_part(out, side, sqlite3_column_text(rows, 0), sqlite3_column_text(rows, 1), palette);
    sqlite3_finalize(rows);
    if (out->part_count == 0) return;
    sqlite3_stmt *hidden;
    const char *query = "SELECT part.id, part.file, item_part.scalp_hair, item.colour_0, item.colour_1, item.colour_2 FROM item "
                        "JOIN item_part ON item_part.item = item.key LEFT JOIN part ON part.id = item_part.part "
                        "WHERE item.rowid = ?1 AND item_part.number = ?2";
    if (sqlite3_prepare_v2(db, query, -1, &rows, NULL) != SQLITE_OK) return;
    query = "SELECT node FROM item_hidden_mesh JOIN item ON item.key = item_hidden_mesh.item WHERE item.rowid = ?1";
    if (sqlite3_prepare_v2(db, query, -1, &hidden, NULL) != SQLITE_OK) {
        sqlite3_finalize(rows);
        return;
    }
    bool scalp_hair = false;
    for (int slot = 0; slot < T6_WORN_SLOTS; slot++) {
        if (!worn[slot].item) continue;
        sqlite3_reset(rows);
        sqlite3_bind_int(rows, 1, worn[slot].item);
        sqlite3_bind_int(rows, 2, worn[slot].part);
        if (sqlite3_step(rows) == SQLITE_ROW) {
            uint8_t texture_sets[T6_TEXTURE_CHANNELS];
            memcpy(texture_sets, palette, sizeof texture_sets);
            for (int channel = 0; channel < T6_COLOUR_CHANNELS; channel++)
                if (sqlite3_column_type(rows, 3 + channel) != SQLITE_NULL) texture_sets[channel] = (uint8_t)sqlite3_column_int(rows, 3 + channel);
            if (sqlite3_column_type(rows, 0) != SQLITE_NULL) add_part(out, side, sqlite3_column_text(rows, 0), sqlite3_column_text(rows, 1), texture_sets);
            scalp_hair |= sqlite3_column_int(rows, 2) != 0;
        }
        sqlite3_reset(hidden);
        sqlite3_bind_int(hidden, 1, worn[slot].item);
        while (sqlite3_step(hidden) == SQLITE_ROW) hide_body_mesh(out, (uint32_t)sqlite3_column_int(hidden, 0));
    }
    sqlite3_finalize(rows);
    sqlite3_finalize(hidden);
    if (scalp_hair)
        for (int at = 0; at < out->part_count; at++) out->parts[at].texture_sets[BODY_CHANNEL] = SCALP_HAIR_SET;
}

uint32_t t6_outfit_nodes(const T6Outfit *outfit, OwNode template, OwNode *nodes, uint32_t max) {
    uint32_t count = 0;
    for (int at = 0; at < outfit->part_count && count < max; at++) {
        OwNode *node = &nodes[count++];
        *node = template;
        node->asset = outfit->parts[at].asset;
        memcpy(node->id, outfit->parts[at].id, sizeof node->id);
        memcpy(node->texture_sets, outfit->parts[at].texture_sets, sizeof node->texture_sets);
    }
    for (int at = 0; at < outfit->hidden_count && count < max; at++) {
        const T6OutfitHidden *hidden = &outfit->hidden[at];
        nodes[count] = (OwNode){.asset = hidden->asset, .part = hidden->node, .bone_offset = template.bone_offset,
                                .flags = OW_NODE_HIDDEN, .class = template.class};
        memcpy(nodes[count++].id, hidden->id, sizeof nodes[0].id);
    }
    return count;
}
