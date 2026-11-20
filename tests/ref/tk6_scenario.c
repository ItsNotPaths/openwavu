// Plays a TK6 match natively from a script file: the stock gameplay module's init and step with the host imports
// done here (pack files, params, loadouts). Usage: tk6_scenario pack_dir character_1 character_2 stage script [sql]
// sql: run on an in-memory copy of the pack db before the match loads, as a pack's db patch would change it.
// A character may wear shop items: lei/4=36 puts shop item number 36 in category 4.
// Script lines:
//   fight             step with no input until the fight phase
//   step N PAD1 PAD2  N frames with these OW_PAD_* words (hex); prints one state line a frame
//   save, load        keep the match state, go back to it
//   mark TEXT         echoes "mark TEXT"
//   ko                side 2's health to 0
//   floorbreak        a forced floor break, as a wall break gives
//   trace N           N frames with no input; prints "trace frame= level= limb_floor=", per side "side= move= move_frame= y= body="
//   place             prints "place", per side "side= x= z= facing="
// State line: "state frame= level=", per side "side= move= move_frame= bounds= air_window= health= x= y=".
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "gameplay/match.h"
#include "openwavu.h"
#include "ow_db.h"
#include "sim/fighter.h"
#include "sim/stage_break.h"
#include "sqlite3.h"

int32_t ow_sim_init(void);
uint8_t __global_base[1], __data_end[1];  // the wasm linker's state range; unused here

static const char *pack_dir, *stage, *characters[2], *sql;

static void pack_path(char *out, size_t size, const char *path, uint32_t length) {
    snprintf(out, size, "%s/%.*s", pack_dir, (int)length, path);
}

double ow_param_raw(const char *name, uint32_t name_length, double fallback) {
    if (name_length == 10 && memcmp(name, "round_time", 10) == 0) return 0;  // no clock: a scenario ends by its script
    return fallback;
}

int32_t ow_param_text_raw(const char *name, uint32_t name_length, char *buffer, uint32_t capacity) {
    if (name_length != 5 || memcmp(name, "stage", 5) != 0) return -1;
    uint32_t length = (uint32_t)strlen(stage);
    memcpy(buffer, stage, length < capacity ? length : capacity);
    return (int32_t)length;
}

int32_t ow_content_size_raw(const char *path, uint32_t length) {
    char full[1024];
    pack_path(full, sizeof full, path, length);
    FILE *file = fopen(full, "rb");
    if (!file) return -1;
    fseek(file, 0, SEEK_END);
    int32_t size = (int32_t)ftell(file);
    fclose(file);
    return size;
}

int32_t ow_content_read_raw(const char *path, uint32_t length, uint32_t offset, void *buffer, uint32_t capacity) {
    char full[1024];
    pack_path(full, sizeof full, path, length);
    FILE *file = fopen(full, "rb");
    if (!file) return -1;
    fseek(file, (long)offset, SEEK_SET);
    int32_t read = (int32_t)fread(buffer, 1, capacity, file);
    fclose(file);
    return read;
}

void ow_log_raw(const char *message, uint32_t length) { fprintf(stderr, "%.*s\n", (int)length, message); }
uint64_t ow_match_seed(void) { return 7; }
void ow_event(uint32_t kind, int32_t a, int32_t b) {}

int32_t ow_loadout(uint32_t side, void *buffer, uint32_t capacity) {
    T6Loadout loadout = {.costume = 1};
    const char *items = strchr(characters[side], '/');
    int name_length = items ? (int)(items - characters[side]) : (int)strlen(characters[side]);
    snprintf(loadout.character, sizeof loadout.character, "%.*s", name_length, characters[side]);
    for (unsigned category, item; items && sscanf(items, "/%u=%u", &category, &item) == 2; items = strchr(items + 1, '/'))
        if (category < T6_ITEM_CATEGORIES) loadout.shop_items[category] = (uint16_t)item;
    if (capacity < sizeof loadout) return -1;
    memcpy(buffer, &loadout, sizeof loadout);
    return sizeof loadout;
}

sqlite3 *ow_db_open(const char *path, uint32_t length) {
    char full[1024];
    pack_path(full, sizeof full, path, length);
    sqlite3 *file, *db;
    if (sqlite3_open_v2(full, &file, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) return NULL;
    if (!sql) return file;
    sqlite3_open(":memory:", &db);
    sqlite3_backup *copy = sqlite3_backup_init(db, "main", file, "main");
    sqlite3_backup_step(copy, -1);
    sqlite3_backup_finish(copy);
    sqlite3_close(file);
    if (sqlite3_exec(db, sql, NULL, NULL, NULL) != SQLITE_OK) {
        fprintf(stderr, "sql: %s\n", sqlite3_errmsg(db));
        sqlite3_close(db);
        return NULL;
    }
    return db;
}

static void print_state(void) {
    printf("state frame=%u level=%d", t6_match.world.frame, t6_match.world.floor_level);
    for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
        const T6Fighter *f = &t6_match.fighters[side];
        printf(" side=%d move=%d move_frame=%d bounds=%d air_window=%d health=%d x=%.0f y=%.0f", side + 1, f->move.index, f->frame,
               f->bounds_used, f->in_air_window != 0, f->health >> 16, f->base_position.x, f->position.y);
    }
    printf("\n");
}

int main(int count, char **arguments) {
    if (count != 6 && count != 7) return 2;
    pack_dir = arguments[1], characters[0] = arguments[2], characters[1] = arguments[3], stage = arguments[4];
    sql = count == 7 ? arguments[6] : NULL;
    FILE *script = fopen(arguments[5], "r");
    if (!script || ow_sim_init() != 0) return 3;
    static T6MatchState kept;
    static T6SideData kept_sides[T6_FIGHTER_COUNT];
    char line[256];
    while (fgets(line, sizeof line, script)) {
        unsigned frames, pads[2];
        if (strncmp(line, "fight", 5) == 0) {
            while (t6_match.world.round.phase != T6_PHASE_FIGHT) ow_sim_step(0, 0);
        } else if (sscanf(line, "step %u %x %x", &frames, &pads[0], &pads[1]) == 3) {
            for (unsigned frame = 0; frame < frames; frame++) {
                ow_sim_step(pads[0], pads[1]);
                print_state();
            }
        } else if (strncmp(line, "save", 4) == 0) {
            kept = t6_match;
            memcpy(kept_sides, t6_match_data.sides, sizeof kept_sides);
        } else if (strncmp(line, "load", 4) == 0) {
            t6_match = kept;
            memcpy(t6_match_data.sides, kept_sides, sizeof kept_sides);
        } else if (strncmp(line, "place", 5) == 0) {
            printf("place");
            for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
                const T6Fighter *f = &t6_match.fighters[side];
                printf(" side=%d x=%.3f z=%.3f facing=%d", side + 1, f->base_position.x, f->base_position.z, f->facing);
            }
            printf("\n");
        } else if (strncmp(line, "ko", 2) == 0) {
            t6_match.fighters[1].health = 0;
        } else if (strncmp(line, "floorbreak", 10) == 0) {
            t6_floor_break(&t6_match.world, &t6_match.fighters[0], &t6_match.fighters[1], 0, true);
        } else if (sscanf(line, "trace %u", &frames) == 1) {  // N frames with no input, heights in detail
            for (unsigned frame = 0; frame < frames; frame++) {
                ow_sim_step(0, 0);
                printf("trace frame=%u level=%d limb_floor=%.0f", t6_match.world.frame, t6_match.world.floor_level,
                       t6_match.world.limb_env.floor.origin_y);
                for (int side = 0; side < T6_FIGHTER_COUNT; side++) {
                    const T6Fighter *f = &t6_match.fighters[side];
                    printf(" side=%d move=%d move_frame=%d y=%.0f body=%.0f", side + 1, f->move.index, f->frame, f->position.y,
                           f->rig.bones_b[0].world.m[3][1]);
                }
                printf("\n");
            }
        } else if (strncmp(line, "mark ", 5) == 0) {
            printf("%s", line);
        }
    }
    return 0;
}
