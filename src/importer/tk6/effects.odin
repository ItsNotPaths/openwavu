package tk6_importer

import "core:fmt"
import "core:os"
import "../../db"
import tk6_convert "../../convert/tk6"
import tk5_convert "../../convert/tk5"
import tk5 "../../formats/tk5"
import tk6 "../../formats/tk6"
import "../../fx"

// The shared effects as effects/common/<id>.fx, by the game's effect id (the EBOOT's name table), their flipbook
// frames under textures/effects.
import_shared_effects :: proc(im: ^Import, elf: []byte) {
	defer free_all(context.temp_allocator)
	names, named := tk6.read_effect_names(elf, context.temp_allocator)
	data, read := read_file(im, tk6.SHARED_EFFECTS)
	top, split := tk6.sections(data, context.temp_allocator)
	if !named || !read || !split || len(top) < 2 {
		fail(im, "the shared effects did not read")
		return
	}
	library, ok := tk6.read_effect_library(top[1], top[0], context.temp_allocator)
	if !ok {
		fail(im, "the shared effect library did not read")
		return
	}
	flipbooks := write_flipbooks(im, "effects", library.flipbooks)
	meshes := write_meshes(im, library)
	scenes := make(map[string]tk6.Effect_Scene, context.temp_allocator)
	for scene in library.scenes do scenes[scene.name] = scene
	if !make_dir(join(im.root, "effects", "common")) {
		fail(im, "cannot create effects/common")
		return
	}
	for id, name in names {
		scene := scenes[name] or_continue
		effect := tk6_convert.scene_effect(scene, library.elements, flipbooks, meshes, context.temp_allocator) or_continue
		file := fmt.tprintf("effects/common/%d.fx", id)
		encoded, written := fx.write(effect, context.temp_allocator)
		if !written || os.write_entire_file(join(im.root, file), encoded) != nil do fail(im, "cannot write %s", file)
	}
}

// Each effect mesh as effects/meshes/<n>.glb, its textures under textures/effects; "" for one that does not read.
@(private = "file")
write_meshes :: proc(im: ^Import, library: tk6.Effect_Library) -> (files: []string) {
	files = make([]string, len(library.meshes), context.temp_allocator)
	if !make_dir(join(im.root, "effects", "meshes")) {
		fail(im, "cannot create effects/meshes")
		return
	}
	textures := make(tk5_convert.Textures, context.temp_allocator)
	for data in library.mesh_textures {
		list, read := tk5.read_ntp3(data, context.temp_allocator)
		if read do for texture in list do textures[texture.hash] = texture
	}
	texture_files := write_textures(im, "effects", textures)
	for data, index in library.meshes {
		meshes, read := tk5.read_ndp3(data, context.temp_allocator, tk6.MATERIAL_SLOTS)
		if !read do continue
		file := fmt.tprintf("effects/meshes/%d.glb", index)
		if _, written := tk6_convert.write_model(im.root, file, meshes, texture_files, nil, nil); !written {
			fail(im, "cannot write %s", file)
			continue
		}
		files[index] = file
	}
	return
}

// Each flipbook's frames as textures of owner, in frame order. The frames carry hash 0, so each is named by its
// flipbook and frame number (flipbook << 16 | frame).
@(private = "file")
write_flipbooks :: proc(im: ^Import, owner: string, flipbooks: [][][]byte) -> (files: [][]string) {
	files = make([][]string, len(flipbooks), context.temp_allocator)
	textures := make(tk5_convert.Textures, context.temp_allocator)
	for frames, index in flipbooks {
		for frame, number in frames {
			list, read := tk5.read_ntp3(frame, context.temp_allocator)
			if read && len(list) > 0 do textures[u32(index << 16 | number)] = list[0]
		}
	}
	written := write_textures(im, owner, textures)
	for frames, index in flipbooks {
		frame_files := make([dynamic]string, context.temp_allocator)
		for number in 0 ..< len(frames) do if file, has := written[u32(index << 16 | number)]; has do append(&frame_files, file)
		files[index] = frame_files[:]
	}
	return
}

GLOW_TEXTURES :: 8  // a glow item's part file section: its trail textures (NTP3 each)

// Each glow trail of a costume as effects/<character>/glow_<costume>_<n>.fx and a glow_trail row; its texture comes
// from the item's part file. (hole tk6-glow-part-bones :tags (tk6 effects) :sev polish) trails on a part's own bones (records 600 and up: weapons, cloth) are left out.
write_glow_trails :: proc(im: ^Import, character: tk6.Character, costume: string, trails: []tk6.Glow_Trail) {
	if len(trails) == 0 do return
	owner := fmt.tprintf("%s_glow", character.id)
	if !make_dir(join(im.root, "effects", character.id)) {
		fail(im, "cannot create effects/%s", character.id)
		return
	}
	for trail, index in trails {
		if trail.bone >= tk6.PART_BONE_FIRST do continue
		data := read_file(im, tk6.part_file(character, trail.part)) or_continue
		files := tk6.sections(data, context.temp_allocator) or_continue
		if len(files) <= GLOW_TEXTURES do continue
		entries := tk6.sections(files[GLOW_TEXTURES], context.temp_allocator) or_continue
		if trail.texture >= len(entries) do continue
		list, read := tk5.read_ntp3(entries[trail.texture], context.temp_allocator)
		if !read || len(list) == 0 do continue
		key := u32(trail.part << 16 | trail.texture)  // the frames carry hash 0
		textures := make(tk5_convert.Textures, context.temp_allocator)
		textures[key] = list[0]
		texture := write_textures(im, owner, textures)[key] or_continue
		effect := tk6_convert.glow_trail_effect(trail, texture, context.temp_allocator)
		file := fmt.tprintf("effects/%s/glow_%s_%d.fx", character.id, costume, index)
		encoded, written := fx.write(effect, context.temp_allocator)
		if !written || os.write_entire_file(join(im.root, file), encoded) != nil {
			fail(im, "cannot write %s", file)
			continue
		}
		db.insert(&im.w, "glow_trail", character.id, costume, i64(index), i64(trail.bone + 1), i64(trail.mode), file)
	}
}
