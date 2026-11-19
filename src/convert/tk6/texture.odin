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
texture_dds :: proc(t: tk6.Texture, allocator := context.allocator) -> (file: []byte, ok: bool) {
	pixels := make([dynamic]byte, context.temp_allocator)
	for face in t.faces {
		rgba := tk5.decode_rgba({width = t.width, height = t.height, format = t.format, data = face}, context.temp_allocator) or_return
		append(&pixels, ..(t.format <= 2 ? face : rgba))
	}
	FORMATS := [3]dds.Format{.BC1, .BC2, .BC3}
	format := t.format <= 2 ? FORMATS[t.format] : dds.Format.RGBA8
	return dds.encode(format, t.width, t.height, pixels[:], allocator, len(t.faces)), true
}
