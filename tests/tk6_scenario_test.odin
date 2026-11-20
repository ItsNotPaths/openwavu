// Scripted inputs through the TK6 gameplay module, natively (tests/ref/tk6_scenario.c): Kazuya against Kazuya, the
// first side on the left. Needs ../tk6decomp/game; skips without it.
package tests

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

TK6_SCENARIO_TOOL :: "build/tk6_scenario"

// Script pads are OW_PAD_* words in hex: 8 forward (right, from the left side), 2 down, a down-forward, 10 button 1,
// 20 button 2.

// kazuya/move/592: the electric, the crouch-dash start's df+2 (tk6_convert_test finds it from the f, n, d, df+2 chain).
KAZUYA_ELECTRIC :: 592

// One state, place or trace line of the scenario tool.
Scenario_Frame :: struct {
	frame, level: int,
	sides:        [2]Scenario_Side,
}

Scenario_Side :: struct {
	move, bounds, health:       int,
	air_window:                 bool,
	x, z, height, body, facing: f32,  // height: the fighter's y; body: the body's (bone 0) y
}

// The frames of each "mark" block in turn; block 0 is the frames before the first mark.
Scenario_Run :: [dynamic][dynamic]Scenario_Frame

// A tool line, read by its names.
@(private = "file")
scenario_values :: proc(line: string) -> (frame: Scenario_Frame) {
	side := 0
	for field in strings.fields(line, context.temp_allocator) {
		name, _, text := strings.partition(field, "=")
		value, _ := strconv.parse_f32(text)
		switch name {
		case "frame": frame.frame = int(value)
		case "level": frame.level = int(value)
		case "side": side = int(value) - 1
		case "move": frame.sides[side].move = int(value)
		case "bounds": frame.sides[side].bounds = int(value)
		case "health": frame.sides[side].health = int(value)
		case "air_window": frame.sides[side].air_window = value != 0
		case "x": frame.sides[side].x = value
		case "z": frame.sides[side].z = value
		case "y": frame.sides[side].height = value
		case "body": frame.sides[side].body = value
		case "facing": frame.sides[side].facing = value
		}
	}
	return
}

@(private = "file")
build_scenario_tool :: proc() -> bool {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, "cc", "-std=c23", "-O1", "-fwrapv", "-ffp-contract=off", "-Wno-attributes", "-Imodules/tk6", "-Isdk/include",
		"-Ivendor/sqlite", "-Ivendor/jsmn", "-o", TK6_SCENARIO_TOOL, "tests/ref/tk6_scenario.c", "modules/tk6/load.c",
		"modules/tk6/pack_file.c", "modules/tk6/view.c")
	for folder in ([]string{"modules/tk6/sim", "modules/tk6/gameplay"}) {
		entries, err := os.read_all_directory_by_path(folder, context.temp_allocator)
		if err != nil do return false
		for entry in entries do if strings.has_suffix(entry.name, ".c") do append(&command, entry.fullpath)
	}
	append(&command, "vendor/sqlite/libsqlite3.a", "-lpthread", "-lm")
	state, _, _, err := os.process_exec({command = command[:]}, context.temp_allocator)
	return err == nil && state.exit_code == 0
}

@(private = "file")
// first: side 1's character, with shop items as the tool reads them (lei/4=36). sql: run on a copy of the pack db first.
run_tool :: proc(t: ^testing.T, pack, stage, script: string, first := "kazuya", sql := "") -> (stdout: []byte, ok: bool) {
	script_path :: "build/tk6_scenario.txt"
	if !testing.expect(t, os.write_entire_file(script_path, transmute([]byte)script) == nil, "script not written") do return
	command := []string{TK6_SCENARIO_TOOL, pack, first, "kazuya", stage, script_path, sql}
	state, out, _, err := os.process_exec({command = sql == "" ? command[:6] : command}, context.temp_allocator)
	if !testing.expectf(t, err == nil && state.exit_code == 0, "the scenario tool failed on %s (%v)", stage, state.exit_code) do return
	return out, true
}

// Runs a script and reads its state lines, split at its marks.
@(private = "file")
run_scenario :: proc(t: ^testing.T, script: string, stage := "stage_00", first := "kazuya", sql := "") -> (run: Scenario_Run, ok: bool) {
	pack, imported := tk6_pack(t)
	if !imported do return
	if !testing.expect(t, build_scenario_tool(), "tests/ref/tk6_scenario.c did not build") do return
	stdout := run_tool(t, pack, stage, script, first, sql) or_return
	run.allocator = context.temp_allocator
	append(&run, make([dynamic]Scenario_Frame, context.temp_allocator))
	for line in strings.split_lines(string(stdout), context.temp_allocator) {
		if strings.has_prefix(line, "mark") do append(&run, make([dynamic]Scenario_Frame, context.temp_allocator))
		if strings.has_prefix(line, "state ") do append(&run[len(run) - 1], scenario_values(line))
	}
	return run, true
}

// Walk in, stop, then the electric frame-perfect: f, n, d, df+2 on four frames in a row. The defender walks forward,
// so it does not guard.
@(private = "file")
ELECTRIC_SCRIPT :: "fight\nstep 20 8 8\nstep 5 0 8\nstep 1 8 8\nstep 1 0 8\nstep 1 2 8\nstep 1 2a 8\n"

@(test)
tk6_electric_comes_out :: proc(t: ^testing.T) {
	run, ran := run_scenario(t, ELECTRIC_SCRIPT + "step 40 0 8\n")
	if !ran do return
	electric, launched := false, false
	for frame in run[0] {
		electric ||= frame.sides[0].move == KAZUYA_ELECTRIC
		launched ||= electric && frame.sides[1].air_window && frame.sides[1].health < run[0][0].sides[1].health
	}
	testing.expect(t, electric, "f, n, d, df+2 on four frames did not give the electric")
	testing.expect(t, launched, "the electric did not hit and launch")
}

// Lei in a Police Cat suit (upper body inner, category 4, shop item 36) plays dead with b+3+4 and shoots with 2+3 while
// falling (later he lies facing away): the item projectile hits Kazuya, who walks forward so he does not guard. Without
// the suit 2+3 does not shoot.
@(test)
tk6_lei_gun_hits :: proc(t: ^testing.T) {
	LEI_GUN :: 317
	SHOOT :: "fight\nstep 1 c4 0\nstep 3 0 0\nstep 1 60 8\nstep 120 0 8\n"
	for suited in ([]bool{true, false}) {
		run, ran := run_scenario(t, SHOOT, first = suited ? "lei/4=36" : "lei")
		if !ran do return
		frames := run[0]
		fired := false
		for frame in frames do fired ||= frame.sides[0].move == LEI_GUN
		hit := frames[len(frames) - 1].sides[1].health < frames[0].sides[1].health
		if suited {
			testing.expect(t, fired, "b+3+4, 2+3 in a Police Cat suit did not fire the gun")
			testing.expect(t, hit, "the gun's shot did not hit")
		} else {
			testing.expect(t, !fired, "the gun fired without the suit")
		}
	}
}

// A reaction's juggle lift (pack data) sets how high its hit sends a fighter who is already in the air: after the
// electric launches, d/f+1 (kazuya/move/596) juggles the defender much higher with a lift of 200 than with the lift its
// damage gives, and the defender still lands.
@(test)
tk6_juggle_lift_sets_the_flight :: proc(t: ^testing.T) {
	JUGGLE :: ELECTRIC_SCRIPT + "step 14 0 8\nstep 20 8 0\nstep 4 0 0\nstep 1 1a 0\nstep 160 0 0\n"
	LIFT :: "UPDATE reaction SET juggle_lift = 200 WHERE key IN (SELECT reaction FROM hit_condition WHERE list = 'kazuya/move/596')"
	peaks: [2]f32
	for sql, index in ([]string{"", LIFT}) {
		run, ran := run_scenario(t, JUGGLE, sql = sql)
		if !ran do return
		frames := run[0]
		for frame in frames do peaks[index] = max(peaks[index], frame.sides[1].height)
		testing.expectf(t, math.abs(frames[len(frames) - 1].sides[1].height) < 1, "the defender did not land (sql %q)", sql)
	}
	if !testing.expect(t, peaks[0] > 0, "d/f+1 did not juggle after the electric") do return
	testing.expectf(t, peaks[1] > 1.5 * peaks[0], "a juggle lift of 200 peaked at %v, the damage's lift at %v", peaks[1], peaks[0])
}

// d/f+1 alone hits without juggling; d/f+1,2 bounds on hit two.
@(test)
tk6_bound_on_hit_two :: proc(t: ^testing.T) {
	jab := "fight\nstep 20 8 8\nstep 5 0 8\nstep 1 1a 8\nstep 80 0 8\n"
	run, ran := run_scenario(t, jab)
	if !ran do return
	frames := run[0]
	testing.expect(t, frames[len(frames) - 1].sides[1].health < frames[0].sides[1].health, "d/f+1 did not hit")
	for frame in frames do if !testing.expect(t, !frame.sides[1].air_window && frame.sides[1].bounds == 0, "d/f+1 alone juggled or bounded") do break

	run, ran = run_scenario(t, "fight\nstep 20 8 8\nstep 5 0 8\nstep 1 1a 8\nstep 8 0 8\nstep 1 20 8\nstep 80 0 8\n")
	if !ran do return
	bounded := false
	for frame in run[0] do bounded ||= frame.sides[1].bounds == 1
	testing.expect(t, bounded, "d/f+1,2 did not bound")
}

// Stage 03 starts 7000 above a lower level, and its start line is a floor break area: d/f+1,2 bounds the defender there,
// which breaks the floor. Both fighters fall to the lower level and land on it.
@(test)
tk6_bound_breaks_the_floor :: proc(t: ^testing.T) {
	LOWER_FLOOR :: -7000
	run, ran := run_scenario(t, "fight\nstep 20 8 8\nstep 5 0 8\nstep 1 1a 8\nstep 8 0 8\nstep 1 20 8\nstep 80 0 8\nstep 160 0 0\n", "stage_03")
	if !ran do return
	frames := run[0]
	if !testing.expect(t, frames[0].level == 0 && frames[0].sides[0].height == 0, "the fight did not start on the upper floor") do return
	broke_at := -1
	for frame, index in frames do if broke_at < 0 && frame.level == 1 do broke_at = index
	if !testing.expect(t, broke_at >= 0, "the bound did not break the floor") do return
	last := frames[len(frames) - 1]
	for side in 0 ..< 2 do testing.expectf(t, math.abs(last.sides[side].height - LOWER_FLOOR) < 1, "side %d stands at %v, not on the lower floor", side + 1, last.sides[side].height)
	for frame in frames[broke_at:] do if !testing.expect(t, frame.level == 1, "the floor level went back up") do break
}

// After a floor break the fighters' bodies stay with them through the landing, the get-up and the next round, which
// starts on the lower level (stage 03: a bound break; stage 19: the drop a wall break forces).
@(test)
tk6_bodies_stay_with_the_fighters_after_a_floor_break :: proc(t: ^testing.T) {
	LOWER_FLOOR :: -7000
	BODY_REACH :: 2500  // the body (bone 0) is at most this far from the fighter's height
	pack, imported := tk6_pack(t)
	if !imported do return
	if !testing.expect(t, build_scenario_tool(), "tests/ref/tk6_scenario.c did not build") do return
	for stage in ([]string{"stage_03", "stage_19"}) {
		stdout, ran := run_tool(t, pack, stage, "fight\nstep 5 0 0\nfloorbreak\ntrace 300\nko\ntrace 600\n")
		if !ran do continue
		last: Scenario_Frame
		for line in strings.split_lines(string(stdout), context.temp_allocator) {
			if !strings.has_prefix(line, "trace ") do continue
			trace := scenario_values(line)
			if !testing.expectf(t, trace.level == 1, "%s frame %d: the floor level went back up", stage, trace.frame) do break
			for side in 0 ..< 2 {
				near := math.abs(trace.sides[side].body - trace.sides[side].height) < BODY_REACH
				if !testing.expectf(t, near, "%s frame %d: side %d body at %v, fighter at %v", stage, trace.frame, side + 1, trace.sides[side].body, trace.sides[side].height) do return
			}
			last = trace
		}
		for side in 0 ..< 2 do testing.expectf(t, last.sides[side].height == LOWER_FLOOR, "%s: side %d ends at %v, not on the lower floor", stage, side + 1, last.sides[side].height)
	}
}

// No floor or wall break happens once a fighter is knocked out.
@(test)
tk6_no_floor_break_after_a_ko :: proc(t: ^testing.T) {
	pack, imported := tk6_pack(t)
	if !imported do return
	if !testing.expect(t, build_scenario_tool(), "tests/ref/tk6_scenario.c did not build") do return
	stdout, ran := run_tool(t, pack, "stage_03", "fight\nstep 5 0 0\nko\nstep 2 0 0\nfloorbreak\ntrace 40\n")
	if !ran do return
	for line in strings.split_lines(string(stdout), context.temp_allocator) {
		if !strings.has_prefix(line, "trace ") do continue
		trace := scenario_values(line)
		if !testing.expectf(t, trace.level == 0, "frame %d: the floor broke after the KO", trace.frame) do return
	}
}

// A combo takes one bound: after the electric launches and d/f+1,2 bounds, more d/f+1,2 at any timing do not bound again.
@(test)
tk6_one_bound_per_combo :: proc(t: ^testing.T) {
	script := strings.builder_make(context.temp_allocator)
	strings.write_string(&script, ELECTRIC_SCRIPT + "step 14 0 8\nstep 20 8 0\nstep 4 0 0\nstep 1 1a 0\nstep 8 0 0\nstep 1 20 0\nsave\n")
	for wait := 0; wait <= 32; wait += 4 {
		fmt.sbprintf(&script, "load\nmark\nstep %d 0 0\nstep 4 8 0\nstep 1 1a 0\nstep 8 0 0\nstep 1 20 0\nstep 60 0 0\n", wait)
	}
	run, ran := run_scenario(t, strings.to_string(script))
	if !ran do return
	bounded := false
	for frame in run[0] do bounded ||= frame.sides[1].bounds == 1
	if !testing.expect(t, bounded, "the electric, then d/f+1,2, did not bound") do return
	for block in run[1:] do for frame in block do if !testing.expectf(t, frame.sides[1].bounds <= 1, "bounds %d in one combo", frame.sides[1].bounds) do return
}

// The fight starts on the stage's start line: centred on the posf centre, turned by its turn, 2000 apart (stage 12:
// 5000, side 1 on the right), each fighter facing the other.
@(test)
tk6_fighters_start_on_the_stage_line :: proc(t: ^testing.T) {
	Start_Line :: struct {
		stage:       string,
		centre, gap: [2]f32,  // x, z; gap: side 2's place minus side 1's
	}
	TURN_03 :: -80.0 * math.PI / 180
	lines := []Start_Line{
		{"stage_00", {0, 0}, {2000, 0}},
		{"stage_03", {0, 0}, {2000 * math.cos(f32(TURN_03)), -2000 * math.sin(f32(TURN_03))}},
		{"stage_09", {-2000, 0}, {2000 * math.cos(f32(4.764749)), -2000 * math.sin(f32(4.764749))}},
		{"stage_12", {0, 0}, {-5000, 0}},
	}
	pack, imported := tk6_pack(t)
	if !imported do return
	if !testing.expect(t, build_scenario_tool(), "tests/ref/tk6_scenario.c did not build") do return
	for line in lines {
		stdout, ran := run_tool(t, pack, line.stage, "fight\nplace\n")
		if !ran do continue
		found: Maybe(Scenario_Frame)
		for text in strings.split_lines(string(stdout), context.temp_allocator) do if strings.has_prefix(text, "place ") do found = scenario_values(text)
		place, placed := found.?
		if !testing.expectf(t, placed, "%s: no place line", line.stage) do continue
		spot := [2][2]f32{{place.sides[0].x, place.sides[0].z}, {place.sides[1].x, place.sides[1].z}}
		facing := [2]f32{place.sides[0].facing, place.sides[1].facing}
		centre, gap := (spot[0] + spot[1]) / 2, spot[1] - spot[0]
		testing.expectf(t, math.abs(centre.x - line.centre.x) < 20 && math.abs(centre.y - line.centre.y) < 20, "%s: centred on %v", line.stage, centre)
		testing.expectf(t, math.abs(gap.x - line.gap.x) < 20 && math.abs(gap.y - line.gap.y) < 20, "%s: gap %v, want %v", line.stage, gap, line.gap)
		for side in 0 ..< 2 {
			toward := (side == 0 ? gap : -gap) / math.sqrt(gap.x * gap.x + gap.y * gap.y)
			angle := facing[side] * 2 * math.PI / 65536
			testing.expectf(t, toward.x * math.sin(angle) + toward.y * math.cos(angle) > 0.99, "%s: side %d does not face the other", line.stage, side + 1)
		}
	}
}
