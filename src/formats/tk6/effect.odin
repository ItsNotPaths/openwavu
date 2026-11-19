// Effects: libraries of effect scenes (`efhd`: a tree of nodes, a node may spawn an element's particles) and the
// elements (0x200 records, one particle kind each). The shared library is DATA201 #4; costume parts carry their own
// in sections 11 and 12. The EBOOT names the shared effects by id. tk6decomp docs/data.md "Effect elements".
package tk6_formats

import "core:strings"
import tk5 "../tk5"

SHARED_EFFECTS :: 4  // section 0: [0][0] meshes (NDP3), [0][1] their textures, [1] flipbooks (NTP3 frames); section 1: the library

// Library tables.
@(private = "file")
LIBRARY_SCENES :: 0
@(private = "file")
LIBRARY_ELEMENTS :: 3
@(private = "file")
LIBRARY_NAMES :: 4

ELEMENT_SIZE :: 0x200

Effect_Library :: struct {
	scenes:    []Effect_Scene,
	elements:  []Effect_Element,
	meshes:    [][]byte,    // NDP3 by index
	mesh_textures: [][]byte,  // NTP3s the meshes' materials name by hash
	flipbooks: [][][]byte,  // NTP3 frames by index
}

Effect_Scene :: struct {
	name:  string,
	nodes: []Effect_Node,  // each parent before its children
}

Effect_Node :: struct {
	element:                   int,  // -1 = none
	parent:                    int,  // -1 = the scene root
	position, rotation, scale: [3]f32,  // in the parent's space; rotation as euler angles
}

// A value plus or minus jitter.
Range :: struct {value, jitter: f32}

Effect_Element :: struct {
	kind:                int,  // 0x1xxx camera quads, 0x2xxx meshes; 0x2203 distorts
	picture:             int,  // flipbook (quads) or mesh index
	frame_mode:          int,  // 3, 4 start on a random frame
	blend:               int,  // quads: 1 alpha, 2 add
	size, size_end:      Range,
	roll, roll_end:      Range,
	color, color_end:    [4]f32,
	offset:              Range,  // mm along the way
	speed, speed_end:    Range,  // mm per frame along the way
	rise, fall:          Range,  // world y: velocity mm per frame up, acceleration mm per frame squared down
	life:                Range,  // frames
	count:               int,
	pitch, yaw:          Range,  // the way, rad
	flags:               u32,
}

ELEMENT_ALONG_VELOCITY :: 0x40000

read_effect_library :: proc(library, media: []byte, allocator := context.allocator) -> (out: Effect_Library, ok: bool) {
	tables := sections(library, context.temp_allocator) or_return
	if len(tables) <= LIBRARY_NAMES do return
	scenes := sections(tables[LIBRARY_SCENES], context.temp_allocator) or_return
	names := sections(tables[LIBRARY_NAMES], context.temp_allocator) or_return
	records := sections(tables[LIBRARY_ELEMENTS], context.temp_allocator) or_return
	if len(names) != len(scenes) do return

	out.scenes = make([]Effect_Scene, len(scenes), allocator)
	for &scene, index in out.scenes {
		scene = {strings.clone(tk5.cstring_at(names[index], 0), allocator), read_nodes(scenes[index], allocator) or_return}
	}
	out.elements = make([]Effect_Element, len(records), allocator)
	for &element, index in out.elements {
		if len(records[index]) < ELEMENT_SIZE do return
		element = read_element(records[index])
	}
	groups := sections(media, context.temp_allocator) or_return
	if len(groups) < 2 do return
	mesh_tables := sections(groups[0], context.temp_allocator) or_return
	if len(mesh_tables) == 0 do return
	out.meshes = sections(mesh_tables[0], allocator) or_return
	if len(mesh_tables) > 1 do out.mesh_textures = sections(mesh_tables[1], allocator) or_return
	flipbooks := sections(groups[1], context.temp_allocator) or_return
	out.flipbooks = make([][][]byte, len(flipbooks), allocator)
	for &frames, index in out.flipbooks do frames = sections(flipbooks[index], allocator) or_return
	return out, true
}

// Node records from +0x30: +0x0c element, +0x10 position, rotation, scale, +0x40 child count, children from +0x80.
@(private = "file")
read_nodes :: proc(scene: []byte, allocator := context.allocator) -> (nodes: []Effect_Node, ok: bool) {
	NODES :: 0x30
	if len(scene) < NODES + 4 do return
	records := sections(scene[NODES:], context.temp_allocator) or_return
	nodes = make([]Effect_Node, len(records), allocator)
	for &node in nodes do node.parent = -1
	for record, index in records {
		if len(record) < 0x84 do return
		nodes[index].element = int(tk5.be_i32(record, 0x0c))
		nodes[index].position = vector(record, 0x10)
		nodes[index].rotation = vector(record, 0x1c)
		nodes[index].scale = vector(record, 0x28)
		children := int(tk5.be_u32(record, 0x40))
		if 0x80 + 4 * children > len(record) do return
		for slot in 0 ..< children {
			child := int(tk5.be_u32(record, 0x80 + 4 * slot))
			if child < len(nodes) do nodes[child].parent = index
		}
	}
	return nodes, true
}

@(private = "file")
read_element :: proc(record: []byte) -> Effect_Element {
	range := proc(record: []byte, at: int) -> Range {return {tk5.be_f32(record, at), tk5.be_f32(record, at + 4)}}
	return {
		kind = int(tk5.be_u32(record, 0x04)),
		picture = int(tk5.be_u32(record, 0x10)),
		frame_mode = int(tk5.be_i32(record, 0x18)),
		blend = int(tk5.be_u32(record, 0x1c)),
		size = range(record, 0x20),
		size_end = range(record, 0x28),
		roll = range(record, 0x30),
		roll_end = range(record, 0x38),
		color = {tk5.be_f32(record, 0x40), tk5.be_f32(record, 0x50), tk5.be_f32(record, 0x60), tk5.be_f32(record, 0x70)},
		color_end = {tk5.be_f32(record, 0x48), tk5.be_f32(record, 0x58), tk5.be_f32(record, 0x68), tk5.be_f32(record, 0x78)},
		offset = range(record, 0x80),
		speed = range(record, 0x88),
		speed_end = range(record, 0x194),
		fall = range(record, 0x90),
		rise = {-tk5.be_f32(record, 0xc8), tk5.be_f32(record, 0xcc)},
		life = range(record, 0x98),
		count = int(tk5.be_u32(record, 0xa8)),
		pitch = range(record, 0xb0),
		yaw = range(record, 0xb8),
		flags = tk5.be_u32(record, 0xdc),
	}
}

@(private = "file")
vector :: proc(record: []byte, at: int) -> [3]f32 {
	return {tk5.be_f32(record, at), tk5.be_f32(record, at + 4), tk5.be_f32(record, at + 8)}
}

// The EBOOT's shared effect names by id: rows {u32 id, u32 name} from {0, "cmnhit00"} while the ids count up (the
// rows before it are other tables; the scenario items' effects after are left out).
read_effect_names :: proc(elf: []byte, allocator := context.allocator) -> (names: map[int]string, ok: bool) {
	ROW :: 8
	image := Elf_Image{elf, tk5.elf_loads(elf, context.temp_allocator) or_return}
	is_row := proc(image: Elf_Image, row: u64) -> bool {
		_, named := text_at(image, word(image, row + 4))
		return named
	}
	starts := proc(image: Elf_Image, row: u64) -> bool {
		name, named := text_at(image, word(image, row + 4))
		return named && word(image, row, 1) == 0 && name == "cmnhit00"
	}
	first := find_table(image, ROW, starts)
	if first == 0 do return
	names = make(map[int]string, allocator)
	for row := first; is_row(image, row) && word(image, row) == u32(len(names)); row += ROW {
		names[len(names)] = text_at(image, word(image, row + 4)) or_else ""
	}
	return names, true
}
