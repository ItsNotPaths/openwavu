// TK6 textures as DDS. TK6 copy of tk5 texture.odin's texture_dds; adds cube maps.
package tk6_convert

import "../../dds"
import tk5 "../../formats/tk5"
import tk6 "../../formats/tk6"

Textures :: map[u32]tk6.Texture  // by hash

// A texture's files in each set of its material channel (gltf.Texture_Sets); "" where the set has none.
Texture_Set_Files :: struct {
	channel: int,
	files:   []string,
}

// NTP3 texture -> DDS bytes: DXT blocks as stored, ARGB8 as RGBA8; a cube map keeps its six faces.
texture_dds :: proc(texture: tk6.Texture, allocator := context.allocator) -> (file: []byte, ok: bool) {
	BLOCK_FORMATS := [3]dds.Format{.BC1, .BC2, .BC3}  // NTP3 formats 0..2
	blocks := texture.format < len(BLOCK_FORMATS)
	pixels := make([dynamic]byte, context.temp_allocator)
	for face in texture.faces {
		if blocks {
			append(&pixels, ..face)
			continue
		}
		rgba := tk5.decode_rgba({width = texture.width, height = texture.height, format = texture.format, data = face}, context.temp_allocator) or_return
		append(&pixels, ..rgba)
	}
	format := blocks ? BLOCK_FORMATS[texture.format] : dds.Format.RGBA8
	return dds.encode(format, texture.width, texture.height, pixels[:], allocator, len(texture.faces)), true
}
