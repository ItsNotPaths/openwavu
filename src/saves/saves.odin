// A pack's saves: named blobs in its tile's saves folder (docs/packs.md, Saves). Each file starts with one header line
// the host writes; a version sees saves of its own version and older ones.
package saves

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import "../titlepack"

MAGIC :: "openwavu-save"
TEMP_MARK :: "~"  // never in a name, so a half-written file is never a save
NAME_MAX :: 255
HEADER_MAX :: 1024
BLOB_MAX :: 64 * 1024 * 1024
PACK_MAX :: 1024 * 1024 * 1024
BLOBS_MAX :: 100_000

Folder :: struct {
	path, id, version: string,
}

// The ow_save results of openwavu.h.
Error :: enum i32 {
	None     = 0,
	Bad_Name = -1,
	Too_Big  = -2,
	Full     = -3,
	Newer    = -4,  // written by a newer version of the pack
	Missing  = -5,
	Disk     = -6,
}

save :: proc(folder: Folder, name: string, data: []byte) -> Error {
	if !valid_name(name) do return .Bad_Name
	if len(data) > BLOB_MAX do return .Too_Big
	path := titlepack.join_path(folder.path, name)
	blobs, bytes := usage(folder)
	if version, is_save := read_version(path); is_save {
		if !readable(folder, version) do return .Newer
		blobs -= 1
		if info, err := os.stat(path, context.temp_allocator); err == nil do bytes -= int(info.size)
	}
	if blobs + 1 > BLOBS_MAX || bytes + len(data) > PACK_MAX do return .Full

	header := fmt.tprintf("%s id=%s version=%s time=%d\n", MAGIC, folder.id, folder.version, time.time_to_unix(time.now()))
	file := slice.concatenate([][]byte{transmute([]byte)header, data})
	defer delete(file)
	temp := strings.concatenate({path, TEMP_MARK}, context.temp_allocator)
	_ = os.make_directory_all(filepath.dir(path))
	if os.write_entire_file(temp, file) != nil do return .Disk
	if os.rename(temp, path) != nil {
		_ = os.remove(temp)
		return .Disk
	}
	return .None
}

// The pack's bytes, without the header, in the temp allocator.
load :: proc(folder: Folder, name: string) -> (body: []byte, err: Error) {
	if !valid_name(name) do return nil, .Bad_Name
	file, read_err := os.read_entire_file(titlepack.join_path(folder.path, name), context.temp_allocator)
	if read_err != nil do return nil, .Missing
	version, rest, is_save := read_header(file)
	if !is_save do return nil, .Missing
	if !readable(folder, version) do return nil, .Newer
	return rest, .None
}

// Names starting with prefix that this version can read, sorted, in the temp allocator.
list :: proc(folder: Folder, prefix: string) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	root, root_err := os.get_absolute_path(folder.path, context.temp_allocator)
	if root_err != nil do return nil
	walker := os.walker_create(root)
	defer os.walker_destroy(&walker)
	for info in os.walker_walk(&walker) {
		if info.type != .Regular || strings.has_suffix(info.name, TEMP_MARK) do continue
		name, rel_err := filepath.rel(root, info.fullpath, context.temp_allocator)
		if rel_err != nil do continue
		name, _ = strings.replace_all(name, "\\", "/", context.temp_allocator)
		if !strings.has_prefix(name, prefix) do continue
		if version, is_save := read_version(info.fullpath); is_save && readable(folder, version) do append(&names, name)
	}
	slice.sort(names[:])
	return names[:]
}

remove :: proc(folder: Folder, name: string) -> Error {
	if !valid_name(name) do return .Bad_Name
	path := titlepack.join_path(folder.path, name)
	version, is_save := read_version(path)
	if !is_save do return .Missing
	if !readable(folder, version) do return .Newer
	return os.remove(path) == nil ? .None : .Disk
}

// Letters, digits, _ - . and slashes between parts; no empty, . or .. part, so a name stays inside the folder.
valid_name :: proc(name: string) -> bool {
	if name == "" || len(name) > NAME_MAX do return false
	for char in name do switch char {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '-', '.', '/':
	case:
		return false
	}
	for part in strings.split(name, "/", context.temp_allocator) do if part == "" || part == "." || part == ".." do return false
	return true
}

@(private = "file")
readable :: proc(folder: Folder, version: string) -> bool {
	return !titlepack.version_less(folder.version, version)
}

@(private = "file")
usage :: proc(folder: Folder) -> (blobs, bytes: int) {
	walker := os.walker_create(folder.path)
	defer os.walker_destroy(&walker)
	for info in os.walker_walk(&walker) do if info.type == .Regular {
		blobs += 1
		bytes += int(info.size)
	}
	return
}

// The version of a save file, reading only its header.
@(private = "file")
read_version :: proc(path: string) -> (version: string, is_save: bool) {
	file, open_err := os.open(path)
	if open_err != nil do return
	defer os.close(file)
	start := make([]byte, HEADER_MAX, context.temp_allocator)
	count, _ := os.read(file, start)
	version, _, is_save = read_header(start[:count])
	return
}

@(private = "file")
read_header :: proc(file: []byte) -> (version: string, body: []byte, is_save: bool) {
	end := slice.linear_search(file, '\n') or_return
	fields := strings.fields(string(file[:end]), context.temp_allocator)
	if len(fields) == 0 || fields[0] != MAGIC do return
	for field in fields[1:] do if strings.has_prefix(field, "version=") do version = field[len("version="):]
	return version, file[end + 1:], version != ""
}
