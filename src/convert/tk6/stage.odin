// Stage collision: stages/<id>.collision.glb (floor triangles, wall quads) and stages/<id>.surfaces (JSON), the files
// modules/tk6/sim/stage_file.c reads. Mesh data in file units (mm) under a root node that scales to metres.
package tk6_convert

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "../../gltf"
import formats "../../formats/tk6"

Surface_Row :: struct {
	layers:      []string,
	material:    int,
	hit_event:   int,  // 0: none
	break_power: int,
	level:       int,   // the floor level it belongs to: 0 the start level, 1 the one a floor break drops to
	floor_break: bool,  // floor: a knockdown here breaks the floor down to the next level
	health:      i32,   // wall: the hit power it takes before it is gone; WALL_UNBREAKABLE never
}

// Every wall can break; the ones the game cannot break get the most health. A wall the wall-break property breaks has
// none left (the property takes WALL_BREAK_POWER, the game's own big power, more than a hit can).
WALL_UNBREAKABLE :: max(i32)

// One surface for each kind of floor and wall the stage has, in first-seen order.
// (hole tk6-wall-objects :tags (tk6 importer) :sev gap) walls get no hit_event, so wall hits fire no stage cue (the sqef wall sequences: stage 00 branches, 04 neon, 06 pots).
@(private = "file")
Surfaces :: struct {
	rows:  [dynamic]Surface_Row,
	index: map[Surface_Key]u16,
}

@(private = "file")
Surface_Key :: struct {
	floor:       bool,
	level:       int,
	floor_break: bool,
	health:      i32,
}

@(private = "file", rodata)
FLOOR_LAYERS := [?]string{"floor"}

@(private = "file")
floor_surface :: proc(surfaces: ^Surfaces, level: int, floor_break: bool) -> u16 {
	return surface_of(surfaces, {floor = true, level = level, floor_break = floor_break}, {layers = FLOOR_LAYERS[:], level = level, floor_break = floor_break})
}

@(private = "file")
wall_surface :: proc(surfaces: ^Surfaces, level: int, health: i32) -> u16 {
	return surface_of(surfaces, {level = level, health = health}, {level = level, health = health})
}

@(private = "file")
surface_of :: proc(surfaces: ^Surfaces, key: Surface_Key, row: Surface_Row) -> u16 {
	if found, has := surfaces.index[key]; has do return found
	surfaces.index[key] = u16(len(surfaces.rows))
	append(&surfaces.rows, row)
	return u16(len(surfaces.rows) - 1)
}

write_stage_collision :: proc(collision_path, surfaces_path: string, stage: formats.Stage_Collision) -> (ok: bool) {
	context.allocator = context.temp_allocator
	model: gltf.Gltf
	extras := make(json.Object)
	heights := make(json.Array)
	for height in stage.heights do append(&heights, json.Float(height))
	extras["level_heights"] = heights
	root := gltf.Node{name = "stage", scale = floats(1 / MM, 1 / MM, 1 / MM), extras = extras}
	surfaces: Surfaces

	positions, normals: [dynamic][3]f32
	surface, polygon: [dynamic]u16
	indices: [dynamic]u32
	if len(stage.floors) > int(max(u16)) do return false
	for floor, number in stage.floors {
		base := u32(len(positions))
		kind := floor_surface(&surfaces, floor.level, floor.breaks)
		for corner in floor.corners {
			append(&positions, corner)
			append(&normals, floor.normal)
			append(&surface, kind)
			append(&polygon, u16(number))
		}
		append(&indices, base, base + 1, base + 2)
	}
	add_collision_mesh(&model, &root, "floors", positions[:], normals[:], surface[:], polygon[:], indices[:])

	clear(&positions); clear(&normals); clear(&surface); clear(&indices)
	for wall in stage.walls {
		base := u32(len(positions))
		kind := wall_surface(&surfaces, wall.level, 0 if wall.breaks else WALL_UNBREAKABLE)
		for corner in wall.corners {
			append(&positions, corner)
			append(&normals, wall.normal)
			append(&surface, kind)
		}
		append(&indices, base, base + 1, base + 2, base, base + 2, base + 3)
	}
	if len(stage.walls) > 0 do add_collision_mesh(&model, &root, "walls", positions[:], normals[:], surface[:], nil, indices[:])
	add_start_nodes(&model, &root, "centre", stage.centres)
	add_start_nodes(&model, &root, "entrance", stage.entrances)

	append(&model.nodes, root)
	scene: gltf.Scene
	append(&scene.nodes, len(model.nodes) - 1)
	append(&model.scenes, scene)
	gltf.write_glb(&model, collision_path) or_return
	text, failed := json.marshal(surfaces.rows[:], {pretty = true})
	return failed == nil && os.write_entire_file(surfaces_path, text) == nil
}

// Nodes "start.<list>.<index>", the points of every level in turn, with the turn and floor level in extras: the names
// modules/tk6/sim/stage_file.c reads. The height is dropped: the placement stands the fighters on their level's floor.
@(private = "file")
add_start_nodes :: proc(model: ^gltf.Gltf, root: ^gltf.Node, list: string, levels: [formats.FLOOR_LEVELS][]formats.Stage_Start) {
	index := 0
	for points, level in levels do for point in points {
		extras := make(json.Object)
		extras["turn"] = json.Float(point.turn)
		extras["level"] = json.Integer(level)
		append(&model.nodes, gltf.Node{
			name = fmt.tprintf("start.%s.%d", list, index), translation = floats(point.position.x, 0, point.position.z),
			rotation = floats(0, math.sin(point.turn / 2), 0, math.cos(point.turn / 2)), extras = extras})
		append(&root.children, len(model.nodes) - 1)
		index += 1
	}
}

// A slice literal points at the stack: the glb is written after this frame ends.
@(private = "file")
floats :: proc(values: ..f32) -> []f32 {return slice.clone(values)}

@(private = "file")
add_collision_mesh :: proc(model: ^gltf.Gltf, root: ^gltf.Node, name: string, positions, normals: [][3]f32, surface, polygon: []u16, indices: []u32) {
	primitive := gltf.Primitive{attributes = make(map[string]int)}
	primitive.attributes["POSITION"] = gltf.add_accessor(model, positions, "VEC3", gltf.ARRAY_BUFFER, with_bounds = true)
	primitive.attributes["_NORMAL"] = gltf.add_accessor(model, normals, "VEC3", gltf.ARRAY_BUFFER)
	primitive.attributes["_SURFACE"] = gltf.add_accessor(model, surface, "SCALAR", gltf.ARRAY_BUFFER)
	if polygon != nil do primitive.attributes["_POLYGON"] = gltf.add_accessor(model, polygon, "SCALAR", gltf.ARRAY_BUFFER)
	primitive.indices = gltf.add_accessor(model, indices, "SCALAR", gltf.ELEMENT_ARRAY_BUFFER)
	mesh := gltf.Mesh{name = name}
	append(&mesh.primitives, primitive)
	append(&model.meshes, mesh)
	append(&model.nodes, gltf.Node{name = name, mesh = len(model.meshes) - 1})
	append(&root.children, len(model.nodes) - 1)
}

// A node's texture animation as glTF extras. The game slides the texture by (U, -V) in the stored UVs, which glTF keeps.
// A random start (the game rolls one per node) is spread by mesh number instead: not og game exact.
texture_animation :: proc(animation: formats.Texture_Animation, mesh_number: int) -> (out: gltf.Texture_Animation) {
	FRAMES_PER_SECOND :: 60
	if animation.frames == 0 do return {scroll = {animation.scroll.x, -animation.scroll.y}}
	start := animation.start >= 0 ? animation.start : mesh_number * 7
	return {columns = animation.columns, rows = animation.rows, frames = animation.frames, frame_seconds = f32(animation.frames_per_cell) / FRAMES_PER_SECOND, start = start % animation.frames}
}
