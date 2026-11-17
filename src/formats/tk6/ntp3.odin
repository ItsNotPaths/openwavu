// NTP3 (Namco NUT) textures, version 0x0100, big endian. TK6 copy of tk5 ntp3.odin's read_ntp3; adds cube maps (stage
// reflections: tk6decomp docs/data.md "Planar floor (stage 00)").
package tk6_formats

import tk5 "../tk5"

CUBE_CAPS :: 0x1c   // texture header: u32 DDS caps2; ALL_CUBE_FACES = a cube map, its six faces one after another
ALL_CUBE_FACES :: 0xfe00
CUBE_FACES :: 6

Texture :: struct {
	hash:          u32,
	width, height: int,
	format:        u8,        // 0 DXT1, 1 DXT3, 2 DXT5, 14/17 ARGB8
	faces:         [][]byte,  // top mip of each face: one, or CUBE_FACES for a cube map (+x, -x, +y, -y, +z, -z)
}

// `d` is an NTP3 section.
read_ntp3 :: proc(d: []byte, allocator := context.allocator) -> (textures: []Texture, ok: bool) {
	if len(d) < 0x10 || string(d[:4]) != "NTP3" || tk5.be_u16(d, 4) >= 0x200 do return nil, false
	textures = make([]Texture, tk5.be_u16(d, 6), allocator)
	h := 0x10
	for &t in textures {
		if h + 0x30 > len(d) do return nil, false
		total, data_size, header_size := int(tk5.be_i32(d, h)), int(tk5.be_i32(d, h + 8)), int(tk5.be_u16(d, h + 0x0c))
		mips := d[h + 0x11]
		gidx := -1
		for i := h; i + 12 <= min(h + header_size, len(d)); i += 1 {
			if string(d[i:][:4]) == "GIDX" {gidx = i; break}
		}
		if gidx < 0 do return nil, false
		t = {hash = tk5.be_u32(d, gidx + 8), width = int(tk5.be_u16(d, h + 0x14)), height = int(tk5.be_u16(d, h + 0x16)), format = d[h + 0x13]}
		face_count, mip0 := 1, mips == 1 ? data_size : int(tk5.be_i32(d, h + 0x30))
		if tk5.be_u32(d, h + CUBE_CAPS) & ALL_CUBE_FACES == ALL_CUBE_FACES {
			face_count = CUBE_FACES
			mip0 = top_mip_size(t)
		}
		face_stride := data_size / face_count
		if mip0 > face_stride || h + header_size + data_size > len(d) do return nil, false
		t.faces = make([][]byte, face_count, allocator)
		for &face, number in t.faces do face = d[h + header_size + number * face_stride:][:mip0]
		h += total
	}
	return textures, true
}

@(private = "file")
top_mip_size :: proc(t: Texture) -> int {
	blocks := max(1, (t.width + 3) / 4) * max(1, (t.height + 3) / 4)
	switch t.format {
	case 0: return blocks * 8
	case 1, 2: return blocks * 16
	}
	return t.width * t.height * 4
}
