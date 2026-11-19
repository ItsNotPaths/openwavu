package tk6_importer

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "../../db"
import "../../gltf"
import tk6_convert "../../convert/tk6"
import tk5_convert "../../convert/tk5"
import tk6 "../../formats/tk6"
import tk5 "../../formats/tk5"
import "../../ps3"
import "../../release"
import tk5_importer "../tk5"

TK6_SCHEMA :: #load("../../db/tk6/schema.sql", string)
SCHEMA_VERSION :: "3"
DATABASE :: "tk6.db"
COSTUMES :: [?]int{tk6.PLAYER_ONE}  // costume n + 1 is the game's costume n

Progress :: tk5_importer.Progress

// One step per character and stage, one for the shared anims, one for the sounds and the rest.
PROGRESS_STEPS :: len(tk6.CHARACTERS) + len(tk6.STAGES) + 3

Import :: struct {
	game:     tk6.Game_Files,
	root:     string,
	w:        db.Writer,
	progress: ^Progress,
	textures: map[string]bool,  // <owner>/<hash> with a texture row
	failure:  string,  // the first part that did not read or write; it fails the import
}

// The game's files under usrdir -> the stock pack's files under root.
run :: proc(usrdir, root: string, progress: ^Progress = nil) -> (err: string) {
	game, opened := tk6.open_game_files(usrdir)
	if !opened do return fmt.tprintf("cannot open the game files in %s", usrdir)
	defer tk6.close_game_files(&game)
	im := Import{game = game, root = root, progress = progress}
	defer {
		for key in im.textures do delete(key)
		delete(im.textures)
	}
	for dir in ([]string{"anims", "effects", "music", "parts", "sounds", "stages", "textures"}) {
		if !make_dir(join(root, dir)) do return fmt.tprintf("cannot create %s", join(root, dir))
	}
	im.w, err = db.create(join(root, DATABASE), TK6_SCHEMA)
	if err != "" do return err
	w := &im.w
	title_id := "BLES00635"
	if sfo, read := os.read_entire_file(join(usrdir, "..", "PARAM.SFO"), context.temp_allocator); read == nil {
		title_id = ps3.read_sfo_string(sfo, "TITLE_ID") or_else title_id
	}
	db.insert(w, "source", "title_id", title_id)
	db.insert(w, "source", "schema_version", SCHEMA_VERSION)
	db.insert(w, "source", "importer_version", release.current())

	write_bank(&im, "common", read_file(&im, tk6.COMMON_ANIMS) or_else nil)
	tk6_convert.write_hit_zooms(w)
	step(&im)
	roster, listed := tk6.read_roster(game)
	if !listed do return "the move sets did not read"
	defer tk6.delete_roster(roster)
	for character in tk6.CHARACTERS {
		if err = import_character(&im, character, roster); err != "" do return strings.clone(err)
		free_all(context.temp_allocator)
		step(&im)
	}
	elf, eboot_read := read_eboot(&im, usrdir)
	defer delete(elf)
	stage_music: map[int]string
	if eboot_read {
		stage_music = import_sounds(&im, elf)
		import_shared_effects(&im, elf)
	}
	defer delete_stage_music(stage_music)
	for stage, number in tk6.STAGES {
		music: db.Value = db.Null{}
		if track, has := stage_music[number]; has do music = track
		import_stage(&im, stage, music)
		tk6_convert.write_stage_arena(w, stage.id, number)
		free_all(context.temp_allocator)
		step(&im)
	}
	if err = db.finish(w); err != "" do return err
	return im.failure
}

// EBOOT.BIN decrypted with the disc's keys; its tables are found by shape (sound, effect names).
read_eboot :: proc(im: ^Import, usrdir: string) -> (elf: []byte, ok: bool) {
	self, read_error := os.read_entire_file(join(usrdir, "EBOOT.BIN"), context.allocator)
	if read_error != nil {
		fail(im, "cannot read EBOOT.BIN")
		return
	}
	defer delete(self)
	decrypt_error: string
	elf, decrypt_error = ps3.decrypt_self(self, nil)
	if decrypt_error != "" {
		fail(im, "EBOOT.BIN: %s", decrypt_error)
		return
	}
	return elf, true
}

// A part that does not read would change the stock hash, so it can not play online: the import fails instead.
fail :: proc(im: ^Import, format: string, args: ..any) {
	if im.failure == "" do im.failure = fmt.aprintf(format, ..args)
}

step :: proc(im: ^Import) {
	if im.progress != nil do sync.atomic_add(&im.progress.done, 1)
}

import_character :: proc(im: ^Import, character: tk6.Character, roster: []tk6.Roster_Entry) -> (err: string) {
	w := &im.w
	id := character.id
	game_index: db.Value = character.number == tk6.MOKUJIN ? db.Null{} : i64(character.chara)  // the module draws Mokujin's move sets
	db.insert(w, "character", id, character.name, game_index, i64(character.model))

	motbin_index := -1
	for entry in roster do if entry.name == character.motbin do motbin_index = entry.index
	data, read := read_file(im, motbin_index)
	if !read do return fmt.tprintf("%s: no move set %s", id, character.motbin)
	motbin, parsed := tk6.read_motbin(data, context.temp_allocator)
	if !parsed do return fmt.tprintf("%s: move set did not read", id)
	fallbacks: tk6_convert.Fallbacks
	defer tk6_convert.delete_fallbacks(fallbacks)
	if err = tk6_convert.write_moveset_rows(w, id, id, motbin, &fallbacks); err != "" do return

	container_index, paired := tk6.anim_container(im.game, motbin_index)
	if !paired do return fmt.tprintf("%s: no anim container", id)
	container := read_file(im, container_index) or_else nil
	banks, unpacked := tk5.sections(container, context.temp_allocator)
	if !unpacked || len(banks) == 0 do return fmt.tprintf("%s: anim container did not read", id)
	if !bank_fits(motbin, banks[0]) do return fmt.tprintf("%s: anim container %d does not fit the move set", id, container_index)
	write_bank(im, id, banks[0])

	body_data, has_body := read_file(im, tk6.body_file(character))
	if !has_body do return fmt.tprintf("%s: no body model", id)
	body := tk6.sections(body_data, context.temp_allocator) or_else nil
	if len(body) <= tk6.MODEL_BONES do return fmt.tprintf("%s: body model did not read", id)
	bone, has_bone := tk6.read_bone(body[tk6.MODEL_BONES], context.temp_allocator)
	skeleton, mapped := tk6_convert.sim_skeleton(bone)
	if !has_bone || !mapped do return fmt.tprintf("%s: skeleton did not read", id)
	bones := tk6_convert.glb_skeleton(bone, nil, context.temp_allocator)

	hand_poses, has_hand_poses := tk6.embedded_bank(motbin, data, tk5.BANK_HANDS)
	face_poses, has_face_poses := tk6.embedded_bank(motbin, data, tk5.BANK_FACE)
	if !has_hand_poses || !has_face_poses || len(banks) <= tk5.BANK_FACE do return fmt.tprintf("%s: no hand or face banks", id)
	write_hand_bank(im, fmt.tprintf("%s/hand_poses", id), hand_poses, bones)
	if !tk5.empty_bank(banks[tk5.BANK_HANDS]) do write_hand_bank(im, fmt.tprintf("%s/hand_gestures", id), banks[tk5.BANK_HANDS], bones)  // Mokujin's is empty
	write_face_bank(im, fmt.tprintf("%s/face_poses", id), face_poses, bones)
	if !tk5.empty_bank(banks[tk5.BANK_FACE]) do write_face_bank(im, fmt.tprintf("%s/face_clips", id), banks[tk5.BANK_FACE], bones)
	if len(banks) > tk5.BANK_CAMERAS do write_camera_bank(im, fmt.tprintf("%s/cameras", id), banks[tk5.BANK_CAMERAS])
	tk5_convert.write_skeleton_rows(w, id, skeleton)
	idle, has_idle := idle_anim(im, motbin, banks[0])
	if !has_idle do return fmt.tprintf("%s: standing idle did not read", id)
	tk6_convert.write_body(w, id, character.model, tk5_convert.head_top(&skeleton, idle))
	tk6_convert.write_body_points(w, id, character.chara)
	tk6_convert.write_gaze(w, id, character.chara)
	tk6_convert.write_body_rules(w, id, character.model)

	first_mesh_node, body_written := import_body(im, character, bone)
	if !body_written do return fmt.tprintf("%s: body model did not convert", id)
	for costume in COSTUMES do import_costume(im, character, costume, first_mesh_node)
	free_all(context.temp_allocator)
	converted, items_read := import_item_parts(im, character)
	defer delete(converted)
	if !items_read do return fmt.tprintf("%s: item file did not read", id)
	items, _ := tk6.read_item_file(im.game, character, context.temp_allocator)
	costumes := COSTUMES
	tk6_convert.write_items(w, character, items, costumes[:], converted[:], first_mesh_node)
	for item, index in items.items {
		if len(item.parts) == 0 || item.parts[0].file_slot == tk6.NO_FILE_SLOT do continue
		key := tk6_convert.item_key(character, index)
		write_glow_trails(im, character, key, index, item.parts[0].file_slot, item.glow_trails)
		write_item_effects(im, character, key, item.parts[0].file_slot, item.effect_rows)
	}
	return ""
}

// Every container anim id of the move set is in the bank: the pairing of move set and container holds.
bank_fits :: proc(motbin: tk6.Motbin, own_bank: []byte) -> bool {
	bank, read := tk6.read_mota(own_bank, context.temp_allocator)
	if !read do return false
	for move in motbin.moves {
		if move.animation & tk6.CONTAINER_BANK != 0 && int(move.animation & tk6.ANIM_INDEX) >= bank.count do return false
	}
	return true
}

// Alias 1's anim: the standing idle, whose head end height the body row keeps.
idle_anim :: proc(im: ^Import, motbin: tk6.Motbin, own_bank: []byte) -> (idle: tk5.Anim, ok: bool) {
	move := int(motbin.aliases[tk5_convert.IDLE_STAND_ALIAS])
	if move >= len(motbin.moves) do return
	anim := motbin.moves[move].animation
	bank_data := anim & tk6.COMMON_BANK != 0 ? read_file(im, tk6.COMMON_ANIMS) or_return : own_bank
	bank := tk6.read_mota(bank_data, context.temp_allocator) or_return
	idle = tk6.read_mota_anim(bank, int(anim & tk6.ANIM_INDEX), context.temp_allocator) or_return
	return idle, idle.frames > 0
}

body_part_id :: proc(character: tk6.Character) -> string {return fmt.tprintf("%s_body", character.id)}

// The body model, on which every part hangs, and its bone rows.
import_body :: proc(im: ^Import, character: tk6.Character, bone: tk5.Skeleton) -> (first_mesh_node: int, ok: bool) {
	body_part := body_part_id(character)
	first_mesh_node = write_part(im, character.id, body_part, "body", body_part, tk6.body_file(character), colour_files = false) or_return
	for joint, index in tk6_convert.glb_skeleton(bone, nil, context.temp_allocator).bones {
		names := tk5_importer.SKELETON_NAMES
		standard: db.Value = index < len(names) ? names[index] : db.Null{}
		joint_name := index < len(names) ? names[index] : fmt.tprintf("helper_%d", index)
		db.insert(&im.w, "bone", body_part, i64(index), i64(joint.parent), joint_name, standard)
	}
	return first_mesh_node, true
}

// Every part file the character's items name, one glb each; temp memory is freed after each one. converted: the file
// slots that have a part row.
// (hole tk6-costume-effects :tags (tk6 importer look effects) :sev polish) effect parts are not drawn: their particles (section 9) are not imported.
// (hole tk6-rigid-parts :tags (tk6 importer look) :sev gap) boneless parts that are not glows (swords, guns, glasses, some hats; 442 files) are not converted: which bone holds them is not traced, and the waist weapons have no textures of their own.
import_item_parts :: proc(im: ^Import, character: tk6.Character) -> (converted: [dynamic]int, ok: bool) {
	file_slots: [dynamic]int
	defer delete(file_slots)
	{
		items := tk6.read_item_file(im.game, character, context.temp_allocator) or_return
		for item in items.items do for part in item.parts {
			if part.file_slot != tk6.NO_FILE_SLOT && !slice.contains(file_slots[:], part.file_slot) do append(&file_slots, part.file_slot)
		}
		free_all(context.temp_allocator)
	}
	slice.sort(file_slots[:])
	for file_slot in file_slots {
		defer free_all(context.temp_allocator)
		file := tk6.part_file(character, file_slot)
		if tk6.is_boneless_model(im.game, file) do continue
		if _, written := write_part(im, character.id, tk6_convert.item_part_id(character, file_slot), "item", body_part_id(character), file, colour_files = true); !written {
			fail(im, "%s: part %d did not convert", character.id, file_slot)
			continue
		}
		append(&converted, file_slot)
	}
	return converted, true
}

// The costume's rows: its parts (converted by import_item_parts) and the body meshes they cover.
// (hole tk6-costumes :tags (tk6 importer) :sev polish) only costume 1 is imported; the 2P parts are mapped.
// (hole tk6-devil-jin-hair :tags (tk6 importer look) :sev polish) Devil Jin shows bald in play: his hair part is missing or wrong.
import_costume :: proc(im: ^Import, character: tk6.Character, costume: int, first_mesh_node: int) {
	w := &im.w
	id := character.id
	name := fmt.tprintf("%d", costume + 1)
	worn, read := tk6.read_costume(im.game, character, costume, context.temp_allocator)
	if !read {
		fail(im, "%s: costume %s did not read", id, name)
		return
	}
	db.insert(w, "costume", id, name)
	tk6_convert.write_costume_index(w, character, costume, name)
	db.insert(w, "costume_voice", id, name, i64(character.number))
	db.insert(w, "costume_texture_set", id, name, i64(worn.colours[0]), i64(worn.colours[1]), i64(worn.colours[2]), i64(worn.body_texture_set))
	body_part := body_part_id(character)
	db.insert(w, "costume_part", id, name, body_part)
	hidden := make(map[int]bool, context.temp_allocator)
	for part in worn.parts {
		if tk6.is_boneless_model(im.game, tk6.part_file(character, part.slot)) do continue
		for mesh in part.hidden_meshes do hidden[mesh] = true
		db.insert(w, "costume_part", id, name, tk6_convert.item_part_id(character, part.slot))
	}
	meshes := slice.map_keys(hidden, context.temp_allocator) or_else nil
	slice.sort(meshes)
	for mesh in meshes do db.insert(w, "part_hidden_mesh", body_part, i64(first_mesh_node + mesh + 1))
}

// One model file as parts/<owner>/<part>.glb on its own skeleton (the body's bones, then its cloth joints), and its
// part row. Its textures are its own and set 0 of each material channel; the other sets go to material extras.
// (hole tk6-physics :tags (tk6 importer) :sev polish) ties and cloth flaps are rigid (user: no physics for now); model section 3 is the swing data, unread.
write_part :: proc(im: ^Import, owner, part, slot, skeleton_part: string, file: int, colour_files: bool) -> (first_mesh_node: int, ok: bool) {
	sections := tk6.sections(read_file(im, file) or_return, context.temp_allocator) or_return
	if len(sections) <= tk6.MODEL_BONES do return
	bone := tk6.read_bone(sections[tk6.MODEL_BONES], context.temp_allocator) or_return
	textures := make(tk6_convert.Textures, context.temp_allocator)
	add_textures(&textures, sections[tk6.MODEL_TEXTURES])
	channels := channel_sets(im, colour_files ? file : -1, sections)
	for sets in channels do if len(sets) > 0 do for hash, texture in sets[0] do if hash not_in textures do textures[hash] = texture
	files := write_textures(im, owner, textures)
	texture_sets := make(map[u32]tk6_convert.Texture_Set_Files, context.temp_allocator)
	for sets, channel in channels {
		if len(sets) < 2 do continue
		for hash in sets[0] {
			if hash not_in files do continue
			set_files := make([]string, len(sets), context.temp_allocator)
			set_files[0] = files[hash]
			for set in 1 ..< len(sets) do if texture, has := sets[set][hash]; has {
				set_files[set] = write_texture(im, owner, fmt.tprintf("%08x_%d_%d", hash, channel, set), texture)
			}
			texture_sets[hash] = {channel, set_files}
		}
	}
	meshes := tk6.read_ndp3(sections[tk6.MODEL_MESHES], context.temp_allocator, tk6.MATERIAL_SLOTS) or_return
	skeleton := tk6_convert.glb_skeleton(bone, meshes, context.temp_allocator)
	make_dir(join(im.root, "parts", owner)) or_return
	glb := fmt.tprintf("parts/%s/%s.glb", owner, part)
	first_mesh_node = tk6_convert.write_model(im.root, glb, meshes, files, nil, skeleton, texture_sets = texture_sets) or_return
	db.insert(&im.w, "part", part, owner, slot, skeleton_part, glb)
	return first_mesh_node, true
}

// The texture sets of each material channel by set: channels 0..COLOUR_CHANNELS-1 the colours of the part's colour
// files (set = colour), the last the model's own sets. A missing set stays empty: the material keeps its own.
// file -1: a model with no colour files (the body).
// (hole tk6-colour-tint :tags (tk6 importer render) :sev polish) every colour set is saved as a full texture copy (textures 761M -> 2.9G with all parts); a tint the host applies per channel would replace the copies.
channel_sets :: proc(im: ^Import, file: int, sections: [][]byte) -> (channels: [tk6.COLOUR_CHANNELS + 1][]tk6_convert.Textures) {
	for channel in 0 ..< tk6.COLOUR_CHANNELS {
		if file < 0 do break
		sets := make([]tk6_convert.Textures, tk6.COLOUR_FILES * tk6.COLOUR_SETS, context.temp_allocator)
		colour_sections: [][]byte
		for &textures, colour in sets {
			file_after_part, set := tk6.colour_set(channel, colour)
			if set == 0 do colour_sections = tk6.sections(read_file(im, file + file_after_part) or_else nil, context.temp_allocator) or_else nil
			textures = make(tk6_convert.Textures, context.temp_allocator)
			if set < len(colour_sections) do add_textures(&textures, colour_sections[set])
		}
		channels[channel] = without_empty_tail(sets)
	}
	if len(sections) > tk6.MODEL_TEXTURE_SETS {
		own := tk6.sections(sections[tk6.MODEL_TEXTURE_SETS], context.temp_allocator) or_else nil
		sets := make([]tk6_convert.Textures, len(own), context.temp_allocator)
		for &textures, set in sets {
			textures = make(tk6_convert.Textures, context.temp_allocator)
			add_textures(&textures, own[set])
		}
		channels[tk6.COLOUR_CHANNELS] = without_empty_tail(sets)
	}
	return
}

without_empty_tail :: proc(sets: []tk6_convert.Textures) -> []tk6_convert.Textures {
	count := len(sets)
	for count > 0 && len(sets[count - 1]) == 0 do count -= 1
	return sets[:count]
}

add_textures :: proc(textures: ^tk6_convert.Textures, section: []byte) {
	for texture in tk6.read_ntp3(section, context.temp_allocator) or_else nil do if texture.hash not_in textures do textures[texture.hash] = texture
}

// The six layers as one glb, each placed by its nodes, and the walls and floor.
// (hole tk6-stage-look :tags (tk6 importer) :sev polish) stage blend modes, node anims (gyas) and the effect list are not read.
// (hole tk6-stage-angle-fade :tags (tk6 importer look) :sev polish) render record +0xdc & 0xf fades (by the node's facing, camera distance) and & 0xf0 facing modes are not read.
import_stage :: proc(im: ^Import, stage: tk6.Stage, music: db.Value) {
	collision, has_collision := tk6.read_stage_collision(im.game, stage, context.temp_allocator)
	if !has_collision {
		fail(im, "stage %s: collision did not read", stage.id)
		return
	}
	textures := make(tk6_convert.Textures, context.temp_allocator)
	meshes: [dynamic]tk6.Mesh
	matrices: [dynamic]Maybe([16]f32)
	layers: [dynamic]int
	animations: [dynamic]gltf.Texture_Animation
	meshes.allocator, matrices.allocator, layers.allocator, animations.allocator = context.temp_allocator, context.temp_allocator, context.temp_allocator, context.temp_allocator
	for layer in 0 ..< tk6.STAGE_LAYERS {
		read, ok := tk6.read_stage_layer(im.game, stage, layer, context.temp_allocator)
		if !ok {
			fail(im, "stage %s: layer %d did not read", stage.id, layer)
			return
		}
		for texture in read.textures do textures[texture.hash] = texture
		if layer == tk6.SPAWNED_LAYER do continue  // its textures are the other layers' too
		append(&meshes, ..read.meshes)
		append(&matrices, ..read.matrices)
		for _ in read.meshes do append(&layers, layer)
		for animation in read.animations do append(&animations, tk6_convert.texture_animation(animation, len(animations)))
	}
	lower_stage(matrices[:], &collision)
	// File layer k is the game's stage layer STAGE_LAYERS - 1 - k (its "stg_n" element; layer 0 holds the effects). Blended
	// draws go lowest order first: the sky, then the scenery, then the effects with the fighters (order 0) by distance.
	layer_orders: [tk6.STAGE_LAYERS]int
	for &order, layer in layer_orders do order = -layer
	file := fmt.tprintf("stages/%s.glb", stage.id)
	texture_files := write_textures(im, stage.id, textures)
	if _, written := tk6_convert.write_model(im.root, file, meshes[:], texture_files, nil, nil, matrices[:], layers[:], layer_orders[:], animations = animations[:]); !written {
		fail(im, "stage %s: model did not write", stage.id)
		return
	}
	collision_file, surfaces_file := fmt.tprintf("stages/%s.collision.glb", stage.id), fmt.tprintf("stages/%s.surfaces", stage.id)
	if !tk6_convert.write_stage_collision(join(im.root, collision_file), join(im.root, surfaces_file), collision) {
		fail(im, "stage %s: collision did not write", stage.id)
		return
	}
	db.insert(&im.w, "stage", stage.id, stage.id, db.Null{}, file, collision_file, surfaces_file, music, f64(0), f64(0))
}

// The start level stands at y 0, the model and the collision alike; lower levels keep their drop below it.
lower_stage :: proc(matrices: []Maybe([16]f32), collision: ^tk6.Stage_Collision) {
	IDENTITY :: [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	TRANSLATION_Y :: 13  // row vectors
	start_height := collision.heights[0]
	for &placed in matrices {
		lowered := placed.? or_else IDENTITY
		lowered[TRANSLATION_Y] -= start_height
		placed = lowered
	}
	for &floor in collision.floors do for &corner in floor.corners do corner.y -= start_height
	for &wall in collision.walls do for &corner in wall.corners do corner.y -= start_height
	for &height in collision.heights do height -= start_height
}

// Each new hash of owner as a texture row. Returns the file of every hash, written now or before.
write_textures :: proc(im: ^Import, owner: string, textures: tk6_convert.Textures) -> (files: tk5_convert.Texture_Files) {
	files = make(tk5_convert.Texture_Files, context.temp_allocator)
	hashes, _ := slice.map_keys(textures, context.temp_allocator)
	slice.sort(hashes)
	for hash in hashes do if file := write_texture(im, owner, fmt.tprintf("%08x", hash), textures[hash], hash); file != "" do files[hash] = file
	return
}

// textures/<owner>/<name>.dds once per import, and its texture row when hash is given; "" when it does not convert.
write_texture :: proc(im: ^Import, owner, name: string, texture: tk6.Texture, hash: Maybe(u32) = nil) -> (file: string) {
	if !make_dir(join(im.root, "textures", owner)) {
		fail(im, "cannot create textures/%s", owner)
		return
	}
	file = fmt.tprintf("textures/%s/%s.dds", owner, name)
	key := fmt.tprintf("%s/%s", owner, name)
	if key in im.textures do return
	dds, converted := tk6_convert.texture_dds(texture, context.temp_allocator)
	if !converted || os.write_entire_file(join(im.root, file), dds) != nil {
		fail(im, "texture %s did not convert", key)
		return ""
	}
	if number, has := hash.?; has do db.insert(&im.w, "texture", owner, i64(number), file)
	im.textures[strings.clone(key)] = true
	return
}

// Every anim of a MOTA bank as anims/<owner>/<idx>.anim. Ids that share a record share the file of the first one.
write_bank :: proc(im: ^Import, owner: string, data: []byte) {
	bank, ok := tk6.read_mota(data, context.temp_allocator)
	if !ok {
		fail(im, "%s: anim bank did not read", owner)
		return
	}
	if !make_dir(join(im.root, "anims", owner)) {
		fail(im, "cannot create anims/%s", owner)
		return
	}
	Written :: struct {file: string, frames: int}
	written := make(map[int]Written, context.temp_allocator)  // by record start
	for index in 0 ..< bank.count {
		start := tk6.mota_anim_start(bank, index)
		if shared, has := written[start]; has {
			db.insert(&im.w, "anim", owner, i64(index), i64(shared.frames), shared.file)
			continue
		}
		anim, decoded := tk6.read_mota_anim(bank, index, context.temp_allocator)
		file := fmt.tprintf("anims/%s/%d.anim", owner, index)
		if !decoded || !tk5_convert.write_anim(join(im.root, file), anim) {
			fail(im, "%s: anim %d did not convert", owner, index)
			continue
		}
		written[start] = {file, anim.frames}
		db.insert(&im.w, "anim", owner, i64(index), i64(anim.frames), file)
	}
}

// A finger bank (TK5's layout) as anims/<owner>.glb on the character's bones. The pose bank's clip 0 is the pose library:
// frame i = pose i.
write_hand_bank :: proc(im: ^Import, owner: string, data: []byte, bones: tk5.Skeleton) {
	write_clip_bank(im, owner, bones, proc(path: string, bones: tk5.Skeleton, data: []byte) -> bool {
		bank := tk5.read_hand_bank(data) or_return
		return tk6_convert.write_hand_clips(path, bones, bank)
	}, data)
}

// A face bank as anims/<owner>.glb on the character's bones. The pose bank's record 0 is the face values: frame i = face
// value i; its other records are the voice faces. The clip bank holds the Start/Win faces.
write_face_bank :: proc(im: ^Import, owner: string, data: []byte, bones: tk5.Skeleton) {
	write_clip_bank(im, owner, bones, proc(path: string, bones: tk5.Skeleton, data: []byte) -> bool {
		bank := tk6.read_mota(data, context.temp_allocator) or_return
		return tk6_convert.write_face_clips(path, bones, bank)
	}, data)
}

// Every plain clip of a camera bank as anims/<owner>/<idx>.anim; clip i is the Start/Win move's camera property value.
write_camera_bank :: proc(im: ^Import, owner: string, data: []byte) {
	bank, read := tk6.read_mota(data, context.temp_allocator)
	if !read {
		fail(im, "%s: camera bank did not read", owner)
		return
	}
	if !make_dir(join(im.root, "anims", owner)) {
		fail(im, "cannot create anims/%s", owner)
		return
	}
	for index in 0 ..< bank.count {
		keys := tk6.read_camera_clip(bank, index, context.temp_allocator) or_continue
		file := fmt.tprintf("anims/%s/%d.anim", owner, index)
		if !tk6_convert.write_camera_anim(join(im.root, file), keys) {
			fail(im, "%s: camera clip %d did not convert", owner, index)
			continue
		}
		db.insert(&im.w, "anim", owner, i64(index), i64(len(keys)), file)
	}
}

write_clip_bank :: proc(im: ^Import, owner: string, bones: tk5.Skeleton, write: proc(path: string, bones: tk5.Skeleton, data: []byte) -> bool, data: []byte) {
	file := fmt.tprintf("anims/%s.glb", owner)
	if !make_dir(join(im.root, "anims", owner[:strings.last_index_byte(owner, '/')])) {
		fail(im, "cannot create the folder of %s", file)
		return
	}
	if !write(join(im.root, file), bones, data) {
		fail(im, "%s: clips did not convert", owner)
		return
	}
	db.insert(&im.w, "clip_bank", owner, file)
}

// A file in temp memory; not ok for an empty slot.
read_file :: proc(im: ^Import, index: int) -> (data: []byte, ok: bool) {
	return tk6.read_file(im.game, index, allocator = context.temp_allocator)
}

make_dir :: tk5_importer.make_dir
join :: tk5_importer.join
