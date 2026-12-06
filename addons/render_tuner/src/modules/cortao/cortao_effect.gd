@tool
class_name CortaoEffect
extends CompositorEffect
## CORTAO (Circular Occluder Ray-Traced Ambient Occlusion) for Godot's
## Forward+ renderer: a port of the CORTAO reference implementation v1.0.3
## (https://github.com/theagentd/CORTAO, MIT licence, Copyright (c) 2026
## Daniel Isheden) to a Godot compositor effect. Occlusion-only port: no bent
## normals, no temporal filter (use TAA).
##
## Three compute passes per view: the prepass packs linear view-space depth +
## a low-precision normal into a mipmapped R32_UINT buffer, the main pass
## raytraces circular occluders via the occluder lookup table, and the filter
## pass prefilters the result. In MATERIALS mode the filter writes the global
## shader texture `cortao_texture` (registered by the plugin) right after the
## depth prepass; custom shaders read it via a .gdshaderinc include. In
## MULTIPLY mode it darkens the rendered image after transparents instead,
## which works with any material, StandardMaterial3D included.
##
## Requires Forward+ and a GPU with integer-texture Sample/Gather support
## (Shader Model 6.7 class) when running on the D3D12 backend; the Vulkan
## backend is unaffected. See design_notes.md (§7).

enum ApplyMode { MATERIALS, MULTIPLY }

const CONTEXT: StringName = &"cortao"
const GLOBAL_TEXTURE: StringName = &"cortao_texture"
const MIP_COUNT: int = 5
## Occluder lookup table per ray count: [file, format]. All tables are
## 24x24x16 (width x height x occluder radius slices).
const LOOKUP_TABLES: Dictionary = {
	8: ["24x24x16x8_R8_UINT.bin", RenderingDevice.DATA_FORMAT_R8_UINT],
	16: ["24x24x16x16_R16_UINT.bin", RenderingDevice.DATA_FORMAT_R16_UINT],
	32: ["24x24x16x32_R32_UINT.bin", RenderingDevice.DATA_FORMAT_R32_UINT],
}
const SHADER_NAMES: Array[String] = ["cortao_prepass", "cortao_main", "cortao_filter", "cortao_apply"]

# --- Settings (schema-driven via GRTEffects; see apply_setting) -------------

## How the occlusion reaches the image; see the class description.
var apply_mode: int = ApplyMode.MULTIPLY
## Main pass samples per pixel; each value is a shader permutation.
var sample_count: int = 16
## Rays per pixel; must match the occluder lookup table.
var ray_count: int = 16
## Maximum world-space occlusion radius.
var max_radius: float = 4.0
## Maximum screen-space radius as a fraction of the screen height.
var max_screenspace_radius_height_ratio: float = 0.2
## Packed-data sampling bias; -4.0 is the upstream default.
var mip_bias: float = -4.0
## How much occluders may enlarge to compensate for grazing view angles.
var max_slope_compensation: float = 4.0
## Front/back-face occluder classification threshold.
var backface_threshold: float = 0.5
## Extra slope compensation for backface occluders.
var backface_boost: float = 0.0
var filter_depth_sensitivity: float = 512.0
var filter_normal_sensitivity: float = 128.0
## Exponent applied to the occlusion; 1.0 is physically based.
var intensity: float = 1.0
## Filter pass iterations; each extra pass widens the effective bilateral
## kernel (the author's suggested route to a stronger spatial denoiser).
var denoise_passes: int = 2
## Rerandomizes the dithering each frame; only useful with TAA.
var temporal_noise: bool = false

# --- Internal state ---------------------------------------------------------

var _files: Dictionary = {}  # shader name -> RDShaderFile (loaded on the main thread)
var _lut_bytes: Dictionary = {}  # ray count -> PackedByteArray (read on the main thread)
var _lut_textures: Dictionary = {}  # ray count -> RID (created on the render thread)

var _rd: RenderingDevice
var _shaders: Dictionary = {}  # name -> RID
var _pipelines: Dictionary = {}  # name -> RID
var _main_permutation := Vector2i(-1, -1)  # (sample_count, ray_count)
var _sampler_border: RID  # nearest, clamp-to-border (0u) for the packed data
var _sampler_clamp: RID  # nearest, clamp-to-edge for the lookup table

## Render-thread textures of the last view rendered, for debugging.
var debug_textures: Dictionary = {}

# Shared-texture machinery for MATERIALS mode, adapted from ao/xegtao.
# Render thread only, apart from _white.
static var _instances: int = 0
## Written by the views; sized for the largest view so far.
static var _shared := RID()
static var _shared_size := Vector2i.ZERO
## Read by the materials; behind _shared for a frame after it grows.
static var _published := RID()
static var _publish_queued: bool = false
## Whether a view wrote to _published since it was last cleared.
static var _dirty: bool = false
## Wraps _published for the materials.
static var _texture: Texture2DRD
## The global's default, for when no effect is left.
static var _white: Texture2D


func _init() -> void:
	access_resolved_depth = true
	needs_normal_roughness = true
	_configure_callback()
	var base: String = get_script().resource_path.get_base_dir()
	if _white == null:
		_white = load(base.path_join("../../../shared/white.png"))
	for shader_name: String in SHADER_NAMES:
		var path: String = base.path_join("shaders").path_join(shader_name + ".glsl")
		var file: RDShaderFile = load(path) as RDShaderFile
		if file == null:
			push_error("CORTAO: failed to load shader %s (import the addon first)" % path)
			continue
		_files[shader_name] = file
	for ray_count_option: int in LOOKUP_TABLES:
		var path: String = base.path_join("tables").path_join(LOOKUP_TABLES[ray_count_option][0])
		if FileAccess.file_exists(path):
			_lut_bytes[ray_count_option] = FileAccess.get_file_as_bytes(path)
		else:
			push_warning("CORTAO: missing lookup table %s" % path)
	RenderingServer.call_on_render_thread(_initialize_compute)


## Turns the effect on or off at runtime; the same as setting `enabled`.
## AO demo integration: deactivating also whitens the published texture
## immediately (main thread), so Disabled mode can't show stale occlusion —
## the render-callback clear only runs while the effect is active.
func set_active(active: bool) -> void:
	enabled = active
	if not active and apply_mode == ApplyMode.MATERIALS and _published.is_valid():
		RenderingServer.get_rendering_device().texture_clear(_published, Color.WHITE, 0, 1, 0, 1)
		_dirty = false


func _configure_callback() -> void:
	if apply_mode == ApplyMode.MATERIALS:
		effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_OPAQUE
		access_resolved_color = false
	else:
		effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
		access_resolved_color = true


func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE or _rd == null:
		return
	# Freeing a shader also frees its pipeline.
	var rids: Array = _shaders.values()
	rids.append(_sampler_border)
	rids.append(_sampler_clamp)
	for rid: RID in _lut_textures.values():
		rids.append(rid)
	RenderingServer.call_on_render_thread(_release.bind(rids))


# --- AO demo integration (schema-driven UI support) -------------------------

## Schema for the AO demo UI: type is "float", "bool" or "enum" (with
## "options" as the display names, in enum value order).
const AO_SCHEMA: Array[Dictionary] = [
	{"key": "apply_mode", "label": "Apply Mode", "type": "enum",
		"options": ["Materials", "Multiply"], "default": ApplyMode.MULTIPLY},
	{"key": "sample_count", "label": "Sample Count", "type": "enum",
		"options": ["4", "8", "16", "32"], "values": [4, 8, 16, 32], "default": 16},
	{"key": "ray_count", "label": "Ray Count", "type": "enum",
		"options": ["8", "16", "32"], "values": [8, 16, 32], "default": 16},
	{"key": "max_radius", "label": "Max Radius", "type": "float",
		"min": 0.1, "max": 20.0, "step": 0.1, "default": 4.0},
	{"key": "max_screenspace_radius_height_ratio", "label": "Max Screen Radius", "type": "float",
		"min": 0.05, "max": 0.5, "step": 0.01, "default": 0.2},
	{"key": "mip_bias", "label": "MIP Bias", "type": "float",
		"min": -8.0, "max": 0.0, "step": 0.1, "default": -4.0},
	{"key": "max_slope_compensation", "label": "Slope Compensation", "type": "float",
		"min": 1.0, "max": 8.0, "step": 0.1, "default": 4.0},
	{"key": "backface_threshold", "label": "Backface Threshold", "type": "float",
		"min": 0.0, "max": 1.0, "step": 0.01, "default": 0.5},
	{"key": "backface_boost", "label": "Backface Boost", "type": "float",
		"min": 0.0, "max": 1.0, "step": 0.01, "default": 0.0},
	{"key": "filter_depth_sensitivity", "label": "Filter Depth Sens.", "type": "float",
		"min": 0.0, "max": 4096.0, "step": 1.0, "default": 512.0},
	{"key": "filter_normal_sensitivity", "label": "Filter Normal Sens.", "type": "float",
		"min": 0.0, "max": 1024.0, "step": 1.0, "default": 128.0},
	{"key": "intensity", "label": "Intensity", "type": "float",
		"min": 0.0, "max": 2.0, "step": 0.01, "default": 1.0},
	{"key": "denoise_passes", "label": "Filter Passes", "type": "int",
		"min": 1, "max": 8, "default": 2},
	{"key": "temporal_noise", "label": "Temporal Noise", "type": "bool",
		"min": 0, "max": 1, "step": 1, "default": 0},
]


## The GRT panel section this effect is an option in.
func get_section() -> String:
	return "Ambient Occlusion"


func get_schema() -> Array:
	return AO_SCHEMA


## Shown under the mode settings in the demo panel.
func get_hint() -> String:
	return "Designed for temporal accumulation: enable TAA (Anti-aliasing section) and Temporal Noise for the reference look. Without TAA, raise Filter Passes for a stronger spatial denoise."


func apply_setting(key: String, value: Variant) -> void:
	match key:
		"apply_mode":
			apply_mode = int(value)
		"sample_count":
			sample_count = clampi(int(value), 4, 64)
			_request_main_rebuild()
		"ray_count":
			ray_count = clampi(int(value), 8, 32)
			_request_main_rebuild()
		"temporal_noise":
			temporal_noise = bool(value)
		_:
			set(key, value)


# --- Render-thread setup ----------------------------------------------------


func _initialize_compute() -> void:
	_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		return
	_instances += 1
	for shader_name: String in ["cortao_prepass", "cortao_filter", "cortao_apply"]:
		if not _create_pipeline(shader_name, &""):
			_pipelines.clear()
			return
	_rebuild_main_pipeline()

	# The packed data must be point-sampled with a zero border: out-of-screen
	# samples read as 0u, which the algorithm treats as sky.
	var border := RDSamplerState.new()
	border.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	border.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	border.mip_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	border.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_BORDER
	border.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_BORDER
	border.border_color = RenderingDevice.SAMPLER_BORDER_COLOR_INT_TRANSPARENT_BLACK
	_sampler_border = _rd.sampler_create(border)

	var edge := RDSamplerState.new()
	edge.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	edge.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	edge.mip_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	edge.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	edge.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_sampler_clamp = _rd.sampler_create(edge)

	# Occluder lookup tables are tiny (9-36 KiB); create one per ray count.
	for ray_count_option: int in _lut_bytes:
		var format := RDTextureFormat.new()
		format.format = LOOKUP_TABLES[ray_count_option][1]
		format.width = 24
		format.height = 24
		format.depth = 16
		format.texture_type = RenderingDevice.TEXTURE_TYPE_3D
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
				| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		var texture: RID = _rd.texture_create(format, RDTextureView.new())
		_rd.texture_update(texture, 0, _lut_bytes[ray_count_option])
		_lut_textures[ray_count_option] = texture


## Creates a shader and its compute pipeline from an imported SPIR-V version.
## The .glsl files are imported by Godot (`#[compute]` stage marker); the main
## pass adds one `#[versions]` entry per (sample_count, ray_count) permutation,
## so no GLSL is compiled at runtime. Keep that table in sync with AO_SCHEMA.
func _create_pipeline(shader_name: String, version: StringName) -> bool:
	var file: RDShaderFile = _files.get(shader_name)
	if file == null:
		push_error("CORTAO %s: shader file was not loaded" % shader_name)
		return false
	var spirv: RDShaderSPIRV = file.get_spirv(version)
	if spirv == null:
		push_error("CORTAO %s: missing imported version '%s'" % [shader_name, version])
		return false
	var error: String = str(spirv.compile_error_compute).strip_edges()
	if not error.is_empty():
		push_error("CORTAO %s: %s" % [shader_name, error])
		return false
	var shader: RID = _rd.shader_create_from_spirv(spirv, shader_name)
	if not shader.is_valid():
		push_error("CORTAO %s: shader_create_from_spirv failed" % shader_name)
		return false
	_shaders[shader_name] = shader
	_pipelines[shader_name] = _rd.compute_pipeline_create(shader)
	return true


## The main pass is imported as one version per (sample_count, ray_count)
## permutation (see the #[versions] table in cortao_main.glsl).
func _rebuild_main_pipeline() -> void:
	var permutation := Vector2i(sample_count, ray_count)
	if _main_permutation == permutation and _pipelines.has("cortao_main"):
		return
	if _shaders.has("cortao_main") and _shaders["cortao_main"].is_valid():
		# Freeing a shader also frees its pipeline.
		_rd.free_rid(_shaders["cortao_main"])
		_pipelines.erase("cortao_main")
		_shaders.erase("cortao_main")
	var version := StringName("s%d_r%d" % [sample_count, ray_count])
	if _create_pipeline("cortao_main", version):
		_main_permutation = permutation


func _request_main_rebuild() -> void:
	if _rd != null:
		RenderingServer.call_on_render_thread(_rebuild_main_pipeline)


# --- Frame rendering --------------------------------------------------------


func _render_callback(callback_type: int, render_data: RenderData) -> void:
	if _rd == null or _pipelines.is_empty() or callback_type != effect_callback_type:
		return
	# AO demo integration: clear the published texture here, on the render
	# thread and ordered before this frame's write (replaces the upstream
	# pre-draw hook; see _clear_published).
	_clear_published()
	if intensity <= 0.0:
		# Keeps this view's materials from reading an earlier view's result.
		return
	var buffers: RenderSceneBuffersRD = render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	var scene_data: RenderSceneData = render_data.get_render_scene_data()
	if buffers == null or scene_data == null:
		return
	var size: Vector2i = buffers.get_internal_size()
	# The prepass normals only exist in Forward+.
	if size.x < 2 or size.y < 2 or not buffers.has_texture(&"forward_clustered", &"normal_roughness"):
		return
	if not _pipelines.has("cortao_main"):
		return
	_ensure_textures(buffers, size)
	if apply_mode == ApplyMode.MATERIALS:
		_ensure_shared(size)

	var projection: Projection = scene_data.get_cam_projection()
	_read_projection(projection, size)

	var packed_data: RID = buffers.get_texture(CONTEXT, &"packed_data")
	var normal_texture: RID = buffers.get_texture(&"forward_clustered", &"normal_roughness")
	var ao: RID = buffers.get_texture(CONTEXT, &"ao")
	var ao_pong: RID = buffers.get_texture(CONTEXT, &"ao_pong")
	if not _lut_textures.has(ray_count):
		push_error("CORTAO: no occluder lookup table for %d rays." % ray_count)
		return
	_dispatch("cortao_prepass", [
		_tex(0, buffers.get_depth_layer(0, false)),
		_tex(1, normal_texture),
		_image(2, buffers.get_texture_slice(CONTEXT, &"packed_data", 0, 0, 1, 1)),
		_image(3, buffers.get_texture_slice(CONTEXT, &"packed_data", 0, 1, 1, 1)),
		_image(4, buffers.get_texture_slice(CONTEXT, &"packed_data", 0, 2, 1, 1)),
		_image(5, buffers.get_texture_slice(CONTEXT, &"packed_data", 0, 3, 1, 1)),
		_image(6, buffers.get_texture_slice(CONTEXT, &"packed_data", 0, 4, 1, 1)),
	], _push([
		_packed_resolution(size), _depth_scale, _depth_offset, _random_seed_value(),
		MIP_COUNT, 0, 0, 0,
	]), size)

	_dispatch("cortao_main", [
		_sampled_with(0, _sampler_border, packed_data),
		_tex(1, normal_texture),
		_sampled_with(2, _sampler_clamp, _lut_textures[ray_count]),
		_image(5, ao),
	], _push([
		_packed_resolution(size), _random_seed_value(), _normal_bias, max_radius,
		_unproject_params.x, _unproject_params.y, _unproject_params.z, _unproject_params.w,
		_projection_params.x, _projection_params.y, _projection_params.z, _projection_params.w,
		_max_apparent_coefficient, _main_mip_bias, 1.0 / max_slope_compensation, backface_threshold,
		backface_boost, 0, 0, 0,
	]), size)

	# Filter pass(es): each pass is a sparse edge-aware bilateral blur; extra
	# passes widen the effective kernel. Intermediate results ping-pong
	# between ao/ao_pong; the LAST pass always writes the consumer target
	# (the shared texture in Materials mode, ao_pong for the apply pass).
	# Intensity applies only on the final pass (pow would compound).
	var consumer: RID = _shared if apply_mode == ApplyMode.MATERIALS else ao_pong
	var source: RID = ao
	for p: int in maxi(1, denoise_passes):
		var final_pass: bool = p == maxi(1, denoise_passes) - 1
		var dst: RID = consumer if final_pass else (ao_pong if source == ao else ao)
		_dispatch("cortao_filter", [
			_sampled_with(0, _sampler_border, packed_data),
			_sampled_with(1, _sampler_border, source),
			_image(3, dst),
		], _push([
			_packed_resolution(size), filter_depth_sensitivity, filter_normal_sensitivity, 0,
			intensity if final_pass else 1.0, 0.0, 0.0, 0.0,
		]), size)
		source = dst

	if apply_mode == ApplyMode.MULTIPLY:
		_dispatch("cortao_apply", [
			_image(0, buffers.get_color_layer(0, false)),
			_sampled_with(1, _sampler_border, source),
			_tex(2, buffers.get_depth_layer(0, false)),
		], _push([size.x, size.y, 0.0, 0.0]), size)
	elif _shared == _published:
		_dirty = true

	debug_textures = {&"packed_data": packed_data, &"ao": ao, &"output": source}


# Per-frame projection-derived constants (render thread; these mirror CORTAO
# v1.0.3's parameter maths).
var _unproject_params := Vector4.ZERO
var _projection_params := Vector4.ZERO
var _max_apparent_coefficient: float = 0.0
var _depth_scale: float = 0.0
var _depth_offset: float = 0.0
var _main_mip_bias: float = 0.0
var _normal_bias: float = 0.0


func _read_projection(projection: Projection, size: Vector2i) -> void:
	# Godot's Projection stores the matrix transposed: .x/.y/.z/.w are the
	# matrix COLUMNS. mRC (row R, column C) therefore lives at
	# column[R]... careful: mRC = (column C)[R]:
	#   m00 = x.x  m01 = y.x  m02 = z.x  m03 = w.x
	#   m10 = x.y  m11 = y.y  m12 = z.y  m13 = w.y
	#   m20 = x.z  m21 = y.z  m22 = z.z  m23 = w.z
	#   m30 = x.w  m31 = y.w  m32 = z.w  m33 = w.w
	var a: float = projection.x.x  # m00
	var c: float = projection.y.y  # m11; its sign decides flipY
	var b: float = projection.x.z  # m20 (off-center X)
	var d: float = projection.y.z  # m21 (off-center Y)
	var e: float = projection.z.z  # m22
	var f: float = projection.w.z  # m23
	var inverse: Projection = projection.inverse()
	var inv_x: float = inverse.x.x
	var inv_y: float = inverse.y.y
	var inv_offset_x: float = inverse.x.w  # m30
	var inv_offset_y: float = inverse.y.w  # m31

	# Godot's Forward+ depth is reverse-Z: ndc.z = (e*z + f)/(-z) maps the
	# near plane to 1.0 and the far plane to 0.0. CORTAO's nearPlane/farPlane
	# are named along the DEPTH axis, so nearPlane = value at depth 0 (far
	# distance) and farPlane = value at depth 1 (near distance).
	var depth0: float = f / e  # depth-0 distance (the far plane)
	var depth1: float = f / (e + 1.0)  # depth-1 distance (the near plane)
	if is_inf(depth0):
		# Infinite depth-0 plane.
		_depth_scale = -1.0 / depth1
		_depth_offset = 1.0 / depth1
	elif is_inf(depth1):
		# Infinite depth-1 plane.
		_depth_scale = 1.0 / depth0
		_depth_offset = 0.0
	else:
		_depth_scale = (depth0 - depth1) / (depth0 * depth1)
		_depth_offset = 1.0 / depth0

	# CORTAO assumes NDC Y matches texture Y (Vulkan/DirectX differ); Godot
	# bakes the Vulkan Y flip into its projection, so the matrix's Y sign
	# selects the formula variant.
	var flip_y: bool = c > 0.0
	if flip_y:
		_unproject_params = Vector4(2.0 * inv_x, -2.0 * inv_y, -inv_x + inv_offset_x, inv_y + inv_offset_y)
		_projection_params = Vector4(0.5 * a, -0.5 * c, -0.5 + 0.5 * b, -0.5 - 0.5 * d)
	else:
		_unproject_params = Vector4(2.0 * inv_x, 2.0 * inv_y, -inv_x + inv_offset_x, -inv_y + inv_offset_y)
		_projection_params = Vector4(0.5 * a, 0.5 * c, -0.5 + 0.5 * b, -0.5 + 0.5 * d)

	# Magnitude-only uses must not see the (possibly negative) flipped Y.
	var inv_y_abs: float = absf(inv_y)
	var max_apparent: float = inv_y_abs * max_screenspace_radius_height_ratio * 2.0
	_max_apparent_coefficient = max_apparent / sqrt(max_apparent * max_apparent + 1.0)
	_main_mip_bias = log(absf(c) * float(size.y) * 0.5) / log(2.0) + mip_bias
	_normal_bias = inv_x / float(size.x) * sqrt(2.0)


func _packed_resolution(size: Vector2i) -> int:
	return (size.x & 0xFFFF) | ((size.y & 0xFFFF) << 16)


func _random_seed_value() -> int:
	if temporal_noise:
		return (Engine.get_frames_drawn() * 1103515245 + 12345) & 0x7FFFFFFF
	return 0


func _ensure_textures(buffers: RenderSceneBuffersRD, size: Vector2i) -> void:
	if buffers.has_texture(CONTEXT, &"packed_data") \
			and buffers.get_texture_slice_size(CONTEXT, &"packed_data", 0) == size:
		return
	buffers.clear_context(CONTEXT)
	var usage: int = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	_create_texture(buffers, &"packed_data", RenderingDevice.DATA_FORMAT_R32_UINT, usage, size, MIP_COUNT)
	for texture_name: StringName in [&"ao", &"ao_pong"]:
		_create_texture(buffers, texture_name, RenderingDevice.DATA_FORMAT_R8_UNORM, usage, size, 1)


## create_texture gained a required `discardable` argument in 4.4 (4.3 has
## nine params). callv keeps one code path working on both without a hard
## version check in the call site.
func _create_texture(buffers: RenderSceneBuffersRD, texture_name: StringName,
		format: int, usage: int, size: Vector2i, mipmaps: int) -> void:
	var args: Array = [CONTEXT, texture_name, format, usage,
			RenderingDevice.TEXTURE_SAMPLES_1, size, 1, mipmaps, true]
	var version: Dictionary = Engine.get_version_info()
	if version["major"] > 4 or (version["major"] == 4 and version["minor"] >= 4):
		args.append(false)
	buffers.callv(&"create_texture", args)


# --- Shared texture for MATERIALS mode (adapted from ao/xegtao) --------------


## Grows the shared texture to fit a view. Until the new one is published
## between frames, the materials read the old one, cleared.
static func _ensure_shared(size: Vector2i) -> void:
	if _shared.is_valid() and size.x <= _shared_size.x and size.y <= _shared_size.y:
		return
	var rd: RenderingDevice = RenderingServer.get_rendering_device()
	if _shared != _published:
		# Never published, so nothing reads it.
		rd.free_rid(_shared)
	_shared_size = size.max(_shared_size)
	var format := RDTextureFormat.new()
	format.format = RenderingDevice.DATA_FORMAT_R8_UNORM
	format.width = _shared_size.x
	format.height = _shared_size.y
	format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
			| RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT \
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	_shared = rd.texture_create(format, RDTextureView.new())
	rd.texture_clear(_shared, Color.WHITE, 0, 1, 0, 1)
	if _published.is_valid():
		# The views left this frame would read an earlier view's result.
		rd.texture_clear(_published, Color.WHITE, 0, 1, 0, 1)
	if not _publish_queued:
		_publish_queued = true
		# Publish on the MAIN thread: global_shader_parameter_set() called on
		# the render thread does not propagate to material bindings.
		_publish.call_deferred()


## Main thread: points the materials at the grown texture. Must run on the
## main thread — a global_shader_parameter_set() issued on the render thread
## does not propagate to material bindings.
static func _publish() -> void:
	_publish_queued = false
	if _shared == _published:
		return
	if not ProjectSettings.has_setting("shader_globals/" + GLOBAL_TEXTURE):
		push_warning("CORTAO: the shader global `cortao_texture` is missing.")
		return
	if _texture == null:
		_texture = Texture2DRD.new()
	# Replaces the texture under the materials, which frees their view of the old one.
	_texture.texture_rd_rid = _shared
	RenderingServer.global_shader_parameter_set(GLOBAL_TEXTURE, _texture)
	if _published.is_valid():
		RenderingServer.get_rendering_device().free_rid(_published)
	_published = _shared
	# It holds the last view's result.
	_dirty = true


## Render thread: whitens the texture the materials read, unless it's clean.
## AO demo integration: this runs at the START of the effect's own render
## callback (see _render_callback) instead of in a pre-draw hook — a queued
## pre-draw clear can execute on the render thread AFTER the effect's write
## and BEFORE the materials read, wiping the result every frame.
static func _clear_published() -> void:
	if _dirty:
		RenderingServer.get_rendering_device().texture_clear(_published, Color.WHITE, 0, 1, 0, 1)
		_dirty = false


## Render thread: frees an effect's resources, and the shared texture with
## the last effect.
static func _release(rids: Array) -> void:
	var rd: RenderingDevice = RenderingServer.get_rendering_device()
	for rid: RID in rids:
		if rid.is_valid():
			rd.free_rid(rid)
	_instances -= 1
	if _instances > 0:
		return
	if _texture != null:
		# Hand the materials the default before freeing what they read.
		if ProjectSettings.has_setting("shader_globals/" + GLOBAL_TEXTURE):
			RenderingServer.global_shader_parameter_set(GLOBAL_TEXTURE, _white)
		_texture = null
	if _shared != _published:
		rd.free_rid(_shared)
	if _published.is_valid():
		rd.free_rid(_published)
	_shared = RID()
	_shared_size = Vector2i.ZERO
	_published = RID()
	_dirty = false


# --- Dispatch helpers (render thread) ---------------------------------------


func _dispatch(shader_name: String, uniforms: Array, push_constant: PackedByteArray, size: Vector2i) -> void:
	var workgroups := Vector2i(8, 8)
	if shader_name == "cortao_main":
		workgroups = Vector2i(16, 16)
	var list: int = _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipelines[shader_name])
	_rd.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(_shaders[shader_name], 0, uniforms), 0)
	_rd.compute_list_set_push_constant(list, push_constant, push_constant.size())
	_rd.compute_list_dispatch(list, (size.x + workgroups.x - 1) / workgroups.x, (size.y + workgroups.y - 1) / workgroups.y, 1)
	_rd.compute_list_end()


func _tex(binding: int, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_TEXTURE
	uniform.binding = binding
	uniform.add_id(texture)
	return uniform


func _sampled_with(binding: int, sampler: RID, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	uniform.binding = binding
	uniform.add_id(sampler)
	uniform.add_id(texture)
	return uniform


func _image(binding: int, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uniform.binding = binding
	uniform.add_id(texture)
	return uniform


## std430 push constant data: ints and floats. Godot requires the supplied
## size to EQUAL the shader's push block exactly (it errors on extra padding).
func _push(values: Array) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(values.size() * 4)
	for i: int in values.size():
		if values[i] is int:
			bytes.encode_s32(i * 4, values[i])
		else:
			bytes.encode_float(i * 4, values[i])
	return bytes
