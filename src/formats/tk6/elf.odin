// The decrypted EBOOT as loaded: words and strings by address, for the tables found by their shape.
package tk6_formats

import tk5 "../tk5"

Elf_Image :: struct {
	elf:   []byte,
	loads: []tk5.Elf_Load,
}

// The big endian word at vaddr; missing outside the image.
word :: proc(image: Elf_Image, vaddr: u64, missing: u32 = 0) -> u32 {
	for load in image.loads {
		if vaddr >= load.vaddr && vaddr + 4 <= load.vaddr + u64(load.size) do return tk5.be_u32(image.elf, load.offset + int(vaddr - load.vaddr))
	}
	return missing
}

// A short printable NUL-ended string at vaddr.
text_at :: proc(image: Elf_Image, vaddr: u32) -> (text: string, ok: bool) {
	MAX_LENGTH :: 64
	for load in image.loads {
		if u64(vaddr) < load.vaddr || u64(vaddr) >= load.vaddr + u64(load.size) do continue
		start := load.offset + int(u64(vaddr) - load.vaddr)
		for at in start ..< min(start + MAX_LENGTH, len(image.elf)) {
			value := image.elf[at]
			if value == 0 do return string(image.elf[start:at]), at > start
			if value < 0x20 || value >= 0x7f do return
		}
	}
	return
}

// The first vaddr where starts holds and `size` bytes fit; 0 for none.
find_table :: proc(image: Elf_Image, size: int, starts: proc(image: Elf_Image, table: u64) -> bool) -> u64 {
	for load in image.loads {
		for vaddr := load.vaddr; vaddr + u64(size) <= load.vaddr + u64(load.size); vaddr += 4 {
			if starts(image, vaddr) do return vaddr
		}
	}
	return 0
}
