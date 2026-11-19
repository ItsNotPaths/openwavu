// The TK6 sim wears what the game wears (tk6decomp docs/worn_parts.md): the costume's items by the slot rules, and
// shop picks with the part kinds their item moves ask about. Runs the sim's t6_wear (tests/ref/tk6_wear.c) on the
// imported pack. Needs ../tk6decomp/game; skips without it.
package tests

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "../src/db"

TK6_WEAR_TOOL :: "build/tk6_wear"

@(private = "file")
Wear :: struct {
	file_slots: map[int]int,  // slot -> part file slot
	kinds:      map[int]bool,
}

@(private = "file")
build_wear_tool :: proc() -> bool {
	state, _, _, err := os.process_exec({command = {"cc", "-std=c23", "-Imodules/tk6", "-Isdk/include", "-Ivendor/sqlite", "-o", TK6_WEAR_TOOL,
		"tests/ref/tk6_wear.c", "modules/tk6/gameplay/wear.c", "vendor/sqlite/libsqlite3.a", "-lpthread", "-lm"}}, context.temp_allocator)
	return err == nil && state.exit_code == 0
}

@(private = "file")
number :: proc(text: string) -> int {
	value, _ := strconv.parse_int(text)
	return value
}

@(private = "file")
wear :: proc(t: ^testing.T, database, character: string, shop_items: ..string) -> (out: Wear, ok: bool) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, TK6_WEAR_TOOL, database, character, "1")
	append(&command, ..shop_items)
	state, stdout, stderr, err := os.process_exec({command = command[:]}, context.temp_allocator)
	if !testing.expectf(t, err == nil && state.exit_code == 0, "wear %s failed: %s", character, string(stderr)) do return
	out.file_slots = make(map[int]int, context.temp_allocator)
	out.kinds = make(map[int]bool, context.temp_allocator)
	for line in strings.split_lines(string(stdout), context.temp_allocator) {
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) == 0 do continue
		switch fields[0] {
		case "slot":
			slot, file_slot: int
			for field in fields[1:] {
				name, _, value := strings.partition(field, "=")
				if name == "slot" do slot = number(value)
				if name == "file_slot" do file_slot = number(value)
			}
			out.file_slots[slot] = file_slot
		case "kinds": for kind in fields[1:] do out.kinds[number(kind)] = true
		}
	}
	return out, true
}

@(private = "file")
shop_number :: proc(database, character, name: string) -> string {
	handle: ^db.Sqlite
	defer db.close_v2(handle)
	if db.open_v2(strings.clone_to_cstring(database, context.temp_allocator), &handle, db.OPEN_READWRITE, nil) != db.OK do return ""
	stmt: ^db.Stmt
	defer db.finalize(stmt)
	query := strings.clone_to_cstring(fmt.tprintf("SELECT item_number FROM shop_item WHERE character = '%s' AND name = '%s'", character, name), context.temp_allocator)
	db.prepare_v2(handle, query, -1, &stmt, nil)
	if db.step(stmt) != db.ROW do return ""
	return strings.clone(string(db.column_text(stmt, 0)), context.temp_allocator)
}

LOWER_BODY_SLOT :: 22
KIND_GUN :: 0x4b  // Lei's Police Cat: his item move asks for it (param 2)

@(test)
tk6_wear :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	if !testing.expect(t, build_wear_tool(), "tests/ref/tk6_wear.c did not build") do return
	database := strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator)

	// Raven's suit holds his pants' first part back for the one in the lower body slot.
	raven, raven_ok := wear(t, database, "raven")
	if raven_ok do testing.expect_value(t, raven.file_slots[LOWER_BODY_SLOT], 40)

	// Mokujin's costume lists many items per category; only the last of each is worn.
	mokujin, mokujin_ok := wear(t, database, "mokujin")
	if mokujin_ok do testing.expect_value(t, len(mokujin.file_slots), 11)

	// No default costume wears a kind an item move asks for; Police Cat does.
	lei, lei_ok := wear(t, database, "lei")
	if lei_ok do testing.expect(t, !lei.kinds[KIND_GUN])
	police_cat := shop_number(database, "lei", "Police Cat (Black)")
	if !testing.expect(t, police_cat != "", "no Police Cat in Lei's shop") do return
	armed, armed_ok := wear(t, database, "lei", police_cat)
	if armed_ok do testing.expect(t, armed.kinds[KIND_GUN])
}
