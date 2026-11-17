// A pack's assets for the scene: the files its scenes name by id, loaded on first use and kept until the pack closes.
package render

import "core:c"
import "core:mem/virtual"
import "core:strings"
import stbi "vendor:stb/image"
import sdl "vendor:sdl3"
import "../dds"
import "../fx"
import "../titlepack"

Assets :: struct {
	files:    titlepack.Pack_Files,
	paths:    [dynamic]string,              // an asset id is index + 1
	ids:      map[string]u32,
	models:   map[u32]^Model,               // nil: does not load
	effects:  map[u32]^fx.Effect,              // nil: does not load; they live in effect_arena
	effect_arena: virtual.Arena,
	textures: map[string]Asset_Texture,     // by pack path, shared by the models
}

Asset_Texture :: struct {
	texture: ^sdl.GPUTexture,  // nil: does not load
	cube:    bool,
}

// The maps grow with the allocator they are made with here, also from import callbacks.
assets_create :: proc(files: titlepack.Pack_Files) -> Assets {
	return {
		files = files,
		paths = make([dynamic]string),
		ids = make(map[string]u32),
		models = make(map[u32]^Model),
		effects = make(map[u32]^fx.Effect),
		textures = make(map[string]Asset_Texture),
	}
}

// g: the GPU the models and textures were loaded on; nil when none were.
assets_destroy :: proc(assets: ^Assets, gpu: ^Gpu) {
	for _, model in assets.models do if model != nil do model_destroy(gpu, model)
	for path, loaded in assets.textures {
		if loaded.texture != nil do sdl.ReleaseGPUTexture(gpu.device, loaded.texture)
		delete(path)
	}
	for path in assets.paths do delete(path)
	delete(assets.paths)
	delete(assets.ids)
	delete(assets.models)
	delete(assets.effects)
	virtual.arena_destroy(&assets.effect_arena)
	delete(assets.textures)
}

// The id of a pack file, the same for the same path; 0 when the pack has no such file.
asset_id :: proc(assets: ^Assets, path: string) -> u32 {
	if id, known := assets.ids[path]; known do return id
	if _, found := titlepack.read_file(assets.files, path); !found do return 0
	append(&assets.paths, strings.clone(path, assets.paths.allocator))
	id := u32(len(assets.paths))
	assets.ids[assets.paths[id - 1]] = id
	return id
}

// The glb of an asset id, loaded on first use; nil when the id is unknown or the file is no model.
asset_model :: proc(assets: ^Assets, gpu: ^Gpu, id: u32) -> ^Model {
	if model, tried := assets.models[id]; tried do return model
	if id == 0 || int(id) > len(assets.paths) do return nil
	path := assets.paths[id - 1]
	model: ^Model
	if data, found := titlepack.read_file(assets.files, path); found do model, _ = model_load(gpu, assets, path, data)
	assets.models[id] = model
	return model
}

// The effect def (.fx) of an asset id and its frames' textures, loaded on first use; nil when the id is unknown or the
// file is no effect of a version this host reads.
asset_effect :: proc(assets: ^Assets, gpu: ^Gpu, id: u32) -> ^fx.Effect {
	if effect, tried := assets.effects[id]; tried do return effect
	if id == 0 || int(id) > len(assets.paths) do return nil
	effect: ^fx.Effect
	if data, found := titlepack.read_file(assets.files, assets.paths[id - 1]); found do effect = effect_read(&assets.effect_arena, data)
	assets.effects[id] = effect
	if effect == nil do return nil
	if upload, ok := upload_begin(gpu); ok {
		for element in effect.elements do for frame in element.frames do asset_texture(gpu, upload, assets, frame)
		upload_end(upload)
	}
	return effect
}

@(private = "file")
effect_read :: proc(arena: ^virtual.Arena, data: []byte) -> ^fx.Effect {
	allocator := virtual.arena_allocator(arena)
	effect, ok := fx.read(data, allocator)
	if !ok do return nil
	return new_clone(effect, allocator)
}

// A DDS, PNG or JPEG file as a texture, loaded once per path; nil when it does not load or is not a cube map when cube
// asks for one (a DDS cube map), or the other way round.
@(private = "package")
asset_texture :: proc(gpu: ^Gpu, upload: Upload, assets: ^Assets, path: string, cube := false) -> ^sdl.GPUTexture {
	loaded, tried := assets.textures[path]
	if !tried {
		if data, found := titlepack.read_file(assets.files, path); found {
			if strings.has_suffix(path, ".dds") {
				loaded = dds_texture(gpu, upload, data)
			} else {
				loaded.texture = image_texture(gpu, upload, data)
			}
		}
		assets.textures[strings.clone(path, assets.textures.allocator)] = loaded
	}
	return loaded.cube == cube ? loaded.texture : nil
}

@(private = "file", rodata)
DDS_FORMATS := [dds.Format]sdl.GPUTextureFormat{.BC1 = .BC1_RGBA_UNORM, .BC2 = .BC2_RGBA_UNORM, .BC3 = .BC3_RGBA_UNORM, .RGBA8 = COLOR_FORMAT}

@(private = "file")
dds_texture :: proc(gpu: ^Gpu, upload: Upload, data: []byte) -> (loaded: Asset_Texture) {
	image, ok := dds.read(data)
	format := DDS_FORMATS[image.format]
	loaded.cube = image.faces == dds.CUBE_FACES
	if !ok || !sdl.GPUTextureSupportsFormat(gpu.device, format, loaded.cube ? .CUBE : .D2, {.SAMPLER}) do return
	pixels := image.data
	if image.bgra {
		pixels = make([]byte, len(image.data), context.temp_allocator)
		for index := 0; index < len(pixels); index += 4 do pixels[index], pixels[index + 1], pixels[index + 2], pixels[index + 3] = image.data[index + 2], image.data[index + 1], image.data[index], image.data[index + 3]
	}
	loaded.texture, _ = texture_upload(gpu, upload, format, pixels, u32(image.width), u32(image.height), u32(image.faces))
	return
}

@(private = "file")
image_texture :: proc(gpu: ^Gpu, upload: Upload, data: []byte) -> ^sdl.GPUTexture {
	width, height, channels: c.int
	pixels := stbi.load_from_memory(raw_data(data), c.int(len(data)), &width, &height, &channels, 4)
	if pixels == nil do return nil
	defer stbi.image_free(pixels)
	texture, _ := texture_upload(gpu, upload, COLOR_FORMAT, pixels[:width * height * 4], u32(width), u32(height))
	return texture
}
