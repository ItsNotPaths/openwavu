package imports

import "base:runtime"
import "core:strings"
import "../saves"
import "../wasm"

// save, load, list and delete: the pack's saves (src/saves). Every module gets them.
define_saves :: proc(l: wasm.Linker, folder: ^saves.Folder) -> (err: string) {
	if err = wasm.define_func(l, "save", {wasm.I32, wasm.I32, wasm.I32, wasm.I32}, {wasm.I32}, save, folder); err != "" do return
	if err = wasm.define_func(l, "load", {wasm.I32, wasm.I32, wasm.I32, wasm.I32}, {wasm.I64}, load, folder); err != "" do return
	if err = wasm.define_func(l, "list", {wasm.I32, wasm.I32, wasm.I32, wasm.I32}, {wasm.I64}, list, folder); err != "" do return
	return wasm.define_func(l, "delete", {wasm.I32, wasm.I32}, {wasm.I32}, remove, folder)
}

// save(name, name_len, data, len) -> 0 or a saves.Error.
@(private = "file")
save :: proc "c" (env: rawptr, caller: ^wasm.C_Caller, args: [^]wasm.Val, nargs: uint, results: [^]wasm.Val, nresults: uint) -> ^wasm.C_Trap {
	context = runtime.default_context()
	memory := wasm.caller_memory(caller)
	name, name_ok := wasm.span(memory, u32(args[0].of.i32), u32(args[1].of.i32))
	data, data_ok := wasm.span(memory, u32(args[2].of.i32), u32(args[3].of.i32))
	if !name_ok || !data_ok do return wasm.trap("ow_save: an argument is outside the module's memory")
	results[0] = wasm.i32_val(i32(saves.save((^saves.Folder)(env)^, string(name), data)))
	return nil
}

// load(name, name_len, buffer, capacity) -> the full size, or a saves.Error; copies only when it fits.
@(private = "file")
load :: proc "c" (env: rawptr, caller: ^wasm.C_Caller, args: [^]wasm.Val, nargs: uint, results: [^]wasm.Val, nresults: uint) -> ^wasm.C_Trap {
	context = runtime.default_context()
	memory := wasm.caller_memory(caller)
	name, name_ok := wasm.span(memory, u32(args[0].of.i32), u32(args[1].of.i32))
	buffer, buffer_ok := wasm.span(memory, u32(args[2].of.i32), u32(args[3].of.i32))
	if !name_ok || !buffer_ok do return wasm.trap("ow_load: an argument is outside the module's memory")
	body, err := saves.load((^saves.Folder)(env)^, string(name))
	results[0] = wasm.i64_val(err == .None ? fill(buffer, body) : i64(err))
	return nil
}

// list(prefix, prefix_len, buffer, capacity) -> the full size of the names, one per line; copies only when it fits.
@(private = "file")
list :: proc "c" (env: rawptr, caller: ^wasm.C_Caller, args: [^]wasm.Val, nargs: uint, results: [^]wasm.Val, nresults: uint) -> ^wasm.C_Trap {
	context = runtime.default_context()
	memory := wasm.caller_memory(caller)
	prefix, prefix_ok := wasm.span(memory, u32(args[0].of.i32), u32(args[1].of.i32))
	buffer, buffer_ok := wasm.span(memory, u32(args[2].of.i32), u32(args[3].of.i32))
	if !prefix_ok || !buffer_ok do return wasm.trap("ow_list: an argument is outside the module's memory")
	lines := strings.builder_make(context.temp_allocator)
	for name in saves.list((^saves.Folder)(env)^, string(prefix)) {
		strings.write_string(&lines, name)
		strings.write_byte(&lines, '\n')
	}
	results[0] = wasm.i64_val(fill(buffer, lines.buf[:]))
	return nil
}

// delete(name, name_len) -> 0 or a saves.Error.
@(private = "file")
remove :: proc "c" (env: rawptr, caller: ^wasm.C_Caller, args: [^]wasm.Val, nargs: uint, results: [^]wasm.Val, nresults: uint) -> ^wasm.C_Trap {
	context = runtime.default_context()
	name, ok := wasm.span(wasm.caller_memory(caller), u32(args[0].of.i32), u32(args[1].of.i32))
	if !ok do return wasm.trap("ow_delete: the name is outside the module's memory")
	results[0] = wasm.i32_val(i32(saves.remove((^saves.Folder)(env)^, string(name))))
	return nil
}

@(private = "file")
fill :: proc(buffer, bytes: []byte) -> i64 {
	if len(bytes) <= len(buffer) do copy(buffer, bytes)
	return i64(len(bytes))
}
