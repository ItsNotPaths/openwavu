// The parts a fighter wears (tk6decomp docs/worn_parts.md): fixed for the match, worked out at init from the loadout.
#ifndef T6_WORN_H
#define T6_WORN_H

#include <stdbool.h>
#include <stdint.h>

enum {
    T6_WORN_SLOTS = 72,
    T6_PART_KINDS = 256,
    T6_PART_KIND_WORDS = T6_PART_KINDS / 32,
};

typedef struct {
    int32_t item;  // the item row (rowid), 0 = empty
    uint8_t part;  // item_part.number
} T6WornSlot;

typedef struct {
    T6WornSlot slots[T6_WORN_SLOTS];
    uint32_t kinds[T6_PART_KIND_WORDS];  // bit k: a filled slot holds a part of kind k
} T6Worn;

static inline bool t6_wears_kind(const uint32_t kinds[T6_PART_KIND_WORDS], uint32_t kind) {
    return kind < T6_PART_KINDS && (kinds[kind / 32] >> kind % 32 & 1);
}

#endif
