// The item file of a character (part file ITEM_FILE): item definitions with their parts and slot rules, the shop links,
// and the shop table. tk6decomp docs/worn_parts.md, data.md "Customize items".
package tk6_formats

import "core:strings"
import tk5 "../tk5"

ITEM_CATEGORIES :: 23
ITEM_SLOTS :: 72
NO_FILE_SLOT :: -1
CHICK_KIND :: 0x22  // counts as kind 0 when the definition says so (Bruce's black Mohawk)
PALETTE_COLOUR :: -1
// Definition +0x54: 0 = the parts take the costume palette (default costume items); else they take +0x56..+0x58, one
// colour per channel, 0xff = colour 0 (Fingerless Gloves White ff, Blue 03, Yellow 04).
// (hole tk6-item-colour-mode :tags (tk6 importer look) :sev polish) colour mode 2 (372 definitions) is taken as mode 1; what it changes is not traced.
COLOUR_MODE :: 0x54
ITEM_COLOURS :: 0x56

// One part of an item: a model file put in one of the fighter's slots, with the kind moves ask about.
Item_Part :: struct {
	file_slot:  int,   // part slot of the character's part files, NO_FILE_SLOT for none
	slot:       int,   // 0 ..< ITEM_SLOTS
	kind:       int,
	scalp_hair: bool,  // the body wants hair painted on the scalp
}

// A slot rule names a part of another item by its family and slot. Remove rules hold that part back; add rules put it
// back. Rules with another first value only mark slots (FUN_0012a160 dry run).
Item_Rule :: struct {
	family: u32,
	slot:   int,
}

Item :: struct {
	name:          string,
	key:           u32,   // what the shop links name
	family:        u32,   // shared by the colour variants; slot rules name it
	category:      int,   // 0 ..< ITEM_CATEGORIES
	costumes:      u32,   // default costume bits (COSTUME_BITS)
	hair_group:    int,   // a Hair Back piece must match the Hair Base piece
	empties_slots: bool,  // emblem items: their slots stay empty
	colours:       [COLOUR_CHANNELS]int,  // the item's own texture set per colour channel; PALETTE_COLOUR: the costume's
	parts:         []Item_Part,
	removes, adds: []Item_Rule,
	hidden_meshes: []int, // body meshes the item covers
	glow_trails:   []Glow_Trail,
	effect_rows:   []Effect_Row,
}

// The default costume a costume number wears by (FUN_001317cc): 1P, 2P, two extra outfits, the scenario costume.
COSTUME_BITS :: [?]u32{1, 2, 4, 8, 0x10000}

// A shop record: an item in some colours. The colour variants of an item share its item number, what a save (and a
// loadout) picks by.
Shop_Item :: struct {
	item_number: int,
	name:    string,
	key:     u32,  // the linked item's key, 0 for none
	price:   u32,
	costume: int,  // 0 = 1P, 1 = 2P, 2 = neither
	colours: [COLOUR_CHANNELS]u8,
}

Item_File :: struct {
	items: []Item,
	shop:  []Shop_Item,
}

read_item_file :: proc(game: Game_Files, character: Character, allocator := context.allocator) -> (out: Item_File, ok: bool) {
	data := read_file(game, PART_FIRST + PART_FILES * character.number + ITEM_FILE, allocator = context.temp_allocator) or_return
	files := sections(data, context.temp_allocator) or_return
	if len(files) < 2 do return
	links: map[u32]u32  // shop item -> item key
	links.allocator = context.temp_allocator
	out.items, links = read_items(files[0], allocator) or_return
	out.shop = read_shop(files[1], links, allocator) or_return
	return out, true
}

DEFINITION_TAG :: "IM03"
SHOP_LINK_TAG :: "IB03"
DEFINITION_HEADER :: 0x64
SHOP_LINK_SIZE :: 0x18
PART_RECORD_SIZE :: 0x10
NAME_BYTES :: 0x34

@(private = "file")
read_items :: proc(table: []byte, allocator := context.allocator) -> (items: []Item, links: map[u32]u32, ok: bool) {
	if len(table) < 4 do return
	count := int(tk5.be_u32(table, 0))
	if 4 + 8 * count > len(table) do return
	list := make([dynamic]Item, allocator)
	links = make(map[u32]u32, context.temp_allocator)
	for index in 0 ..< count {
		offset, size := int(tk5.be_u32(table, 4 + 8 * index)), int(tk5.be_u32(table, 8 + 8 * index))
		if offset + size > len(table) do return
		record := table[offset:][:size]
		if size < SHOP_LINK_SIZE do continue
		switch string(record[:4]) {
		case DEFINITION_TAG:
			if size < DEFINITION_HEADER do return
			append(&list, read_item(record, allocator) or_return)
		case SHOP_LINK_TAG: links[tk5.be_u32(record, 0x08) & 0xffff] = tk5.be_u32(record, 0x14)
		}
	}
	return list[:], links, true
}

@(private = "file")
read_item :: proc(record: []byte, allocator := context.allocator) -> (item: Item, ok: bool) {
	name_end := 4
	for name_end < 4 + NAME_BYTES && record[name_end] != 0 do name_end += 1
	item.name = strings.clone(string(record[4:name_end]), allocator)
	item.key, item.family = tk5.be_u32(record, 0x38), tk5.be_u32(record, 0x3c)
	item.category, item.costumes = int(record[0x40]), tk5.be_u32(record, 0x50)
	item.hair_group, item.empties_slots = int(record[0x59]), record[0x49] != 0
	for &colour, channel in item.colours {
		own := record[ITEM_COLOURS + channel]
		colour = record[COLOUR_MODE] == 0 ? PALETTE_COLOUR : own == 0xff ? 0 : int(own)
	}
	chick_is_plain := record[0x4b] == 1
	at := DEFINITION_HEADER
	if at + PART_RECORD_SIZE * int(record[0x41]) > len(record) do return
	item.parts = make([]Item_Part, record[0x41], allocator)
	for &part in item.parts {
		kind := int(record[at + 9])
		if kind == CHICK_KIND && chick_is_plain do kind = 0
		part = {int(tk5.be_i32(record, at + 4)), int(record[at + 8]), kind, tk5.be_u32(record, at + 0xc) == 1}
		at += PART_RECORD_SIZE
	}
	hidden := make([dynamic]int, allocator)
	item.removes, at = read_rules(record, at, int(record[0x42]), &hidden, allocator) or_return
	item.adds, at = read_rules(record, at, int(record[0x43]), &hidden, allocator) or_return
	item.hidden_meshes = hidden[:]
	item.glow_trails = read_glow_trails(record, allocator)
	item.effect_rows = read_effect_rows(record, allocator)
	return item, true
}

// Rule entry: u32 target, u32 count, u8 slot, 3 bytes, u32 value[count]; 0x10 bytes when count is 0. Target BODY_MESHES
// lists body meshes the item covers; any other target is a family, and only value[0] = -1 (or none) moves a part.
@(private = "file")
read_rules :: proc(record: []byte, at: int, count: int, hidden: ^[dynamic]int, allocator := context.allocator) -> (rules: []Item_Rule, end: int, ok: bool) {
	list := make([dynamic]Item_Rule, allocator)
	end = at
	for _ in 0 ..< count {
		if end + 0x10 > len(record) do return
		target, values := tk5.be_u32(record, end), int(tk5.be_u32(record, end + 4))
		if end + 0xc + 4 * values > len(record) do return
		if target == BODY_MESHES {
			for value in 0 ..< values do append(hidden, int(tk5.be_u32(record, end + 0xc + 4 * value)))
		} else if values == 0 || tk5.be_i32(record, end + 0xc) == -1 {
			append(&list, Item_Rule{target, int(record[end + 8])})
		}
		end += values == 0 ? 0x10 : 0xc + 4 * values
	}
	return list[:], end, true
}

GLOW_TRAIL_COUNT :: 0x48
EFFECT_ROW_COUNT :: 0x45
TAIL_COUNTS :: [2]int{0x46, 0x47}
TAIL_RECORD_SIZE :: 0xc
EFFECT_ROW_SIZE :: 0x20
// The row key of the items named "Effect": the rows properties and hits play (the block of part kind 1, FUN_001b3f30).
// (hole tk6-effect-row-keys :tags (tk6 effects) :sev polish) rows of other keys (Devil Jin's wings, Alisa's thrusters: 0x3a) are left out; they go to the blocks of property 0x802f.
EFFECT_ROW_KEY :: 0x39
PART_BONE_FIRST :: 600  // glow trail bones from here are the part's own (FUN_00031dac)
GLOW_TRAIL_SIZE :: 0x50

// The record ends in its effect rows (EFFECT_ROW_SIZE each, FUN_000cb314), two blocks of 0xc records, then its glow
// trails (GLOW_TRAIL_SIZE each, FUN_000cbe74); the counts are bytes at EFFECT_ROW_COUNT, TAIL_COUNTS and GLOW_TRAIL_COUNT
// (FUN_000ce678).
@(private = "file")
read_glow_trails :: proc(record: []byte, allocator := context.allocator) -> []Glow_Trail {
	count := int(record[GLOW_TRAIL_COUNT])
	first := len(record) - count * GLOW_TRAIL_SIZE
	if first < DEFINITION_HEADER do return nil
	trails := make([]Glow_Trail, count, allocator)
	for &trail, index in trails {
		at := first + index * GLOW_TRAIL_SIZE
		f := proc(record: []byte, at: int) -> f32 {return tk5.be_f32(record, at)}
		trail = {
			bone = int(tk5.be_u32(record, at + 0x04)),
			offset = {f(record, at + 0x08), f(record, at + 0x0c), f(record, at + 0x10)},
			size = f(record, at + 0x20),
			points = int(f(record, at + 0x24)),
			blend = int(record[at + 0x31]),
			alpha = f(record, at + 0x38),
			color = {f(record, at + 0x3c), f(record, at + 0x40), f(record, at + 0x44)},
			texture = int(tk5.be_u32(record, at + 0x48)),
			mode = int(record[at + 0x4c]),
		}
	}
	return trails
}

@(private = "file")
read_effect_rows :: proc(record: []byte, allocator := context.allocator) -> []Effect_Row {
	count := int(record[EFFECT_ROW_COUNT])
	end := len(record) - int(record[GLOW_TRAIL_COUNT]) * GLOW_TRAIL_SIZE
	for at in TAIL_COUNTS do end -= int(record[at]) * TAIL_RECORD_SIZE
	first := end - count * EFFECT_ROW_SIZE
	if first < DEFINITION_HEADER do return nil
	rows := make([dynamic]Effect_Row, allocator)
	for index in 0 ..< count {
		at := first + index * EFFECT_ROW_SIZE
		if record[at + 0x10] != EFFECT_ROW_KEY do continue
		append(&rows, Effect_Row{row = int(tk5.be_u32(record, at + 4)), bone = int(tk5.be_u32(record, at + 8)), scene = int(tk5.be_u32(record, at + 0xc))})
	}
	return rows[:]
}

// Shop table: u32 count, u32 0, then records: u16 item, u16 name length, name, u32 price, u8 costume, u8, u8 count,
// u32 list[count], u32, then a 12-byte tail: u8 kind, u8 colour[COLOUR_CHANNELS], u32 shop id, u8 category, u8, u16.
// The item number links to an item through the shop links.
SHOP_TAIL :: 12

@(private = "file")
read_shop :: proc(table: []byte, links: map[u32]u32, allocator := context.allocator) -> (shop: []Shop_Item, ok: bool) {
	if len(table) == 0 do return nil, true  // Asuka has no shop
	if len(table) < 8 do return
	shop = make([]Shop_Item, tk5.be_u32(table, 0), allocator)
	at := 8
	for &record in shop {
		if at + 4 > len(table) do return
		record.item_number = int(tk5.be_u16(table, at))
		name_length := int(tk5.be_u16(table, at + 2))
		if at + 4 + name_length > len(table) do return
		record.name = strings.clone(string(table[at + 4:][:name_length]), allocator)
		record.key = links[u32(record.item_number)] or_else 0
		at += 4 + name_length
		if at + 7 > len(table) do return
		record.price, record.costume = tk5.be_u32(table, at), int(table[at + 4])
		at += 7 + 4 * int(table[at + 6]) + 4
		if at + SHOP_TAIL > len(table) do return
		copy(record.colours[:], table[at + 1:][:COLOUR_CHANNELS])
		at += SHOP_TAIL
	}
	return shop, true
}
