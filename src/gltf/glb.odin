// glTF 2.0 binary writer: build a Gltf with the add_* procs, then write_glb. Metres, Y up. The game reads glbs with cgltf.
package gltf

import "core:encoding/endian"
import "core:encoding/json"
import "base:intrinsics"
import "base:runtime"
import "core:io"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strconv"
import "core:strings"

FLOAT :: 5126
UNSIGNED_BYTE :: 5121
UNSIGNED_SHORT :: 5123
UNSIGNED_INT :: 5125
ARRAY_BUFFER :: 34962
ELEMENT_ARRAY_BUFFER :: 34963
TRIANGLES :: 4

Gltf :: struct {
	asset:              struct {version, generator: string},
	scene:              Maybe(int) `json:",omitempty"`,  // write_glb sets it when there are scenes
	scenes:             [dynamic]Scene `json:",omitempty"`,
	nodes:              [dynamic]Node `json:",omitempty"`,
	meshes:             [dynamic]Mesh `json:",omitempty"`,
	materials:          [dynamic]Material `json:",omitempty"`,
	textures:           [dynamic]Texture `json:",omitempty"`,
	images:             [dynamic]Image `json:",omitempty"`,
	skins:              [dynamic]Skin `json:",omitempty"`,
	animations:         [dynamic]Animation `json:",omitempty"`,
	accessors:          [dynamic]Accessor `json:",omitempty"`,
	bufferViews:        [dynamic]Buffer_View `json:",omitempty"`,
	buffers:            [dynamic]Buffer `json:",omitempty"`,
	extensionsUsed:     [dynamic]string `json:",omitempty"`,
	extensionsRequired: [dynamic]string `json:",omitempty"`,
	extensions:         Maybe(Gltf_Extensions) `json:",omitempty"`,
	bin:                [dynamic]byte `json:"-"`,
}

Gltf_Extensions :: struct {springs: Maybe(Spring_Bone) `json:"VRMC_springBone,omitempty"`}

// VRMC_springBone 1.0: chains of joints that swing behind the pose, and the shapes they keep out of.
SPRING_EXTENSION :: "VRMC_springBone"
Spring_Bone :: struct {
	specVersion:    string,
	colliders:      [dynamic]Collider `json:",omitempty"`,
	colliderGroups: [dynamic]Collider_Group `json:",omitempty"`,
	springs:        [dynamic]Spring,
}
Collider :: struct {
	node:   int,
	shape:  Collider_Shape,
	extras: Maybe(Ellipsoid) `json:",omitempty"`,  // the real shape; shape is a sphere inside it for other readers
}
Ellipsoid :: struct {offset, radii: [3]f32, rotation: [4]f32}  // node space, metres; rotation a quaternion xyzw
Collider_Shape :: struct {
	sphere:  Maybe(Sphere) `json:",omitempty"`,
	capsule: Maybe(Capsule) `json:",omitempty"`,
}
Sphere :: struct {offset: [3]f32, radius: f32}
Capsule :: struct {offset, tail: [3]f32, radius: f32}  // node space, metres
Collider_Group :: struct {colliders: [dynamic]int}
Spring :: struct {
	joints:         [dynamic]Spring_Joint,  // each the child of the one before; the last is only the tail
	colliderGroups: [dynamic]int `json:",omitempty"`,
}
Spring_Joint :: struct {
	node:                                       int,
	hitRadius, stiffness, gravityPower, dragForce: f32,
	gravityDir:                                 [3]f32,
	extras:                                     Maybe(Swing_Limit) `json:",omitempty"`,
}
// How far the joint may turn from rest, radians {low, high}; a missing range is free. tilt: toward local -z, swing:
// toward local +y. ellipse: both together inside an ellipse around centre, in place of the ranges.
Swing_Limit :: struct {
	tilt, swing: Maybe([2]f32) `json:",omitempty"`,
	ellipse:     Maybe(Swing_Ellipse) `json:",omitempty"`,
}
Swing_Ellipse :: struct {centre, radius: [2]f32}  // tilt, swing

set_springs :: proc(g: ^Gltf, springs: Spring_Bone) {
	g.extensions = Gltf_Extensions{springs = springs}
	if !slice.contains(g.extensionsUsed[:], SPRING_EXTENSION) do append(&g.extensionsUsed, SPRING_EXTENSION)
}

Scene :: struct {nodes: [dynamic]int}
Node :: struct {
	name:        string `json:",omitempty"`,
	children:    [dynamic]int `json:",omitempty"`,
	mesh:        Maybe(int) `json:",omitempty"`,
	skin:        Maybe(int) `json:",omitempty"`,
	transform:   []f32 `json:"matrix,omitempty"`,  // column major
	translation: []f32 `json:",omitempty"`,
	rotation:    []f32 `json:",omitempty"`,  // quaternion xyzw
	scale:       []f32 `json:",omitempty"`,
	extras:      json.Object `json:",omitempty"`,
}
Mesh :: struct {
	name:       string `json:",omitempty"`,
	primitives: [dynamic]Primitive,
}
Primitive :: struct {
	attributes: map[string]int,
	mode:       Maybe(int) `json:",omitempty"`,  // TRIANGLES when none
	indices:    Maybe(int) `json:",omitempty"`,
	material:   Maybe(int) `json:",omitempty"`,
}
Material :: struct {
	name:                 string `json:",omitempty"`,
	pbrMetallicRoughness: struct {
		baseColorTexture: Maybe(Texture_Info) `json:",omitempty"`,
		metallicFactor:   f32,
	},
	alphaMode:            string `json:",omitempty"`,  // OPAQUE when empty; MASK cuts out below alphaCutoff
	alphaCutoff:          Maybe(f32) `json:",omitempty"`,  // 0.5 when none
	doubleSided:          bool,
	extensions:           Maybe(Material_Extensions) `json:",omitempty"`,
	extras:               json.Object `json:",omitempty"`,  // raw game material data
}
Material_Extensions :: struct {
	unlit:      Maybe(struct {}) `json:"KHR_materials_unlit,omitempty"`,
	keep_below: Maybe(Keep_Below) `json:"OW_materials_alpha_keep_below,omitempty"`,
	blend:      Maybe(Blend) `json:"OW_materials_blend,omitempty"`,
}
UNLIT_EXTENSION :: "KHR_materials_unlit"
KEEP_BELOW_EXTENSION :: "OW_materials_alpha_keep_below"
// Alpha test glTF has no mode for: drop alpha at or above keepBelow.
Keep_Below :: struct {keepBelow: f32}
BLEND_EXTENSION :: "OW_materials_blend"
// How a BLEND material meets what is behind: source x its colour, operation, destination x what is behind. Factors:
// zero, one, src_color, one_minus_src_color, dst_color, one_minus_dst_color, src_alpha, one_minus_src_alpha, dst_alpha,
// one_minus_dst_alpha; operations: add, subtract, reverse_subtract, min, max.
Blend :: struct {source, destination, operation: string}

// Draws the material as its base color, with no scene lights (baked lighting).
set_unlit :: proc(g: ^Gltf, material: ^Material) {
	extensions := material.extensions.? or_else {}
	extensions.unlit = struct {}{}
	material.extensions = extensions
	if !slice.contains(g.extensionsUsed[:], UNLIT_EXTENSION) do append(&g.extensionsUsed, UNLIT_EXTENSION)
}

set_keep_below :: proc(g: ^Gltf, material: ^Material, keep_below: f32) {
	extensions := material.extensions.? or_else {}
	extensions.keep_below = Keep_Below{keep_below}
	material.extensions = extensions
	if !slice.contains(g.extensionsUsed[:], KEEP_BELOW_EXTENSION) do append(&g.extensionsUsed, KEEP_BELOW_EXTENSION)
}

set_blend :: proc(g: ^Gltf, material: ^Material, blend: Blend) {
	extensions := material.extensions.? or_else {}
	extensions.blend = blend
	material.extensions = extensions
	if !slice.contains(g.extensionsUsed[:], BLEND_EXTENSION) do append(&g.extensionsUsed, BLEND_EXTENSION)
}
// A node's moving texture, its extras texture_animation: the base color texture slides by scroll (texture repeats
// per second) or steps through a grid of cells, left to right then down. Its clock is the scene node's clip time. A
// material with extras still_base keeps its base color texture still.
Texture_Animation :: struct {
	scroll:        [2]f32,
	columns, rows: int,  // 0: no cells
	frames:        int,
	frame_seconds: f32,
	start:         int,  // the cell at time 0
}

// A water surface, its material's extras water: the ripples (normal maps, x in alpha, y in green) are the average of
// one still on TEXCOORD_0 and one on TEXCOORD_1 moved by the node's texture animation, in the space of TANGENT. Over
// the lit base color: a reflection masked by shine_mask (green) and a highlight of the first light, both stronger at
// grazing angles. The reflection is the cube, rgb / alpha (alpha divides: brighter than 1); -1: a flat sky colour.
Water :: struct {
	ripples, moving_ripples, shine_mask, cube: int,  // textures
	highlight_color: [3]f32,
	highlight_power: f32,
}

// A see-through wet floor, its material's extras wet_floor: the base color (unlit) plus the cube's reflection (rgb /
// alpha) masked by reflection_mask (green), stronger at grazing angles; its alpha grows at grazing angles and with the
// reflection's red, and fades out where the base alpha is low.
Wet_Floor :: struct {
	cube, reflection_mask: int,  // textures
}

// A material's extras texture_sets: the base color of each texture set of a channel. A scene node picks the set per
// channel (OwNode texture_sets); set 0, or one past the list, is the material's own base color.
Texture_Sets :: struct {
	channel:  int,
	textures: []int,
}

Texture_Info :: struct {index: int}
// source: a PNG or JPEG image; a DDS one comes through MSFT_texture_dds.
Texture :: struct {
	source:     Maybe(int) `json:",omitempty"`,
	extensions: Maybe(Texture_Extensions) `json:",omitempty"`,
}
Texture_Extensions :: struct {dds: Maybe(Texture_Source) `json:"MSFT_texture_dds,omitempty"`}
Texture_Source :: struct {source: int}

DDS_EXTENSION :: "MSFT_texture_dds"
Image :: struct {uri: string}  // relative to the glb
Skin :: struct {
	joints:              [dynamic]int,
	inverseBindMatrices: Maybe(int) `json:",omitempty"`,
	skeleton:            Maybe(int) `json:",omitempty"`,
}
Animation :: struct {
	name:     string `json:",omitempty"`,
	channels: [dynamic]Channel,
	samplers: [dynamic]Sampler,
}
Channel :: struct {
	sampler: int,
	target:  struct {node: int, path: string},
}
Sampler :: struct {
	input, output: int,
	interpolation: string,
}
Accessor :: struct {
	bufferView:    int,
	componentType: int,
	byteOffset:    int `json:",omitempty"`,
	normalized:    bool `json:",omitempty"`,
	count:         int,
	type:          string,
	min:           []f64 `json:",omitempty"`,  // f64: the JSON then reads back to the exact f32
	max:           []f64 `json:",omitempty"`,
}
Buffer_View :: struct {
	buffer:     int,
	byteOffset: int,
	byteLength: int,
	target:     Maybe(int) `json:",omitempty"`,
}
Buffer :: struct {byteLength: int}

// JSON floats in the shortest form that reads back exactly; json.marshal prints fixed point.
@(init, private = "file")
register_float_marshalers :: proc "contextless" () {
	context = runtime.default_context()
	json.set_user_marshalers(new(map[typeid]json.User_Marshaler))
	json.register_user_marshaler(f32, write_float)
	json.register_user_marshaler(f64, write_float)
}

@(private = "file")
write_float :: proc(w: io.Writer, v: any, _: ^json.Marshal_Options) -> json.Marshal_Error {
	buf: [32]byte
	text: string
	switch f in v {
	case f32: text = strconv.write_float(buf[:], f64(f), 'g', -1, 32)
	case f64: text = strconv.write_float(buf[:], f, 'g', -1, 64)
	}
	if text[0] == '+' do text = text[1:]
	_, err := io.write_string(w, text)
	return err
}

@(private = "file")
accessor_component :: proc($T: typeid) -> int {
	E :: type_of(([^]T)(nil)[0][0]) when intrinsics.type_is_array(T) else T
	when E == f32 do return FLOAT
	else when E == u8 do return UNSIGNED_BYTE
	else when E == u16 do return UNSIGNED_SHORT
	else when E == u32 do return UNSIGNED_INT
	else do #panic("unsupported accessor element")
}

// Appends data to the binary chunk, 4-byte aligned. Returns the buffer view index.
add_view :: proc(g: ^Gltf, data: []byte, target: Maybe(int) = nil) -> int {
	for len(g.bin) % 4 != 0 do append(&g.bin, 0)
	append(&g.bin, ..data)
	append(&g.bufferViews, Buffer_View{byteOffset = len(g.bin) - len(data), byteLength = len(data), target = target})
	return len(g.bufferViews) - 1
}

// One accessor over a new buffer view. T is f32, u8, u16, u32 or a fixed array of them.
add_accessor :: proc(g: ^Gltf, data: []$T, type: string, target: Maybe(int) = nil, normalized := false, with_bounds := false) -> int {
	E :: type_of(([^]T)(nil)[0][0]) when intrinsics.type_is_array(T) else T
	component := accessor_component(T)

	view := add_view(g, ([^]byte)(raw_data(data))[:len(data) * size_of(T)], target)
	a := Accessor{bufferView = view, componentType = component, normalized = normalized, count = len(data), type = type}
	when E == f32 {
		if with_bounds && len(data) > 0 {
			N :: size_of(T) / size_of(f32)
			lo, hi := make([]f64, N), make([]f64, N)
			for v, i in data {
				c := transmute([N]f32)v
				for k in 0 ..< N {
					if i == 0 || f64(c[k]) < lo[k] do lo[k] = f64(c[k])
					if i == 0 || f64(c[k]) > hi[k] do hi[k] = f64(c[k])
				}
			}
			a.min, a.max = lo, hi
		}
	}
	append(&g.accessors, a)
	return len(g.accessors) - 1
}

// A texture over a DDS file, which no viewer can read without the extension. uri: relative to the glb.
add_dds_texture :: proc(g: ^Gltf, uri: string) -> int {
	if !slice.contains(g.extensionsRequired[:], DDS_EXTENSION) {
		append(&g.extensionsUsed, DDS_EXTENSION)
		append(&g.extensionsRequired, DDS_EXTENSION)
	}
	append(&g.images, Image{uri = uri})
	append(&g.textures, Texture{extensions = Texture_Extensions{dds = Texture_Source{len(g.images) - 1}}})
	return len(g.textures) - 1
}

// The uri from the glb at glb_path to the file at path, both pack paths.
relative_uri :: proc(glb_path, path: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for _ in 0 ..< strings.count(glb_path, "/") do strings.write_string(&b, "../")
	strings.write_string(&b, path)
	return strings.to_string(b)
}

// The pack path of the file a uri in the glb at glb_path names; false for a uri that leaves the pack.
uri_path :: proc(glb_path, uri: string, allocator := context.allocator) -> (path: string, ok: bool) {
	dir := slashpath.dir(glb_path, context.temp_allocator)
	path = slashpath.join({dir, uri}, allocator)
	if path == ".." || strings.has_prefix(path, "../") || strings.has_prefix(path, "/") || strings.contains(uri, ":") {
		delete(path, allocator)
		return "", false
	}
	return path, true
}

write_glb :: proc(g: ^Gltf, path: string) -> (ok: bool) {
	g.asset = {version = "2.0", generator = "openwavu"}
	if len(g.scenes) > 0 && g.scene == nil do g.scene = 0
	for len(g.bin) % 4 != 0 do append(&g.bin, 0)
	clear(&g.buffers)
	append(&g.buffers, Buffer{byteLength = len(g.bin)})
	text, err := json.marshal(g^, {sort_maps_by_key = true}, context.temp_allocator)
	if err != nil do return false
	pad := (4 - len(text) % 4) % 4

	out := make([dynamic]byte, 0, 28 + len(text) + pad + len(g.bin), context.temp_allocator)
	put32 :: proc(out: ^[dynamic]byte, v: int) {
		b: [4]byte
		endian.put_u32(b[:], .Little, u32(v))
		append(out, ..b[:])
	}
	append(&out, "glTF")
	put32(&out, 2)
	put32(&out, 28 + len(text) + pad + len(g.bin))
	put32(&out, len(text) + pad)
	append(&out, "JSON")
	append(&out, ..text)
	for _ in 0 ..< pad do append(&out, ' ')
	put32(&out, len(g.bin))
	append(&out, "BIN\x00")
	append(&out, ..g.bin[:])
	return os.write_entire_file(path, out[:]) == nil
}
