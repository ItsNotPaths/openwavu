// The draws of a scene's glb nodes: the whole glb or one part of it, placed by the node's transform and posed by its
// bones.
package render

import "core:math/linalg"
import "core:strings"
import sdl "vendor:sdl3"
import "../gltf"

// Every shown glb node's meshes; models load on first use. Lives in allocator.
// (hole render-quad :tags (render look)) image assets and pack texture quads are not drawn, and billboard nodes do not face the camera.
// (hole material-override :tags (render look)) a node's material texture, shader and params are not applied; only its tint is.
// (hole node-clip :tags (render look)) a node's glb animation clip is not played at its clip time.
// swings: the spring bones' state, stepped by swings.seconds; nil draws them at rest.
scene_draws :: proc(scene: ^Scene, assets: ^Assets, gpu: ^Gpu, swings: ^Swings = nil, allocator := context.temp_allocator) -> []Draw {
	draws := make([dynamic]Draw, allocator)
	if swings != nil do swings.frame += 1
	for &node in scene.nodes {
		if .Hidden in node.flags do continue
		model := asset_model(assets, gpu, node.asset)
		if model == nil do continue
		left_out := node.part == 0 ? whole_glb_left_out(model, scene.nodes[:], &node, allocator) : nil
		node_draws(&draws, model, &node, left_out, swings, allocator)
	}
	if swings != nil do swings_sweep(swings)
	return draws[:]
}

// What a whole glb node leaves out, by glb node: its _DRWOFF_ nodes and the parts the scene hides on it (same asset and
// bone_offset, so two fighters in one costume hide their own).
whole_glb_left_out :: proc(model: ^Model, scene_nodes: []Node, whole: ^Node, allocator := context.temp_allocator) -> []bool {
	left_out := make([]bool, len(model.nodes), allocator)
	for model_node, index in model.nodes do left_out[index] = strings.contains(model_node.name, "_DRWOFF_")
	for node in scene_nodes {
		if node.asset != whole.asset || node.bone_offset != whole.bone_offset || .Hidden not_in node.flags do continue
		if node.part == 0 || int(node.part) > len(model.nodes) do continue
		left_out[node.part - 1] = true
	}
	return left_out
}

// The meshes of one scene node: the glb's roots, or its part, each skipping what left_out marks (nil: none).
node_draws :: proc(draws: ^[dynamic]Draw, model: ^Model, node: ^Node, left_out: []bool, swings: ^Swings = nil, allocator := context.temp_allocator) {
	if int(node.part) > len(model.nodes) do return
	placed := posed_world(model, node.bones, transform_matrix(node.transform), allocator)
	if swings != nil do swing(swings, node, model, node.bones, placed)
	shared := Draw{tint = node.material.tint == 0 ? 1 : node.material.tint, scenery = node.class == .Scenery}
	if node.part > 0 {
		subtree_draws(draws, model, placed, int(node.part) - 1, left_out, shared, node.clip_time, node.texture_sets, allocator)
		return
	}
	for root in model.roots do subtree_draws(draws, model, placed, root, left_out, shared, node.clip_time, node.texture_sets, allocator)
}

// Per glb node, placed by place: its rest pose under its parent, or the bone the scene gives its joint. A bone with a
// zero rotation, and a joint past the bones given, keeps its rest pose under its parent.
posed_world :: proc(model: ^Model, bones: []Transform, place: matrix[4, 4]f32 = 1, allocator := context.temp_allocator) -> []matrix[4, 4]f32 {
	world := make([]matrix[4, 4]f32, len(model.nodes), allocator)
	for model_node, index in model.nodes do if model_node.parent < 0 do pose(model, bones, world, index, place, place)
	return world
}

// The node at index and its subtree under parent.
pose :: proc(model: ^Model, bones: []Transform, world: []matrix[4, 4]f32, index: int, parent, place: matrix[4, 4]f32) {
	model_node := model.nodes[index]
	world[index] = parent * model_node.local
	if model_node.bone >= 0 && model_node.bone < len(bones) && bones[model_node.bone].rotation != 0 {
		world[index] = place * transform_matrix(bones[model_node.bone])
	}
	for child in model_node.children do pose(model, bones, world, child, world[index], place)
}

transform_matrix :: proc(transform: Transform) -> matrix[4, 4]f32 {
	return linalg.matrix4_from_trs_f32(transform.position, transform.rotation, transform.scale)
}

// shared: the node's fields of every draw (tint, scenery). seconds: the scene node's clip time, the texture animations' clock.
// texture_sets: the scene node's set per material channel.
@(private = "file")
subtree_draws :: proc(draws: ^[dynamic]Draw, model: ^Model, world: []matrix[4, 4]f32, index: int, left_out: []bool, shared: Draw, seconds: f32, texture_sets: [4]u8, allocator := context.temp_allocator) {
	if left_out != nil && left_out[index] do return
	model_node := model.nodes[index]
	shared := shared
	if model_node.draw_order != 0 do shared.draw_order = model_node.draw_order
	if model_node.mesh >= 0 {
		joints := mesh_joints(model, world, index, allocator)
		scale, offset := texture_place(model_node.texture_animation, seconds)
		for primitive in model.meshes[model_node.mesh] {
			draw := shared
			draw.mesh, draw.joints, draw.texture = primitive.mesh, joints, primitive.texture
			draw.cutoff, draw.keep_below, draw.blend, draw.blend_state, draw.unlit, draw.reflection = primitive.cutoff, primitive.keep_below, primitive.blend, primitive.blend_state, primitive.unlit, primitive.reflection
			draw.double_sided, draw.sort_bias = primitive.double_sided, model_node.sort_bias
			draw.texture_scale, draw.texture_offset, draw.still_base, draw.water, draw.wet_floor = scale, offset, primitive.still_base, primitive.water, primitive.wet_floor
			draw.illumination = primitive.illumination
			draw.texture = set_texture(primitive, texture_sets)
			append(draws, draw)
		}
	}
	for child in model_node.children do subtree_draws(draws, model, world, child, left_out, shared, seconds, texture_sets, allocator)
}

// The primitive's base color in the node's set of its channel; its own when the set is 0 or one it has not.
@(private = "file")
set_texture :: proc(primitive: Primitive, texture_sets: [4]u8) -> ^sdl.GPUTexture {
	sets := primitive.texture_sets
	if sets.channel < 0 || sets.channel >= len(texture_sets) do return primitive.texture
	set := int(texture_sets[sets.channel])
	return set > 0 && set < len(sets.textures) && sets.textures[set] != nil ? sets.textures[set] : primitive.texture
}

// Where the base color texture sits at seconds: uv * scale + offset. Cells step left to right, then down.
texture_place :: proc(animation: gltf.Texture_Animation, seconds: f32) -> (scale, offset: [2]f32) {
	if animation.columns > 0 && animation.rows > 0 && animation.frames > 0 && animation.frame_seconds > 0 {
		cell := (animation.start + int(seconds / animation.frame_seconds)) % animation.frames
		scale = {1 / f32(animation.columns), 1 / f32(animation.rows)}
		return scale, [2]f32{f32(cell % animation.columns), f32(cell / animation.columns)} * scale
	}
	moved := animation.scroll * seconds
	return 1, moved - linalg.floor(moved)
}

// A mesh's joints to world: its own node for one with no skin; for a skinned one, as glTF says, its skin's joints
// times their inverse binds, and the mesh node's own place does not count.
@(private = "file")
mesh_joints :: proc(model: ^Model, world: []matrix[4, 4]f32, index: int, allocator := context.temp_allocator) -> []matrix[4, 4]f32 {
	skin_index := model.nodes[index].skin
	if skin_index < 0 {
		joints := make([]matrix[4, 4]f32, 1, allocator)
		joints[0] = world[index]
		return joints
	}
	skin := model.skins[skin_index]
	joints := make([]matrix[4, 4]f32, len(skin.joints), allocator)
	for joint, at in skin.joints do joints[at] = world[joint] * skin.inverse_binds[at]
	return joints
}
