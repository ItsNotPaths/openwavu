package tests

import "core:fmt"
import "core:os"
import "core:testing"
import "../src/saves"

// A save comes back as the same bytes, lists by prefix, and is gone after delete.
@(test)
saves_round_trip :: proc(t: ^testing.T) {
	folder_path := fmt.tprintf("build/%s", #procedure)
	os.remove_all(folder_path)
	defer os.remove_all(folder_path)
	folder := saves.Folder{path = folder_path, id = "x", version = "1.2"}
	outfit := []byte{1, 2, 3, '\n', 0}

	testing.expect_value(t, saves.save(folder, "outfits/kazuya/red", outfit), saves.Error.None)
	testing.expect_value(t, saves.save(folder, "settings", {9}), saves.Error.None)
	body, err := saves.load(folder, "outfits/kazuya/red")
	testing.expect_value(t, err, saves.Error.None)
	testing.expect(t, string(body) == string(outfit))
	testing.expect_value(t, len(saves.list(folder, "outfits/")), 1)

	testing.expect_value(t, saves.remove(folder, "outfits/kazuya/red"), saves.Error.None)
	_, err = saves.load(folder, "outfits/kazuya/red")
	testing.expect_value(t, err, saves.Error.Missing)
	testing.expect_value(t, len(saves.list(folder, "")), 1)
}

// A name can not reach outside the pack's folder.
@(test)
saves_names_stay_inside :: proc(t: ^testing.T) {
	folder := saves.Folder{path = "build/saves_names_stay_inside", id = "x", version = "1"}
	for name in ([]string{"", "../escape", "a/../../escape", "/abs", "a//b", "a\\b", "c:x"}) {
		testing.expect_value(t, saves.save(folder, name, {1}), saves.Error.Bad_Name)
	}
}

// A version reads its own and older saves; a newer version's save is hidden and left alone.
@(test)
saves_newer_versions_hidden :: proc(t: ^testing.T) {
	folder_path := fmt.tprintf("build/%s", #procedure)
	os.remove_all(folder_path)
	defer os.remove_all(folder_path)
	older := saves.Folder{path = folder_path, id = "x", version = "1.9"}
	newer := saves.Folder{path = folder_path, id = "x", version = "1.10"}
	testing.expect_value(t, saves.save(older, "from_old", {1}), saves.Error.None)
	testing.expect_value(t, saves.save(newer, "from_new", {2}), saves.Error.None)

	_, err := saves.load(newer, "from_old")
	testing.expect_value(t, err, saves.Error.None)
	_, err = saves.load(older, "from_new")
	testing.expect_value(t, err, saves.Error.Newer)
	testing.expect_value(t, saves.save(older, "from_new", {3}), saves.Error.Newer)
	testing.expect_value(t, saves.remove(older, "from_new"), saves.Error.Newer)
	testing.expect_value(t, len(saves.list(older, "")), 1)
	testing.expect_value(t, len(saves.list(newer, "")), 2)
}
