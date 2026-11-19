// Tiles: each installed pack version is a tile. The latest is packs/<id>.tar with saves/<id>/; a locked (orphaned)
// tile is packs/<id>@<version>.tar with saves/<id>@<version>/ and never updates (docs/packs.md, Orphaned tiles).
package titlepack

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

tile_name :: proc(id, version: string, locked: bool) -> string {
	return locked ? pack_name(id, version) : id
}

// id@version: one version of a pack, as the store, the lobbies and a locked tile name it.
pack_name :: proc(id, version: string) -> string {
	return fmt.tprintf("%s@%s", id, version)
}

tile_path :: proc(id, version: string, locked: bool) -> string {
	return fmt.tprintf("%s/%s.tar", packs_dir(), tile_name(id, version, locked))
}

saves_path :: proc(tile: string) -> string {
	return fmt.tprintf("%s/saves/%s", data_dir, tile)
}

// Moves the tar and its saves to the other name. False when a tile already has that name.
set_locked :: proc(tp: Title_Pack, locked: bool) -> bool {
	to := tile_name(tp.id, tp.version, locked)
	tar := tile_path(tp.id, tp.version, locked)
	if os.exists(tar) || os.exists(saves_path(to)) do return false
	if os.rename(tp.path, tar) != nil do return false
	from_saves := saves_path(filepath.stem(tp.path))
	if os.exists(from_saves) do _ = os.rename(from_saves, saves_path(to))
	return true
}

// A new tile starts with a copy of from's saves, unless it has saves of its own.
copy_saves :: proc(from: Title_Pack, to: string) {
	source, target := saves_path(filepath.stem(from.path)), saves_path(to)
	if os.exists(target) || !os.exists(source) do return
	_ = os.make_directory_all(filepath.dir(target))
	if os.copy_directory_all(target, source) != nil do fmt.eprintln("openwavu: saves not copied to", target)
}

// "1.10" after "1.9": dot-separated numbers compared as numbers, anything else as text.
version_less :: proc(first, second: string) -> bool {
	first_parts, second_parts := strings.split(first, ".", context.temp_allocator), strings.split(second, ".", context.temp_allocator)
	for index in 0 ..< min(len(first_parts), len(second_parts)) {
		first_number, first_is_number := strconv.parse_int(first_parts[index])
		second_number, second_is_number := strconv.parse_int(second_parts[index])
		both_numbers := first_is_number && second_is_number
		if both_numbers && first_number != second_number do return first_number < second_number
		if !both_numbers && first_parts[index] != second_parts[index] do return first_parts[index] < second_parts[index]
	}
	return len(first_parts) < len(second_parts)
}
