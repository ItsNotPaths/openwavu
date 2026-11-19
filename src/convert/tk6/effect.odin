// Effect scenes -> effect defs (src/fx): one element per node that spawns particles. The game steps at 60 ticks a
// second in mm; the defs are in seconds and metres. tk6decomp docs/data.md "Effect elements".
package tk6_convert

import "core:math/linalg"
import "core:slice"
import "../../fx"
import tk6 "../../formats/tk6"

TICKS :: 60.0
METRES :: 0.001

// The game draws every quad batch at size x 100 mm (FUN_00175784, constant 0x8e3294), the full side: the glow trail
// draws its head sprite through the same call with the size its ribbon takes as the full width (FUN_00290970: edges at
// size x 0.5, 0x8e6140). (hole tk6-effect-units :tags (tk6 effects) :sev polish) the vertex program's corners are not
// read, and mesh sizes are taken as plain scales of the mm mesh.
QUAD_SIZE_UNIT :: 0.05  // metres of half side per size unit
MESH_SIZE_UNIT :: 1.0

KIND_DISTORT :: 0x2203
BLEND_ALPHA :: 1
FRAME_RANDOM_FIRST :: 3

// frames: the pack files of each flipbook's frames; meshes: the glb of each mesh, "" = not written. Not ok for a
// scene that draws nothing.
scene_effect :: proc(scene: tk6.Effect_Scene, elements: []tk6.Effect_Element, flipbooks: [][]string, meshes: []string, allocator := context.allocator) -> (effect: fx.Effect, ok: bool) {
	places := make([]matrix[4, 4]f32, len(scene.nodes), context.temp_allocator)
	list := make([dynamic]fx.Element, allocator)
	for node, index in scene.nodes {
		places[index] = node_place(node)
		if node.parent >= 0 && node.parent < index do places[index] = places[node.parent] * places[index]
		if node.element < 0 || node.element >= len(elements) do continue
		element, made := node_element(elements[node.element], places[index], flipbooks, meshes, allocator)
		if made do append(&list, element)
	}
	return {version = fx.VERSION, elements = list[:]}, len(list) > 0
}

@(private = "file")
node_place :: proc(node: tk6.Effect_Node) -> matrix[4, 4]f32 {
	turn := linalg.matrix4_from_euler_angles_xyz_f32(node.rotation.x, node.rotation.y, node.rotation.z)
	return linalg.matrix4_translate_f32(node.position * METRES) * turn * linalg.matrix4_scale_f32(node.scale)
}

@(private = "file")
node_element :: proc(source: tk6.Effect_Element, place: matrix[4, 4]f32, flipbooks: [][]string, meshes: []string, allocator := context.allocator) -> (element: fx.Element, ok: bool) {
	quads := source.kind < 0x2000
	frames: []string
	if quads {
		if source.picture >= len(flipbooks) || len(flipbooks[source.picture]) == 0 do return
		frames = flipbooks[source.picture]
	} else {
		if source.picture >= len(meshes) || meshes[source.picture] == "" do return
		frames = make([]string, 1, allocator)
		frames[0] = meshes[source.picture]
	}
	// The drawn size is the element's size times the node scale (the place's column lengths); kept uniform.
	node_scale := linalg.length(place[0].xyz)
	turn := place
	for column in 0 ..< 3 do turn[column].xyz = linalg.normalize0(place[column].xyz)
	scale := f32(quads ? QUAD_SIZE_UNIT : MESH_SIZE_UNIT) * node_scale
	life := source.life.value - abs(source.life.jitter)
	if life <= 0 do life = f32(len(frames))  // (hole tk6-effect-zero-life :tags (tk6 effects) :sev polish) life 0 (hit and guard cores) is taken as one flipbook frame per tick, a guess.
	quaternion := linalg.quaternion_from_matrix4_f32(turn)

	element = {
		kind = quads ? .Sprite : .Mesh,
		frames = frames,
		frame_mode = .Life,
		random_frame = source.frame_mode >= FRAME_RANDOM_FIRST,
		blend = source.kind == KIND_DISTORT ? .Distort : quads && source.blend == BLEND_ALPHA ? .Alpha : .Add,
		color = 1,
		opacity = 1,
		orient = source.flags & tk6.ELEMENT_ALONG_VELOCITY != 0 ? .Velocity : quads ? .Camera : .Anchor,
		bind_position = .Spawn,
		bind_rotation = .Spawn,
		bind_scale = .None,
		position = place[3].xyz,
		rotation = {quaternion.x, quaternion.y, quaternion.z, quaternion.w},
		count = u32(max(source.count, 1)),
		life = life / TICKS,
		life_jitter = 2 * abs(source.life.jitter) / TICKS,
		size = source.size.value * scale,
		size_jitter = abs(source.size.jitter) * scale,
		size_curve = line(1, source.size.value == 0 ? 1 : source.size_end.value / source.size.value, allocator),
		opacity_curve = clamped_line(source.color.a, source.color_end.a, allocator),
		color_curve = clamped_color_line(source.color.rgb, source.color_end.rgb, allocator),
		motion = {
			pitch = -source.pitch.value,
			pitch_jitter = abs(source.pitch.jitter),
			yaw = source.yaw.value,
			yaw_jitter = abs(source.yaw.jitter),
			offset = source.offset.value * METRES,
			offset_jitter = abs(source.offset.jitter) * METRES,
			speed = source.speed.value * METRES * TICKS,
			speed_jitter = abs(source.speed.jitter) * METRES * TICKS,
			speed_end = source.speed_end.value * METRES * TICKS,
			rise = source.rise.value * METRES * TICKS,
			gravity = source.fall.value * METRES * TICKS * TICKS,
			spin = source.roll.value,
			spin_jitter = abs(source.roll.jitter),
			spin_rate = (source.roll_end.value - source.roll.value) / (life / TICKS),
		},
	}
	if source.size.value == 0 do element.size, element.size_curve = source.size_end.value * scale, line(0, 1, allocator)
	return element, true
}

@(private = "file")
line :: proc(start, end: f32, allocator := context.allocator) -> []fx.Key(f32) {
	keys := make([]fx.Key(f32), 2, allocator)
	keys[0], keys[1] = {0, start}, {1, end}
	return keys
}

// The game clamps the drawn colour to 0..1 after the lerp, so an alpha of 5 holds full before it fades. A key where
// each channel crosses 0 or 1 keeps that exact.
@(private = "file")
clamped_color_line :: proc(start, end: [3]f32, allocator := context.allocator) -> []fx.Key([3]f32) {
	times := make([dynamic]f32, context.temp_allocator)
	append(&times, 0, 1)
	for channel in 0 ..< 3 {
		change := end[channel] - start[channel]
		if change == 0 do continue
		for edge in ([2]f32{0, 1}) {
			time := (edge - start[channel]) / change
			if time > 0 && time < 1 do append(&times, time)
		}
	}
	slice.sort(times[:])
	keys := make([]fx.Key([3]f32), len(times), allocator)
	for time, index in times {
		value := start + (end - start) * time
		for &channel in value do channel = clamp(channel, 0, 1)
		keys[index] = {time, value}
	}
	return keys
}

@(private = "file")
clamped_line :: proc(start, end: f32, allocator := context.allocator) -> []fx.Key(f32) {
	color_keys := clamped_color_line(start, end, context.temp_allocator)
	keys := make([]fx.Key(f32), len(color_keys), allocator)
	for key, index in color_keys do keys[index] = {key.time, key.value.x}
	return keys
}

// Ribbon speed window in mm per frame: the ki charge and rage modes (1..4) show only fast motion (FUN_0028f1d8).
GLOW_MODE_MIN_SPEED :: 100
GLOW_MODE_MAX_SPEED :: 800
GLOW_MAX_SPEED :: 3000
GLOW_HEAD_MODES :: bit_set[0 ..< 8]{0, 1, 3, 5}  // modes 2, 4 draw no head glow

// (hole tk6-glow-pulse :tags (tk6 effects) :sev polish) the head glow and ribbon do not pulse (|sin| over a period of the point count) and the depth push toward the camera is left out.
// A glow trail as a ribbon through its point's last positions, fading head to tail, with a glow at its head; the
// level fades it in and out (the entry's fade).
// (hole tk6-glow-always :tags (tk6 effects) :sev polish) mode 0 trails (Xiaoyu's default bracelets) show even at rest: the game's slow cutoff for them (glow object +0x460) and the pulse period are not traced; her two 0-point head lights (joint 75) do not show, likely held in bind pose (tk6-head-chain).
glow_trail_effect :: proc(trail: tk6.Glow_Trail, texture: string, allocator := context.allocator) -> fx.Effect {
	frames := make([]string, 1, allocator)
	frames[0] = texture
	moded := trail.mode >= 1 && trail.mode <= 4
	ribbon := fx.Element{
		kind = .Ribbon,
		frames = frames,
		blend = .Add,
		color = trail.color,
		opacity = trail.alpha,
		bind_position = .Follow,
		bind_rotation = .Follow,
		position = trail.offset * METRES,
		size = trail.size * METRES / 2,
		trail = f32(trail.points) / TICKS,
		min_speed = moded ? GLOW_MODE_MIN_SPEED * METRES * TICKS : 0,
		max_speed = (moded ? GLOW_MODE_MAX_SPEED : GLOW_MAX_SPEED) * METRES * TICKS,
		opacity_curve = line(1, 0, allocator),
		count = 1,
	}
	elements := make([dynamic]fx.Element, allocator)
	append(&elements, ribbon)
	if trail.mode in GLOW_HEAD_MODES {
		head := ribbon
		head.kind, head.orient = .Sprite, .Camera
		head.size = trail.size * METRES / 2  // the same quad draw: full side = size
		head.count, head.life, head.period = 1, 1 / TICKS, 1 / TICKS
		head.opacity_curve = nil
		append(&elements, head)
	}
	return {version = fx.VERSION, elements = elements[:]}
}
