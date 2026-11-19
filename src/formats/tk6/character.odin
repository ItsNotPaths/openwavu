// Where a character's files sit, and what his default costumes wear. tk6decomp docs/data.md "Character files",
// "Customize items".
package tk6_formats

import "core:slice"

Character :: struct {
	id, name: string,
	motbin:   string,  // the move set's header name
	number:   int,     // file number: picks the body and part files
	chara:    int,     // P+0x54, what "own character is" compares (FUN_0023ade0 table, row word 3); Mokujin 0: each round gives him another's
	model:    int,     // P+0x58, what "own model id is" compares (row word 0)
}

// The playable roster, in character number order. Panda's move set is "[1]", NANCY-MI847J's "[Bonus]"; each "[NAME]1"
// after a move set has more moves [guess: the scenario campaign copy].
CHARACTERS :: [?]Character{
	{"paul", "Paul Phoenix", "[Paul]", 0, 0, 0}, {"law", "Marshall Law", "[LAW]", 1, 1, 1}, {"lei", "Lei Wulong", "[Lei_Wulong]", 2, 2, 2},
	{"king", "King", "[KING]", 3, 3, 3}, {"yoshimitsu", "Yoshimitsu", "[YOSHIMITSU]", 4, 4, 4}, {"nina", "Nina Williams", "[NINA]", 5, 5, 5},
	{"hwoarang", "Hwoarang", "[HWOARANG]", 6, 6, 6}, {"xiaoyu", "Ling Xiaoyu", "[Lin_Xiaoyu]", 7, 7, 7},
	{"christie", "Christie Monteiro", "[CHRISTIE]", 8, 8, 8}, {"jin", "Jin Kazama", "[JIN]", 9, 9, 9}, {"julia", "Julia Chang", "[JULIA]", 10, 10, 10},
	{"kuma", "Kuma", "[Kuma]", 11, 11, 11}, {"panda", "Panda", "[1]", 12, 32, 11}, {"bryan", "Bryan Fury", "[Bryan]", 13, 12, 12},
	{"heihachi", "Heihachi Mishima", "[HEIHACHI]", 14, 13, 13}, {"kazuya", "Kazuya Mishima", "[KAZUYA]", 15, 14, 14},
	{"lee", "Lee Chaolan", "[LEE]", 16, 15, 15}, {"steve", "Steve Fox", "[Steve_Fox]", 17, 16, 16}, {"marduk", "Craig Marduk", "[MARDUK]", 18, 17, 17},
	{"mokujin", "Mokujin", "Mokujin", 19, 0, 18}, {"eddy", "Eddy Gordo", "[EDDY]", 20, 33, 33}, {"jack6", "Jack-6", "[Jack]", 21, 18, 19},
	{"roger", "Roger Jr.", "[ROGER]", 22, 19, 20}, {"anna", "Anna Williams", "[ANNA]", 23, 20, 21}, {"wang", "Wang Jinrei", "[Wang]", 24, 21, 22},
	{"ganryu", "Ganryu", "[GANRYU]", 25, 22, 23}, {"asuka", "Asuka Kazama", "[Asuka]", 26, 23, 24}, {"bruce", "Bruce Irvin", "[BRUCE]", 27, 24, 25},
	{"baek", "Baek Doo San", "[BAEK_DOO_SAN]", 28, 25, 26}, {"devil_jin", "Devil Jin", "[DEVIL_JIN]", 29, 26, 27}, {"raven", "Raven", "[RAVEN]", 30, 27, 28},
	{"feng", "Feng Wei", "[FENG]", 31, 28, 29}, {"armor_king", "Armor King", "[ARMOR_KING]", 32, 29, 30}, {"lili", "Lili", "[EMILIE]", 33, 30, 31},
	{"dragunov", "Sergei Dragunov", "[Dragunov]", 34, 31, 32}, {"bob", "Bob", "[BOB_SATSUMA]", 35, 34, 34}, {"zafina", "Zafina", "[ZAFINA]", 36, 35, 35},
	{"miguel", "Miguel Caballero Rojo", "[Miguel]", 37, 36, 36}, {"leo", "Leo", "[Eleonor]", 38, 37, 37}, {"azazel", "Azazel", "[AZAZEL]", 39, 38, 38},
	{"lars", "Lars Alexandersson", "[Lars]", 40, 40, 40}, {"alisa", "Alisa Bosconovitch", "[Alisa]", 41, 41, 41},
	{"nancy", "NANCY-MI847J", "[Bonus]", 42, 39, 39},
}

// Mokujin's file number. His own move set (54 moves) only lends the hand and face banks: each round he plays the move set of
// a character the game draws (FUN_00346168: one draw a round from the list at 0x7d2c4c, every character but Panda 32,
// Azazel 38 and NANCY 39), so the db leaves his game_index empty and the module draws.
MOKUJIN :: 19

COMMON_ANIMS :: 147277  // the shared MOTA bank (0x8000 anim ids)
BODY_FIRST :: 491       // body model of character n: BODY_FIRST + BODY_FILES * n
BODY_FILES :: 34
PART_FIRST :: 12509     // part slot s of character n: PART_FIRST + PART_FILES * n + PART_SLOT_FILES * s (+ 1..12 colours)
PART_FILES :: 2993
PART_SLOT_FILES :: 13
COLOUR_CHANNELS :: 3    // a part's colour files: COLOUR_FILES per channel, COLOUR_SETS NTP3 sets in each, one per colour
COLOUR_FILES :: 4
COLOUR_SETS :: 5
NO_COLOUR :: 0x0c       // a shop record's channel it leaves alone
ITEM_FILE :: 2990       // in the part files: item definitions (section 0) and the shop table (section 1)
BODY_MESHES :: 0xffffffff  // an item record that names the body model's meshes
PLAYER_ONE :: 0         // default costumes: 0 = 1P, 1 = 2P, 2 and 3 extra outfits

body_file :: proc(character: Character) -> int {return BODY_FIRST + BODY_FILES * character.number}

part_file :: proc(character: Character, slot: int) -> int {
	return PART_FIRST + PART_FILES * character.number + PART_SLOT_FILES * slot
}

// The file after a part's model file and the section that hold colour `colour` of a channel.
colour_set :: proc(channel, colour: int) -> (file_after_part, section: int) {
	return 1 + COLOUR_FILES * channel + colour / COLOUR_SETS, colour % COLOUR_SETS
}

// The anim container of a move set: the k-th little endian container of the motion archive goes with its k-th move set
// [proven by data for Kazuya: his anim ids fill the container's bank exactly].
anim_container :: proc(game: Game_Files, motbin_index: int) -> (index: int, ok: bool) {
	ANIM_CONTAINER_HEAD :: "\x07\x00\x00\x00\x40\x00\x00\x00"
	archive := archive_named(game, MOTBIN_ARCHIVE) or_return
	motbins, containers: [dynamic]int
	motbins.allocator, containers.allocator = context.temp_allocator, context.temp_allocator
	for file in archive.first ..< archive.end {
		head, read := read_file(game, file, HEADER_SIZE, context.temp_allocator)
		if !read do continue
		if is_motbin(head) do append(&motbins, file)
		if string(head[:min(8, len(head))]) == ANIM_CONTAINER_HEAD do append(&containers, file)
	}
	ordinal := slice.linear_search(motbins[:], motbin_index) or_return
	if ordinal >= len(containers) do return
	return containers[ordinal], true
}

// A part the costume adds to the body model, and the body meshes it covers.
Costume_Part :: struct {
	slot:          int,
	hidden_meshes: []int,
}

// A glow trail of a worn item (tk6decomp data.md "Glow trails"): the last ribbon points of a point on a bone.
Glow_Trail :: struct {
	part:        int,     // the item's part slot: its file's section 8 holds the texture
	bone:        int,     // BONE record
	offset:      [3]f32,  // mm from the bone
	size:        f32,     // mm: ribbon width, head glow side
	points:      int,     // ribbon points, one a frame
	blend:       int,
	alpha:       f32,
	color:       [3]f32,
	texture:     int,     // section 8 entry
	mode:        int,
}

// A row of a worn effect item (FUN_000ce678, kind 0x19000): move properties and heavy hits play the item's rows by
// number (FUN_000e46d0, mode 0 at the point given).
Effect_Row :: struct {
	part:  int,  // the item's part slot: its file's sections 11, 12 hold the effect library
	row:   int,
	bone:  int,  // BONE record
	scene: int,  // in the part's library
}

// The parts a default costume (PLAYER_ONE, ...) wears on the body model, the body's texture set and the colours.
Costume :: struct {
	parts:            []Costume_Part,
	glow_trails:      []Glow_Trail,
	effect_rows:      []Effect_Row,
	body_texture_set: int,  // MODEL_TEXTURE_SETS set; SCALP_HAIR_SET when a part wants hair painted on the scalp
	colours:          [COLOUR_CHANNELS]int,  // one palette for every part (Kazuya 1P: red gloves and footwraps)
}

// The colours: every channel any free shop record of the costume sets (no two disagree over the roster). A character
// with no shop table keeps colour 0.
// (hole tk6-body-texture-sets :tags (tk6 importer look) :sev polish) only sets 0 and 1 are picked; Jin (8 sets) and Lei (4) pair them with something unread, and Xiaoyu's hair has no scalp flag though her set 1 paints hair.
read_costume :: proc(game: Game_Files, character: Character, costume: int, allocator := context.allocator) -> (out: Costume, ok: bool) {
	file := read_item_file(game, character, context.temp_allocator) or_return
	list := make([dynamic]Costume_Part, allocator)
	trails := make([dynamic]Glow_Trail, allocator)
	rows := make([dynamic]Effect_Row, allocator)
	for item in file.items {
		if item.costumes & (1 << uint(costume)) == 0 || len(item.parts) == 0 || item.parts[0].file_slot == NO_FILE_SLOT do continue
		first := item.parts[0]
		wear(&list, first.file_slot, item.hidden_meshes, allocator)
		for trail in item.glow_trails {
			worn := trail
			worn.part = first.file_slot
			append(&trails, worn)
		}
		for row in item.effect_rows {
			worn := row
			worn.part = first.file_slot
			append(&rows, worn)
		}
		if first.scalp_hair do out.body_texture_set = SCALP_HAIR_SET
	}
	out.parts = list[:]
	out.glow_trails = trails[:]
	out.effect_rows = rows[:]
	for record in file.shop {
		if record.price != 0 || record.costume != costume do continue
		for colour, channel in record.colours do if colour != NO_COLOUR do out.colours[channel] = int(colour)
	}
	return out, true
}

// Adds a part, or its hidden meshes to the part when another definition of the costume wears the same slot.
@(private = "file")
wear :: proc(list: ^[dynamic]Costume_Part, slot: int, hidden_meshes: []int, allocator := context.allocator) {
	for &part in list do if part.slot == slot {
		part.hidden_meshes = slice.concatenate([][]int{part.hidden_meshes, hidden_meshes}, allocator)
		return
	}
	append(list, Costume_Part{slot, slice.clone(hidden_meshes, allocator)})
}
