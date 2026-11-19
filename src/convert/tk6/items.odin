// The item file as item, item_part, item_slot_rule, item_hidden_mesh, costume_item, shop_item and costume_colour rows
// (tk6decomp docs/worn_parts.md). The sim wears from these at match start.
package tk6_convert

import "core:fmt"
import "core:slice"
import "../../db"
import tk6 "../../formats/tk6"

ITEM_CATEGORY_NAMES :: [tk6.ITEM_CATEGORIES]string{
	"head", "glasses", "face", "etc_upper_body", "upper_body_inner", "upper_body_outer", "arms", "lower_body", "shoes",
	"etc_head", "back", "etc_lower_body", "waist_right", "waist_left", "effect", "general", "rage", "hair_base",
	"hair_front_left", "hair_front_right", "hair_front_both", "hair_back", "aura",
}

item_key :: proc(character: tk6.Character, index: int) -> string {return fmt.tprintf("%s/%d", character.id, index)}
item_part_id :: proc(character: tk6.Character, file_slot: int) -> string {return fmt.tprintf("%s_part_%d", character.id, file_slot)}

// costumes: the imported costume numbers (0 = 1P), named number + 1. converted: the part file slots that have a part
// row. first_body_mesh_node: the body glb's node of mesh 0.
write_items :: proc(w: ^db.Writer, character: tk6.Character, file: tk6.Item_File, costumes: []int, converted: []int, first_body_mesh_node: int) {
	category_names := ITEM_CATEGORY_NAMES
	key_index := make(map[u32]int, context.temp_allocator)
	for item, index in file.items {
		key := item_key(character, index)
		key_index[item.key] = index
		colours: [tk6.COLOUR_CHANNELS]db.Value
		for colour, channel in item.colours do colours[channel] = colour == tk6.PALETTE_COLOUR ? db.Null{} : i64(colour)
		db.insert(w, "item", key, character.id, item.name, i64(item.family), category_names[item.category], i64(item.hair_group), i64(int(item.empties_slots)), colours[0], colours[1], colours[2])
		for part, number in item.parts {
			file_slot: db.Value = part.file_slot == tk6.NO_FILE_SLOT ? db.Null{} : i64(part.file_slot)
			part_id: db.Value = slice.contains(converted, part.file_slot) ? item_part_id(character, part.file_slot) : db.Null{}
			db.insert(w, "item_part", key, i64(number), i64(part.slot), i64(part.kind), file_slot, part_id, i64(int(part.scalp_hair)))
		}
		number := 0
		for rules, adds in ([2][]tk6.Item_Rule{item.removes, item.adds}) {
			for rule in rules {
				db.insert(w, "item_slot_rule", key, i64(number), i64(adds), i64(rule.family), i64(rule.slot))
				number += 1
			}
		}
		meshes := make(map[int]bool, context.temp_allocator)
		for mesh in item.hidden_meshes {
			if meshes[mesh] do continue
			meshes[mesh] = true
			db.insert(w, "item_hidden_mesh", key, i64(first_body_mesh_node + mesh + 1))
		}
		bits := tk6.COSTUME_BITS
		for costume in costumes do if item.costumes & bits[costume] != 0 {
			db.insert(w, "costume_item", character.id, fmt.tprintf("%d", costume + 1), key)
		}
	}
	for record, number in file.shop {
		item: db.Value = db.Null{}
		if index, linked := key_index[record.key]; linked && record.key != 0 do item = item_key(character, index)
		colours: [tk6.COLOUR_CHANNELS]db.Value
		for colour, channel in record.colours do colours[channel] = colour == tk6.NO_COLOUR ? db.Null{} : i64(colour)
		db.insert(w, "shop_item", character.id, i64(number), record.name, i64(record.item_number), item, i64(record.price), colours[0], colours[1], colours[2])
	}
	for costume in costumes {
		colours := tk6.default_colours(file, costume)
		db.insert(w, "costume_colour", character.id, fmt.tprintf("%d", costume + 1), i64(colours[0]), i64(colours[1]), i64(colours[2]))
	}
}
