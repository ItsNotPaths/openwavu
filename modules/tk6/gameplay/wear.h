// What a loadout wears, from the item rows (tk6decomp docs/worn_parts.md 3).
#ifndef T6_WEAR_H
#define T6_WEAR_H

#include "loadout.h"
#include "sim/worn.h"
#include "sqlite3.h"

const char *t6_wear(sqlite3 *db, const T6Loadout *loadout, T6Worn *out);  // NULL or the failure

#endif
