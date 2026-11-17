// Host fx: the fx entries of the scene (effect def, anchor, age, seed) as camera facing quads. The app builds the entries;
// the host keeps no fx state: each particle is worked out from the entry, its age and seed, and the scene ring.
package render

import "core:math"
import "core:math/linalg"
import sdl "vendor:sdl3"
import "../fx"

Fx_Vertex :: struct {
	position: [3]f32,
	uv:       [2]f32,
	color:    [4]f32,
}

// Six vertices in Fx_Quads.vertices from first.
Fx_Quad :: struct {
	first:    u32,
	texture:  ^sdl.GPUTexture,
	add:      bool,
	distort:  bool,  // into the distortion target (fx.Blend.Distort)
	distance: f32,  // from the camera, less the depth bias: drawn far to near
}

Fx_Quads :: struct {
	vertices: [dynamic]Fx_Vertex,
	quads:    [dynamic]Fx_Quad,
	meshes:   [dynamic]Draw,  // mesh particles, drawn with the scene's blended draws
}

// What one entry's particles are placed from: its anchor now, and the ring for where it was before.
@(private = "file")
Anchors :: struct {
	now:    matrix[4, 4]f32,
	entry:  ^Fx,
	scene:  ^Scene,
	ring:   ^Scene_Ring,
	assets: ^Assets,
	gpu:    ^Gpu,
}

fx_quads :: proc(ring: ^Scene_Ring, scene: ^Scene, assets: ^Assets, gpu: ^Gpu, allocator := context.temp_allocator) -> (out: Fx_Quads) {
	out.vertices = make([dynamic]Fx_Vertex, allocator)
	out.quads = make([dynamic]Fx_Quad, allocator)
	out.meshes = make([dynamic]Draw, allocator)
	for &entry in scene.fx {
		effect := asset_effect(assets, gpu, entry.effect)
		if effect == nil do continue
		now, placed := anchor_matrix(scene, entry.node, entry.bone, entry.at, assets, gpu)
		if !placed do continue
		anchors := Anchors{now, &entry, scene, ring, assets, gpu}
		for &element, element_index in effect.elements {
			switch element.kind {
			case .Sprite, .Mesh: particles(&out, &element, u32(element_index), &anchors)
			case .Ribbon: ribbon_quads(&out, &element, &anchors)
			}
		}
	}
	return
}

@(private = "file")
particles :: proc(out: ^Fx_Quads, element: ^fx.Element, element_index: u32, anchors: ^Anchors) {
	if len(element.frames) == 0 do return
	age := anchors.entry.age
	longest := element.life + element.life_jitter
	first_spawn := 0
	if element.period > 0 do first_spawn = max(0, int(math.ceil((age - element.delay - longest) / element.period)))
	count := len(element.tracks) > 0 ? len(element.tracks) : int(element.count)
	for spawn := first_spawn; ; spawn += 1 {
		birth := element.delay + f32(spawn) * element.period
		if birth > age do break
		for particle in 0 ..< count {
			random := random_start(anchors.entry.seed, element_index, u32(spawn), u32(particle))
			particle_age := age - birth
			life := element.life + element.life_jitter * random_next(&random)
			if particle_age >= life do continue
			particle_draw(out, element, particle, particle_age, life, &random, anchors)
		}
		if element.period <= 0 do break
	}
}

// One particle: a camera quad, or its mesh placed and turned (with the anchor, or along its motion).
@(private = "file")
particle_draw :: proc(out: ^Fx_Quads, element: ^fx.Element, particle: int, particle_age, life: f32, random: ^u32, anchors: ^Anchors) {
	life_part := particle_age / life
	size := element.size + element.size_jitter * random_signed(random)
	opacity := element.opacity * (1 - anchors.entry.fade)
	local, ahead: [3]f32
	if len(element.tracks) > 0 {
		track := element.tracks[particle]
		tick := particle_age * 60
		local = sample(track.positions, tick)
		size *= sample(track.sizes, tick)
		opacity *= sample(track.opacities, tick)
	} else {
		replay := random^
		local = motion_offset(element.motion, particle_age, life, random)
		if element.orient == .Velocity do ahead = motion_offset(element.motion, particle_age + VELOCITY_STEP, life, &replay)
	}
	if element.rotation != 0 {
		local = linalg.quaternion_mul_vector3(element_turn(element), local)
		ahead = linalg.quaternion_mul_vector3(element_turn(element), ahead)
	}
	local += element.position
	size *= curve(element.size_curve, life_part)
	opacity *= curve(element.opacity_curve, life_part)
	if size <= 0 || opacity <= 0 do return

	birth := anchors.now
	if element.bind_position == .Spawn || element.bind_rotation == .Spawn do birth = anchor_back(anchors, particle_age)
	origin := pick(element.bind_position, anchors.now, birth)
	turn := pick(element.bind_rotation, anchors.now, birth)
	position := origin[3].xyz + rotation_of(turn) * local
	if len(element.tracks) == 0 do position.y += element.motion.rise * particle_age - element.motion.gravity * particle_age * particle_age / 2

	color := element.color * curve(element.color_curve, life_part)
	frame := flipbook_frame(element, particle_age, life_part)
	if element.random_frame do frame = (frame + int(random_next(random) * f32(len(element.frames)))) % len(element.frames)
	texture := anchors.assets.textures[element.frames[frame]] or_else nil
	motion := element.motion
	roll := motion.spin + motion.spin_jitter * random_signed(random) + (motion.spin_rate + motion.spin_rate_jitter * random_signed(random)) * particle_age
	quad_color := [4]f32{color.r, color.g, color.b, opacity}
	if element.kind == .Mesh {
		way := rotation_of(turn)
		if element.rotation != 0 do way = way * linalg.matrix3_from_quaternion_f32(element_turn(element))
		if element.orient == .Velocity {
			moved := rotation_of(turn) * (ahead + element.position - local)
			if len(element.tracks) == 0 do moved.y += element.motion.rise * VELOCITY_STEP - element.motion.gravity * (2 * particle_age + VELOCITY_STEP) * VELOCITY_STEP / 2
			way = facing_along(moved)
		}
		roll_turn := linalg.matrix3_rotate_f32(roll, {0, 0, 1})
		place := linalg.matrix4_from_matrix3_f32(way * roll_turn * linalg.matrix3_scale_f32(size))
		place[3] = {position.x, position.y, position.z, 1}
		mesh_draws(out, element, place, quad_color, anchors)
		return
	}
	// (hole fx-velocity-orient :tags (render effects) :sev polish) velocity orient draws a sprite as a camera quad, not stretched along the particle's motion.
	camera_quad(out, anchors.scene.camera, position, size, roll, element.depth_bias, quad_color, texture, element.blend)
}

VELOCITY_STEP :: 1.0 / 60  // seconds ahead a mesh looks to turn along its motion

// A turn whose +z runs along way.
@(private = "file")
facing_along :: proc(way: [3]f32) -> matrix[3, 3]f32 {
	forward := linalg.normalize0(way)
	if forward == 0 do return 1
	up := abs(forward.y) > 0.99 ? [3]f32{1, 0, 0} : [3]f32{0, 1, 0}
	right := linalg.normalize(linalg.cross(up, forward))
	return matrix[3, 3]f32{
		right.x, linalg.cross(forward, right).x, forward.x,
		right.y, linalg.cross(forward, right).y, forward.y,
		right.z, linalg.cross(forward, right).z, forward.z,
	}
}

// The element's glb at place, tinted, among the scene's blended draws.
@(private = "file")
mesh_draws :: proc(out: ^Fx_Quads, element: ^fx.Element, place: matrix[4, 4]f32, tint: [4]f32, anchors: ^Anchors) {
	model := asset_model(anchors.assets, anchors.gpu, asset_id(anchors.assets, element.frames[0]))
	if model == nil do return
	first := len(out.meshes)
	node := Node{transform = {rotation = 1, scale = 1}, material = {tint = tint}}
	node_draws(&out.meshes, model, &node, nil)
	for &draw in out.meshes[first:] {
		for &joint in draw.joints do joint = place * joint
		draw.blend, draw.unlit = true, true
		draw.blend_state = element.blend == .Add ? Blend_State{.SRC_ALPHA, .ONE, .ADD} : ALPHA_BLEND
		draw.distort = element.blend == .Distort
	}
}

// A strip through where the anchor (and the element's place on it) was each tick of the last trail seconds, smoothed,
// facing the camera: size wide at the head, its opacity curve from head (0) to tail (1). A point that moved slower or
// faster than the element's speed window is not drawn.
@(private = "file")
ribbon_quads :: proc(out: ^Fx_Quads, element: ^fx.Element, anchors: ^Anchors) {
	STEPS :: 3  // strip points between two ticks
	ticks := min(int(element.trail * 60), anchors.ring.count - 1)
	if ticks < 2 || element.size <= 0 do return
	points := make([][3]f32, ticks + 1, context.temp_allocator)
	for &point, back in points {
		place := back == 0 ? anchors.now : anchor_back(anchors, f32(back) / 60)
		point = (place * [4]f32{element.position.x, element.position.y, element.position.z, 1}).xyz
	}
	shown := make([]f32, ticks + 1, context.temp_allocator)  // 1 inside the speed window
	for &value, back in shown {
		speed := linalg.distance(points[back], points[min(back + 1, ticks)]) * 60
		value = speed < element.min_speed || element.max_speed > 0 && speed > element.max_speed ? 0 : 1
	}
	texture: ^sdl.GPUTexture
	if len(element.frames) > 0 do texture = anchors.assets.textures[element.frames[0]] or_else nil
	camera := anchors.scene.camera
	strength := element.opacity * (1 - anchors.entry.fade)
	previous_left, previous_right: [3]f32
	previous_color: [4]f32
	for step in 0 ..= ticks * STEPS {
		at := f32(step) / STEPS
		tick := min(int(at), ticks - 1)
		position := catmull_rom(points, tick, at - f32(tick))
		along := at / f32(ticks)
		ahead := catmull_rom(points, tick, min(at - f32(tick) + 0.01, 1))
		across := linalg.normalize0(linalg.cross(ahead - position, camera.position - position))
		half := element.size * curve(element.size_curve, along)
		visible := math.lerp(shown[tick], shown[min(tick + 1, ticks)], at - f32(tick))
		color := element.color * curve(element.color_curve, along)
		this_color := [4]f32{color.r, color.g, color.b, strength * curve(element.opacity_curve, along) * visible}
		left, right := position - across * half, position + across * half
		if step > 0 && (this_color.a > 0 || previous_color.a > 0) {
			previous_along := f32(step - 1) / STEPS / f32(ticks)
			corners := [4]Fx_Vertex{
				{previous_left, {previous_along, 0}, previous_color},
				{previous_right, {previous_along, 1}, previous_color},
				{right, {along, 1}, this_color},
				{left, {along, 0}, this_color},
			}
			append(&out.quads, Fx_Quad{u32(len(out.vertices)), texture, element.blend == .Add, element.blend == .Distort, linalg.distance(position, camera.position) - element.depth_bias})
			append(&out.vertices, corners[0], corners[1], corners[2], corners[0], corners[2], corners[3])
		}
		previous_left, previous_right, previous_color = left, right, this_color
	}
}

// The point between points[index] and points[index + 1] at part (0..1), on a curve through all of them.
@(private = "file")
catmull_rom :: proc(points: [][3]f32, index: int, part: f32) -> [3]f32 {
	last := len(points) - 1
	p0, p1 := points[max(index - 1, 0)], points[index]
	p2, p3 := points[min(index + 1, last)], points[min(index + 2, last)]
	part2, part3 := part * part, part * part * part
	return 0.5 * (2 * p1 + (p2 - p0) * part + (2 * p0 - 5 * p1 + 4 * p2 - p3) * part2 + (3 * p1 - p0 - 3 * p2 + p3) * part3)
}

// The anchor's world matrix: the node's bone in its pose, or a world point, times at.
@(private = "file")
anchor_matrix :: proc(scene: ^Scene, node_number, bone: u32, at: Transform, assets: ^Assets, gpu: ^Gpu) -> (anchor: matrix[4, 4]f32, ok: bool) {
	place := transform_matrix(at)
	if node_number == 0 do return place, true
	if int(node_number) > len(scene.nodes) do return
	return node_bone_matrix(&scene.nodes[node_number - 1], bone, assets, gpu) * place, true
}

@(private = "file")
node_bone_matrix :: proc(node: ^Node, bone: u32, assets: ^Assets, gpu: ^Gpu) -> matrix[4, 4]f32 {
	place := transform_matrix(node.transform)
	model := asset_model(assets, gpu, node.asset)
	if model == nil || len(model.skins) == 0 || int(bone) >= len(model.skins[0].joints) do return place
	return posed_world(model, node.bones, place)[model.skins[0].joints[bone]]
}

// The anchor some time back: the same node in the ring's scene of then, found by id; the oldest held when past the ring.
@(private = "file")
anchor_back :: proc(anchors: ^Anchors, seconds: f32) -> matrix[4, 4]f32 {
	entry := anchors.entry
	if entry.node == 0 || int(entry.node) > len(anchors.scene.nodes) do return anchors.now
	past := scene_ring_back(anchors.ring, min(int(math.round(seconds * 60)), anchors.ring.count - 1))
	id := anchors.scene.nodes[entry.node - 1].id
	for &node in past.nodes {
		if node.id == id do return node_bone_matrix(&node, entry.bone, anchors.assets, anchors.gpu) * transform_matrix(entry.at)
	}
	return anchors.now
}

@(private = "file")
pick :: proc(bind: fx.Bind, now, birth: matrix[4, 4]f32) -> matrix[4, 4]f32 {
	switch bind {
	case .Follow: return now
	case .Spawn: return birth
	case .None: return 1
	}
	return now
}

// The turn of a matrix without its scale.
@(private = "file")
rotation_of :: proc(place: matrix[4, 4]f32) -> matrix[3, 3]f32 {
	turn := linalg.matrix3_from_matrix4(place)
	for column in 0 ..< 3 {
		length := linalg.length(turn[column])
		if length > 0 do turn[column] /= length
	}
	return turn
}

// A start offset in its box, then out along a random way around +z: from the offset at a speed that drag slows or that
// changes evenly to the end speed over the particle's life.
@(private = "file")
motion_offset :: proc(motion: fx.Motion, age, life: f32, random: ^u32) -> [3]f32 {
	start := motion.box * [3]f32{random_signed(random), random_signed(random), random_signed(random)}
	way: [3]f32
	if motion.sphere {
		height := random_signed(random)
		around := random_next(random) * math.TAU
		across := math.sqrt(max(0, 1 - height * height))
		way = {across * math.cos(around), height, across * math.sin(around)}
	} else {
		yaw, pitch := motion.yaw + random_signed(random) * motion.yaw_jitter, motion.pitch + random_signed(random) * motion.pitch_jitter
		way = {math.sin(yaw) * math.cos(pitch), math.sin(pitch), math.cos(yaw) * math.cos(pitch)}
	}
	jitter := motion.speed_jitter * random_signed(random)
	speed, speed_end := motion.speed + jitter, motion.speed_end + jitter
	distance := motion.drag > 0 ? speed * (1 - math.exp(-motion.drag * age)) / motion.drag : speed * age + (speed_end - speed) / life * age * age / 2
	return start + way * (motion.offset + jittered(motion.offset_jitter, random) + distance)
}

// Plus or minus amount; draws no random number for none, so effects without it keep their numbers.
@(private = "file")
jittered :: proc(amount: f32, random: ^u32) -> f32 {
	return amount == 0 ? 0 : amount * random_signed(random)
}

@(private = "file")
element_turn :: proc(element: ^fx.Element) -> quaternion128 {
	return quaternion(x = element.rotation.x, y = element.rotation.y, z = element.rotation.z, w = element.rotation.w)
}

@(private = "file")
flipbook_frame :: proc(element: ^fx.Element, age, life_part: f32) -> int {
	frames := len(element.frames)
	switch element.frame_mode {
	case .Life: return min(int(life_part * f32(frames)), frames - 1)
	case .Loop: return int(age * element.frames_per_second) % frames
	case .Hold: return min(int(age * element.frames_per_second), frames - 1)
	}
	return 0
}

@(private = "file")
camera_quad :: proc(out: ^Fx_Quads, camera: Camera, position: [3]f32, size, roll, depth_bias: f32, color: [4]f32, texture: ^sdl.GPUTexture, blend: fx.Blend) {
	forward := linalg.normalize(camera.target - camera.position)
	right := linalg.normalize(linalg.cross(forward, [3]f32{0, 1, 0}))
	up := linalg.cross(right, forward)
	cosine, sine := math.cos(roll), math.sin(roll)
	right, up = (right * cosine + up * sine) * size, (up * cosine - right * sine) * size
	corners := [4]Fx_Vertex{
		{position - right - up, {0, 1}, color},
		{position + right - up, {1, 1}, color},
		{position + right + up, {1, 0}, color},
		{position - right + up, {0, 0}, color},
	}
	append(&out.quads, Fx_Quad{u32(len(out.vertices)), texture, blend == .Add, blend == .Distort, linalg.distance(position, camera.position) - depth_bias})
	append(&out.vertices, corners[0], corners[1], corners[2], corners[0], corners[2], corners[3])
}

// A value at a fractional tick, between the keys around it; the last key past the end.
@(private = "file")
sample :: proc(keys: []$T, tick: f32) -> T {
	if len(keys) == 0 do return 1
	at := clamp(tick, 0, f32(len(keys) - 1))
	low := int(at)
	high := min(low + 1, len(keys) - 1)
	return keys[low] + (keys[high] - keys[low]) * (at - f32(low))
}

// The curve's value at a time of life, between its keys; no keys is 1.
@(private = "file")
curve :: proc(keys: []fx.Key($Value), time: f32) -> Value {
	if len(keys) == 0 do return 1
	if time <= keys[0].time do return keys[0].value
	for index in 1 ..< len(keys) {
		if time > keys[index].time do continue
		before, after := keys[index - 1], keys[index]
		return before.value + (after.value - before.value) * (time - before.time) / max(after.time - before.time, 1e-6)
	}
	return keys[len(keys) - 1].value
}

// A particle's own random numbers: the same entry seed, element, spawn and particle give the same numbers.
@(private = "file")
random_start :: proc(seed, element, spawn, particle: u32) -> u32 {
	return mix(seed ~ mix(element + mix(spawn + mix(particle))))
}

// 0 up to 1.
@(private = "file")
random_next :: proc(state: ^u32) -> f32 {
	state^ = mix(state^ + 0x9e3779b9)
	return f32(state^ >> 8) / (1 << 24)
}

// -1 up to 1.
@(private = "file")
random_signed :: proc(state: ^u32) -> f32 {
	return random_next(state) * 2 - 1
}

// An integer hash (lowbias32).
@(private = "file")
mix :: proc(value: u32) -> u32 {
	value := value
	value ~= value >> 16
	value *= 0x7feb352d
	value ~= value >> 15
	value *= 0x846ca68b
	value ~= value >> 16
	return value
}
