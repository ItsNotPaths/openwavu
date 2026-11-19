// The TK6 import of the whole roster and every stage gives a pack the TK6 sim plays and the host draws. Needs
// ../tk6decomp/game and build.sh's build/modules/tk6; skips without the game.
package tests

import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "../src/content"
import "../src/db"
import "../src/fx"
import "../src/imports"
import "../src/render"
import "../src/sim"
import "../src/titlepack"
import "../src/wasm"
import tk6 "../src/formats/tk6"
import tk6_importer "../src/importer/tk6"

TK6_GAME :: "../tk6decomp/game"
TK6_TEST_PACKS :: "build/tk6_test_packs"
TK6_GAMEPLAY :: "build/modules/tk6/gameplay.wasm"
TK6_STAGE :: "stage_00"

@(private = "file")
tk6_import: struct {
	once:  sync.Once,
	error: string,
}

// One import for every TK6 test; "" when the game is not here.
@(private)
tk6_pack :: proc(t: ^testing.T) -> (pack: string, ok: bool) {
	if !os.exists(TK6_GAME) do return
	sync.once_do(&tk6_import.once, proc() {tk6_import.error = tk6_importer.build_pack({TK6_GAME}, TK6_TEST_PACKS)})
	return TK6_TEST_PACKS + "/" + tk6_importer.STOCK_PACK, testing.expect_value(t, tk6_import.error, "")
}

// modules/tk6/loadout.h
T6_Loadout :: struct {
	character:  [32]u8,
	costume:    u32,
	shop_items: [23]u16,
	colours:    [3]u8,
}

tk6_loadout_bytes :: proc(character: string) -> []byte {
	loadout := new(T6_Loadout, context.temp_allocator)
	copy(loadout.character[:], character)
	loadout.costume = 1
	return ([^]byte)(loadout)[:size_of(T6_Loadout)]
}

TK6_POSE_TOOL :: "build/tk6_pose_check"
TK5_PACK :: "packs/tekken5dr"

// Frame 0 of an anim through the TK6 sim's pose code (tests/ref/tk6_pose_check.c): each bone's world position in mm.
@(private = "file")
pose_bones :: proc(database, character, anim: string) -> (bones: [dynamic][3]f32, ok: bool) {
	state, stdout, _, err := os.process_exec({command = {TK6_POSE_TOOL, database, character, anim}}, context.temp_allocator)
	if err != nil || state.exit_code != 0 do return
	bones.allocator = context.temp_allocator
	for line in strings.split_lines(string(stdout), context.temp_allocator) {
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) != 4 do continue
		position: [3]f32
		for axis in 0 ..< 3 do position[axis] = strconv.parse_f32(fields[axis + 1]) or_return
		append(&bones, position)
	}
	return bones, true
}

@(private = "file")
build_pose_tool :: proc() -> bool {
	sim :: "modules/tk6/sim/"
	state, _, _, err := os.process_exec({command = {"cc", "-std=c23", "-fwrapv", "-ffp-contract=off", "-Imodules/tk6", "-Isdk/include", "-Ivendor/sqlite", "-Ivendor/jsmn",
		"-o", TK6_POSE_TOOL, "tests/ref/tk6_pose_check.c", "modules/tk6/load.c", sim + "stage_file.c", sim + "anim.c", sim + "fighter_data.c", sim + "motbin.c",
		sim + "skel.c", sim + "math.c", sim + "quat.c", sim + "vec.c", "vendor/sqlite/libsqlite3.a", "-lpthread", "-lm"}}, context.temp_allocator)
	return err == nil && state.exit_code == 0
}

// Kazuya's standing idle stands: head over chest over hips over feet, feet on the floor, and within a few mm of TK5's
// idle through the same pose code (the two games share this clip).
@(test)
tk6_idle_stands :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported || !os.exists(TK5_PACK) do return
	if !testing.expect(t, build_pose_tool(), "tests/ref/tk6_pose_check.c did not build") do return
	IDLE_TK6 :: "/anims/kazuya/66.anim"
	IDLE_TK5 :: "/anims/kazuya/16.anim"
	HIPS, CHEST, HEAD, RIGHT_FOOT, LEFT_FOOT :: 0, 2, 4, 16, 20
	FOOT_HEIGHT_MAX :: 200
	CLOSE_TO_TK5 :: 20  // mm

	bones, posed := pose_bones(strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator), "kazuya", strings.concatenate({pack_dir, IDLE_TK6}, context.temp_allocator))
	reference, reference_posed := pose_bones(TK5_PACK + "/tk5.db", "kazuya", TK5_PACK + IDLE_TK5)
	if !testing.expect(t, posed && reference_posed, "the pose tool failed") do return
	testing.expectf(t, bones[HEAD].y > bones[CHEST].y && bones[CHEST].y > bones[HIPS].y, "head %v chest %v hips %v", bones[HEAD].y, bones[CHEST].y, bones[HIPS].y)
	for foot in ([]int{RIGHT_FOOT, LEFT_FOOT}) {
		testing.expectf(t, bones[HIPS].y > bones[foot].y, "foot %d above the hips", foot)
		testing.expectf(t, bones[foot].y > 0 && bones[foot].y < FOOT_HEIGHT_MAX, "foot %d height %v", foot, bones[foot].y)
	}
	if !testing.expect_value(t, len(bones), len(reference)) do return
	for bone, slot in bones {
		apart := bone - reference[slot]
		distance := apart.x * apart.x + apart.y * apart.y + apart.z * apart.z
		testing.expectf(t, distance < CLOSE_TO_TK5 * CLOSE_TO_TK5, "bone %d: %v against TK5's %v", slot, bone, reference[slot])
	}
}

// Kazuya vs Kazuya on the stage: two bots play the match to its end in the TK6 sim. With no clock only falls end
// rounds, so the moves, anims and hit boxes connect.
@(test)
tk6_import_plays_a_match :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	code, read_err := os.read_entire_file(TK6_GAMEPLAY, context.temp_allocator)
	if !testing.expect(t, read_err == nil, "build.sh builds " + TK6_GAMEPLAY) do return
	pack, opened := content.open_pack(pack_dir)
	if !testing.expect(t, opened) do return
	defer content.close_pack(&pack)
	engine := wasm.engine_create()
	defer wasm.engine_destroy(engine)
	module, compile_err := wasm.compile(engine, code)
	if !testing.expect_value(t, compile_err, "") do return
	defer wasm.module_destroy(module)

	params := make(map[string]string, context.temp_allocator)
	params["stage"] = TK6_STAGE
	params["round_time"] = "0"
	w, err := sim.create(engine, module, &pack, params, {tk6_loadout_bytes("kazuya"), tk6_loadout_bytes("kazuya")}, 7)
	if !testing.expect_value(t, err, "") do return
	defer sim.destroy(w)
	MATCH_FRAMES_MAX :: 60_000
	for _ in 0 ..< MATCH_FRAMES_MAX {
		pads: [2]sim.Input
		for side in 0 ..< 2 {
			pads[side], err = sim.bot_pad(w, side)
			if !testing.expect_value(t, err, "") do return
		}
		if !testing.expect_value(t, sim.step(w, pads), "") do return
		if len(w.inputs.events) > 0 && w.inputs.events[len(w.inputs.events) - 1].kind == .Match_End do break
	}
	kos := 0
	for event in w.inputs.events do if event.kind == .KO do kos += 1
	ended := len(w.inputs.events) > 0 && w.inputs.events[len(w.inputs.events) - 1].kind == imports.Event_Kind.Match_End
	testing.expect(t, ended && kos >= 2, "the match did not end in falls")
}

// Every character against itself, each on the next stage in turn: the sim starts and two bots fight for a while.
@(test)
tk6_roster_plays :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	code, read_err := os.read_entire_file(TK6_GAMEPLAY, context.temp_allocator)
	if !testing.expect(t, read_err == nil, "build.sh builds " + TK6_GAMEPLAY) do return
	pack, opened := content.open_pack(pack_dir)
	if !testing.expect(t, opened) do return
	defer content.close_pack(&pack)
	engine := wasm.engine_create()
	defer wasm.engine_destroy(engine)
	module, compile_err := wasm.compile(engine, code)
	if !testing.expect_value(t, compile_err, "") do return
	defer wasm.module_destroy(module)

	FIGHT_FRAMES :: 600
	stages := tk6.STAGES
	for character, number in tk6.CHARACTERS {
		params := make(map[string]string, context.temp_allocator)
		params["stage"] = stages[number % len(stages)].id
		w, err := sim.create(engine, module, &pack, params, {tk6_loadout_bytes(character.id), tk6_loadout_bytes(character.id)}, 7)
		if !testing.expectf(t, err == "", "%s on %s: %s", character.id, params["stage"], err) do continue
		defer sim.destroy(w)
		for _ in 0 ..< FIGHT_FRAMES {
			pads: [2]sim.Input
			for side in 0 ..< 2 do pads[side], err = sim.bot_pad(w, side)
			if err == "" do err = sim.step(w, pads)
			if !testing.expectf(t, err == "", "%s: %s", character.id, err) do break
		}
	}
}

// Every fighter's body, the parts its default costumes' items name, and the stage load in the host's model loader; the bodies and the stage with textures
// (some parts of Nancy and Azazel draw none).
@(test)
tk6_import_models_load :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	g, has_gpu := test_gpu_create(t)
	if !has_gpu do return
	defer test_gpu_destroy(&g)
	files, opened := titlepack.open_files(pack_dir)
	if !testing.expect(t, opened) do return
	defer titlepack.close_files(&files)
	assets := render.assets_create(files)
	defer render.assets_destroy(&assets, &g)
	handle: ^db.Sqlite
	defer db.close_v2(handle)
	database := strings.clone_to_cstring(strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator), context.temp_allocator)
	if !testing.expect_value(t, db.open_v2(database, &handle, db.OPEN_READWRITE, nil), db.OK) do return
	stmt: ^db.Stmt
	defer db.finalize(stmt)
	PARTS :: "SELECT DISTINCT part.file, part.slot = 'body' FROM part WHERE slot = 'body' OR id IN (SELECT item_part.part FROM item_part JOIN costume_item USING (item))"
	if !testing.expect_value(t, db.prepare_v2(handle, PARTS, -1, &stmt, nil), db.OK) do return
	Model :: struct {
		file:          string,
		needs_texture: bool,
	}
	models := make([dynamic]Model, context.temp_allocator)
	append(&models, Model{"stages/" + TK6_STAGE + ".glb", true})
	for db.step(stmt) == db.ROW {
		append(&models, Model{strings.clone(string(db.column_text(stmt, 0)), context.temp_allocator), db.column_int64(stmt, 1) != 0})
	}
	for model in models {
		loaded := render.asset_model(&assets, &g, render.asset_id(&assets, model.file))
		if !testing.expectf(t, loaded != nil, "%s does not load", model.file) do continue
		if !model.needs_texture do continue
		textured := false
		for mesh in loaded.meshes do for primitive in mesh do textured ||= primitive.texture != nil
		testing.expectf(t, textured, "%s draws no texture", model.file)
	}
}

// Stage 00's waterfalls scroll and stage 01's fire steps through cells: the host places their textures differently a
// moment later. Stage 00's water draws with its ripples and shine, its floor with its cube reflection.
// (hole tk6-stage-test-segfault :tags (tk6 tools) :sev gap) segfaults when it runs after the other GPU tests in one single-threaded run; passes alone.
@(test)
tk6_stage_textures_move :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	g, has_gpu := test_gpu_create(t)
	if !has_gpu do return
	defer test_gpu_destroy(&g)
	files, opened := titlepack.open_files(pack_dir)
	if !testing.expect(t, opened) do return
	defer titlepack.close_files(&files)
	assets := render.assets_create(files)
	defer render.assets_destroy(&assets, &g)
	for file in ([]string{"stages/stage_00.glb", "stages/stage_01.glb"}) {
		loaded := render.asset_model(&assets, &g, render.asset_id(&assets, file))
		if !testing.expectf(t, loaded != nil, "%s does not load", file) do continue
		moving := 0
		for node in loaded.nodes {
			scale, offset := render.texture_place(node.texture_animation, 0)
			later_scale, later_offset := render.texture_place(node.texture_animation, 0.7)
			if scale != later_scale || offset != later_offset do moving += 1
		}
		testing.expectf(t, moving > 10, "%s: %d nodes with moving textures", file, moving)
	}
	stage := render.asset_model(&assets, &g, render.asset_id(&assets, "stages/stage_00.glb"))
	if stage == nil do return
	water, wet_floor := 0, 0
	for mesh in stage.meshes do for primitive in mesh {
		surface := primitive.water
		if surface.ripples != nil && surface.moving_ripples != nil && surface.shine_mask != nil && surface.highlight_power > 0 do water += 1
		if primitive.wet_floor.cube != nil && primitive.wet_floor.reflection_mask != nil do wet_floor += 1
	}
	testing.expectf(t, water >= 6, "stage_00: %d water primitives", water)
	testing.expectf(t, wet_floor == 1, "stage_00: %d wet floor primitives", wet_floor)
}

// Every voice a fighter can shout, the announcer lines the presenter plays by name and each stage's music resolve to a
// sound file of the pack.
@(test)
tk6_sounds_resolve :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	handle: ^db.Sqlite
	defer db.close_v2(handle)
	database := strings.clone_to_cstring(strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator), context.temp_allocator)
	if !testing.expect_value(t, db.open_v2(database, &handle, db.OPEN_READWRITE, nil), db.OK) do return
	// Armor King's _s_amk_dmg07 and dmg08 (711, 712) are in the game's voice table, not in his bank: silent in the game too.
	testing.expect_value(t, count(handle, "SELECT count(*) FROM voice WHERE voice IN (SELECT voice FROM costume_voice) AND number NOT IN (711, 712) AND number NOT IN (SELECT number FROM sound_name WHERE number IS NOT NULL)"), 0)
	testing.expect(t, count(handle, "SELECT count(*) FROM voice JOIN costume_voice USING (voice)") > 0, "no fighter has voices")
	for line in ([]string{"syvo_round01", "syvo_fnl_round", "syvo_fight", "syvo_ko", "syvo_timeup", "syvo_wko", "syvo_prfct", "syvo_great", "syvo_draw", "syvo_wins"}) {
		sql := strings.clone_to_cstring(strings.concatenate({"SELECT count(*) FROM sound_name WHERE bank GLOB 'shared/*' AND name = '", line, "'"}, context.temp_allocator), context.temp_allocator)
		testing.expectf(t, count(handle, sql) == 1, "no announcer line %s", line)
	}
	testing.expect(t, count(handle, "SELECT count(*) FROM stage JOIN music ON music.id = stage.music") > 0, "no stage has music")
	stmt: ^db.Stmt
	defer db.finalize(stmt)
	if !testing.expect_value(t, db.prepare_v2(handle, "SELECT file FROM sound UNION SELECT file FROM music", -1, &stmt, nil), db.OK) do return
	for db.step(stmt) == db.ROW {
		file := string(db.column_text(stmt, 0))
		testing.expectf(t, os.exists(strings.concatenate({pack_dir, "/", file}, context.temp_allocator)), "%s is missing", file)
	}
}

// The shared effects are named by the game's ids and read in the host's reader: the hit spark (id 0) and the rage
// stream (id 27, cmnrage01) are additive sprites with flipbook frames in the pack, the rage flames red and fading.
@(test)
tk6_shared_effects_load :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	for id in ([]string{"0", "27"}) {
		path := strings.concatenate({pack_dir, "/effects/common/", id, ".fx"}, context.temp_allocator)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if !testing.expectf(t, err == nil, "%s is missing", path) do continue
		effect, read := fx.read(data, context.temp_allocator)
		if !testing.expectf(t, read && len(effect.elements) > 0, "%s does not read", path) do continue
		sprite := effect.elements[0]
		testing.expect_value(t, sprite.kind, fx.Element_Kind.Sprite)
		testing.expect_value(t, sprite.blend, fx.Blend.Add)
		for frame in sprite.frames do testing.expectf(t, os.exists(strings.concatenate({pack_dir, "/", frame}, context.temp_allocator)), "%s is missing", frame)
		if id != "27" do continue
		start, end := sprite.color_curve[0].value, sprite.color_curve[len(sprite.color_curve) - 1].value
		testing.expect(t, start.r > start.g && start.r > start.b, "rage flames are not red")
		testing.expect(t, sprite.opacity_curve[len(sprite.opacity_curve) - 1].value < sprite.opacity_curve[0].value, "rage flames do not fade")
		testing.expect(t, end.r > end.g, "rage flames end not red")
	}
}

// Kazuya's default costume glows: ki charge trails off both hands (joints 10, 14) and rage trails on arms and legs, each
// a ribbon effect in the pack.
@(test)
tk6_glow_trails_import :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	handle: ^db.Sqlite
	defer db.close_v2(handle)
	database := strings.clone_to_cstring(strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator), context.temp_allocator)
	if !testing.expect_value(t, db.open_v2(database, &handle, db.OPEN_READWRITE, nil), db.OK) do return
	testing.expect_value(t, count(handle, "SELECT count(*) FROM item_glow_trail JOIN costume_item USING (item) WHERE character = 'kazuya' AND costume = '1' AND mode = 1 AND joint IN (10, 14)"), 2)
	testing.expect(t, count(handle, "SELECT count(*) FROM item_glow_trail JOIN costume_item USING (item) WHERE character = 'kazuya' AND costume = '1' AND mode IN (2, 4)") >= 8, "no rage trails")
	stmt: ^db.Stmt
	defer db.finalize(stmt)
	if !testing.expect_value(t, db.prepare_v2(handle, "SELECT effect FROM item_glow_trail", -1, &stmt, nil), db.OK) do return
	for db.step(stmt) == db.ROW {
		path := strings.concatenate({pack_dir, "/", string(db.column_text(stmt, 0))}, context.temp_allocator)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if !testing.expectf(t, err == nil, "%s is missing", path) do continue
		effect, read := fx.read(data, context.temp_allocator)
		testing.expectf(t, read && effect.elements[0].kind == .Ribbon, "%s is no ribbon", path)
	}
}

// Every character's own effect plays: about a thousand moves play row 0 of the costume's effect item (property 0x8019),
// and Kazuya's laser charge is his row 2.
@(test)
tk6_costume_effects_import :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	handle: ^db.Sqlite
	defer db.close_v2(handle)
	database := strings.clone_to_cstring(strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator), context.temp_allocator)
	if !testing.expect_value(t, db.open_v2(database, &handle, db.OPEN_READWRITE, nil), db.OK) do return
	without := count(handle, "SELECT count(*) FROM character WHERE id != 'mokujin' AND id NOT IN (SELECT character FROM item_effect JOIN costume_item USING (item) WHERE costume = '1' AND row = 0)")
	testing.expect_value(t, without, 0)
	testing.expect_value(t, count(handle, "SELECT count(*) FROM item_effect JOIN costume_item USING (item) WHERE character = 'kazuya' AND costume = '1' AND row = 2"), 1)
	stmt: ^db.Stmt
	defer db.finalize(stmt)
	if !testing.expect_value(t, db.prepare_v2(handle, "SELECT DISTINCT effect FROM item_effect", -1, &stmt, nil), db.OK) do return
	for db.step(stmt) == db.ROW {
		path := strings.concatenate({pack_dir, "/", string(db.column_text(stmt, 0))}, context.temp_allocator)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if !testing.expectf(t, err == nil, "%s is missing", path) do continue
		effect, read := fx.read(data, context.temp_allocator)
		testing.expectf(t, read && len(effect.elements) > 0, "%s does not read", path)
	}
}

// Every intro and win pose flies its own shot: its camera clip is in the pack, and clip k goes with the k-th pose, so
// nearly every shot lasts as long as its pose (a few poses hold past their shot).
@(test)
tk6_pose_cameras_resolve :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	handle: ^db.Sqlite
	defer db.close_v2(handle)
	database := strings.clone_to_cstring(strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator), context.temp_allocator)
	if !testing.expect_value(t, db.open_v2(database, &handle, db.OPEN_READWRITE, nil), db.OK) do return
	SHOTS :: "FROM move_camera JOIN anim AS shot ON shot.character = move_camera.tracks AND shot.idx = move_camera.track "
	POSES :: "JOIN move ON move.key = move_camera.move JOIN anim AS pose ON pose.character = move.anim_owner AND pose.idx = move.anim_idx"
	poses := count(handle, "SELECT count(*) FROM move_camera")
	testing.expect(t, poses > 400, "too few intro and win poses")
	testing.expect_value(t, count(handle, "SELECT count(*) " + SHOTS), poses)
	same_length := count(handle, "SELECT count(*) " + SHOTS + POSES + " WHERE abs(pose.frames - shot.frames) <= 5")
	testing.expectf(t, same_length * 10 >= poses * 8, "%d of %d shots as long as their pose", same_length, poses)
	stmt: ^db.Stmt
	defer db.finalize(stmt)
	if !testing.expect_value(t, db.prepare_v2(handle, "SELECT shot.file " + SHOTS, -1, &stmt, nil), db.OK) do return
	for db.step(stmt) == db.ROW {
		file := string(db.column_text(stmt, 0))
		testing.expectf(t, os.exists(strings.concatenate({pack_dir, "/", file}, context.temp_allocator)), "%s is missing", file)
	}
}

// Throws draw their camera shot from a list of their own character's, and every list holds a shot for either screen side.
@(test)
tk6_throw_shots_resolve :: proc(t: ^testing.T) {
	pack_dir, imported := tk6_pack(t)
	if !imported do return
	handle: ^db.Sqlite
	defer db.close_v2(handle)
	database := strings.clone_to_cstring(strings.concatenate({pack_dir, "/tk6.db"}, context.temp_allocator), context.temp_allocator)
	if !testing.expect_value(t, db.open_v2(database, &handle, db.OPEN_READWRITE, nil), db.OK) do return
	throws := count(handle, "SELECT count(*) FROM move_throw_shot")
	testing.expect(t, throws > 500, "too few moves draw a throw shot")
	SIDES_DRAWN :: "SELECT count(*) FROM move_throw_shot JOIN move ON move.key = move_throw_shot.move WHERE " +
		"(SELECT count(DISTINCT thrower_right) FROM throw_shot WHERE throw_shot.character = move.character AND throw_shot.list = move_throw_shot.list) = 2"
	testing.expect_value(t, count(handle, SIDES_DRAWN), throws)
	testing.expect(t, count(handle, "SELECT count(*) FROM throw_shot WHERE NOT keeps_fight_camera") > 10000, "too few throw shots")
	testing.expect(t, count(handle, "SELECT count(*) FROM hit_zoom WHERE category = 3") == 1, "no hit zoom for category 3")
}

// The first column of the first row; -1 when the query fails.
@(private = "file")
count :: proc(handle: ^db.Sqlite, sql: cstring) -> i64 {
	stmt: ^db.Stmt
	defer db.finalize(stmt)
	if db.prepare_v2(handle, sql, -1, &stmt, nil) != db.OK || db.step(stmt) != db.ROW do return -1
	return db.column_int64(stmt, 0)
}
