class_name GRTAOManager
extends Node
## Owns AO mode selection and per-mode settings, plus the demo's scene-level
## toggles (textures / lighting / sky). Built-in SSAO is handled directly;
## XeGTAO / CORTAO are self-contained modules probed from
## res://addons/render_tuner/modules/... (see design_notes.md) and only
## appear in the UI when their scripts exist.

signal mode_changed(mode: int)
signal mode_settings_changed(mode: int)
signal feature_state_changed
## Emitted once after restore() has applied everything (settings, mode and
## scene toggles) so UI widgets can re-read the live state.
signal state_restored

enum Mode { DISABLED, SSAO, XEGTAO, CORTAO }

const MODE_NAMES := {
	Mode.DISABLED: "Disabled",
	Mode.SSAO: "SSAO (built-in)",
	Mode.XEGTAO: "XeGTAO",
	Mode.CORTAO: "CORTAO",
}

const XEGTAO_SCRIPT := "res://addons/render_tuner/modules/xegtao/xe_gtao_effect.gd"
const CORTAO_SCRIPT := "res://addons/render_tuner/modules/cortao/cortao_effect.gd"
const MULTI_BOUNCE_SETTING := "rendering/lights_and_shadows/multi_bounce_occlusion/enabled"

# The Materials apply modes read these shader globals; they are declared in
# project.godot's [shader_globals] section so the RenderingServer loads them
# at startup (global_shader_parameter_add is editor-only).

## Mirrors Environment SSAO properties as "ssao_<key>".
const SSAO_SCHEMA := [
	{"key": "radius", "label": "Radius", "type": "float", "min": 0.01, "max": 8.0, "step": 0.01, "default": 1.0},
	{"key": "intensity", "label": "Intensity", "type": "float", "min": 0.0, "max": 8.0, "step": 0.01, "default": 2.0},
	{"key": "power", "label": "Power", "type": "float", "min": 0.01, "max": 8.0, "step": 0.01, "default": 1.5},
	{"key": "detail", "label": "Detail", "type": "float", "min": 0.0, "max": 1.0, "step": 0.01, "default": 0.5},
	{"key": "horizon", "label": "Horizon", "type": "float", "min": 0.001, "max": 1.0, "step": 0.001, "default": 0.06},
	{"key": "sharpness", "label": "Sharpness", "type": "float", "min": 0.0, "max": 1.0, "step": 0.01, "default": 0.98},
	{"key": "light_affect", "label": "Affect Direct Light", "type": "float", "min": 0.0, "max": 1.0, "step": 0.01, "default": 0.0},
	{"key": "ao_channel_affect", "label": "AO Channel Affect", "type": "float", "min": 0.0, "max": 1.0, "step": 0.01, "default": 0.0},
]

var available_modes: Array[int] = [Mode.DISABLED, Mode.SSAO]

var _mode: int = Mode.DISABLED
## True while restore() loads the saved state: boot must not look like a user
## edit, or GRTConfig would rewrite grt_config.ini and replace a saved mode
## whose optional module is currently deleted with the fallback mode.
var _restoring := false
var _env: Environment
var _lights: Array[Light3D] = []
var _level_root: Node
var _camera: Camera3D
var _modules := {}  # Mode -> module instance
var _settings := {
	Mode.SSAO: {
		"radius": 1.0,
		"intensity": 2.0,
		"power": 1.5,
		"detail": 0.5,
		"horizon": 0.06,
		"sharpness": 0.98,
		"light_affect": 0.0,
		"ao_channel_affect": 0.0,
	},
}

var _white_material: StandardMaterial3D
var _textures_saved := {}  # MeshInstance3D -> Array[Material]
var _textures_off := false
var _lighting_saved := {}  # Light3D -> energy
var _lighting_off := false
var _sky_saved := {}
var _sky_off := false


func _ready() -> void:
	_detect_modules()


func configure(env: Environment, lights: Array, level_root: Node, camera: Camera3D) -> void:
	_env = env
	_level_root = level_root
	_camera = camera
	_lights.assign(lights)
	_white_material = StandardMaterial3D.new()
	_white_material.albedo_color = Color(0.9, 0.9, 0.9)
	_white_material.roughness = 0.9


# --- Mode management -------------------------------------------------------


func _detect_modules() -> void:
	_try_module(Mode.XEGTAO, XEGTAO_SCRIPT)
	_try_module(Mode.CORTAO, CORTAO_SCRIPT)


func _try_module(mode: int, script_path: String) -> void:
	if available_modes.has(mode):
		return
	if not ResourceLoader.exists(script_path):
		return
	var module_script: GDScript = load(script_path)
	if module_script == null:
		return
	if module_script.get_instance_base_type() != &"CompositorEffect":
		push_warning("AO module %s does not extend CompositorEffect, ignoring." % script_path)
		return
	var module = module_script.new()
	_modules[mode] = module
	available_modes.append(mode)


func get_mode() -> int:
	return _mode


func get_mode_name(mode: int) -> String:
	return MODE_NAMES.get(mode, "Unknown")


func set_mode(mode: int) -> void:
	if not available_modes.has(mode):
		push_warning("AO mode not available: %d" % mode)
		return
	if mode == _mode:
		return
	_mode = mode

	# Deactivate any module effects that are not the new mode (future proofing).
	for other: int in _modules:
		if other != mode and _modules[other].has_method("set_active"):
			_modules[other].set_active(false)

	match mode:
		Mode.DISABLED:
			_env.ssao_enabled = false
		Mode.SSAO:
			_apply_ssao_settings()
		_:
			_env.ssao_enabled = false
			_activate_module(mode)

	if not _restoring:
		mode_changed.emit(mode)


## Activates a module effect: attaches it to the camera's Compositor, applies
## the mode's stored settings, then enables it.
func _activate_module(mode: int) -> void:
	var module = _modules.get(mode)
	if module == null:
		return
	var compositor := _ensure_compositor()
	if compositor != null:
		# Engine array properties return copies; mutate then assign back.
		var effects: Array[CompositorEffect] = compositor.compositor_effects
		if not effects.has(module):
			effects.append(module)
			compositor.compositor_effects = effects
	_apply_module_settings(mode)
	module.set_active(true)


func _ensure_compositor() -> Compositor:
	if _camera == null:
		return null
	if _camera.compositor == null:
		var compositor := Compositor.new()
		_camera.compositor = compositor
	return _camera.compositor


## Seeds and applies the stored per-mode settings from the module's schema.
func _apply_module_settings(mode: int) -> void:
	if not _settings.has(mode):
		_settings[mode] = {}
	var mode_settings: Dictionary = _settings[mode]
	var module = _modules.get(mode)
	if module != null and mode_settings.is_empty():
		for entry: Dictionary in get_mode_schema(mode):
			mode_settings[entry["key"]] = entry.get("default")
	for key: String in mode_settings:
		if module.has_method("apply_setting"):
			module.apply_setting(key, mode_settings[key])


func get_mode_hint(mode: int) -> String:
	var module = _modules.get(mode)
	if module != null and module.has_method("get_hint"):
		return module.get_hint()
	return ""


func get_mode_schema(mode: int) -> Array:
	match mode:
		Mode.SSAO:
			return SSAO_SCHEMA
		_:
			var module = _modules.get(mode)
			if module != null and module.has_method("get_schema"):
				return module.get_schema()
	return []


func get_setting(mode: int, key: String) -> Variant:
	var mode_settings: Dictionary = _settings.get(mode, {})
	return mode_settings.get(key)


func apply_setting(mode: int, key: String, value: Variant) -> void:
	if not _settings.has(mode):
		_settings[mode] = {}
	_settings[mode][key] = value
	if mode == _mode:
		_apply_setting_live(mode, key, value)


func _apply_setting_live(mode: int, key: String, value: Variant) -> void:
	match mode:
		Mode.SSAO:
			_env.set("ssao_" + key, value)
		_:
			var module = _modules.get(mode)
			if module != null and module.has_method("apply_setting"):
				module.apply_setting(key, value)
	if not _restoring:
		mode_settings_changed.emit(mode)


func _apply_ssao_settings() -> void:
	_env.ssao_enabled = true
	for key: String in _settings[Mode.SSAO]:
		_env.set("ssao_" + key, _settings[Mode.SSAO][key])


# --- Persistence (grt_config.ini) ------------------------------------------


## Snapshot of the active mode, every mode's settings and the scene toggles,
## for persistence.
func serialize() -> Dictionary:
	var modes := {}
	for mode: int in _settings:
		modes[str(mode)] = _settings[mode].duplicate()
	return {
		"mode": _mode,
		"settings": modes,
		"toggles": {
			"textures_off": is_textures_off(),
			"lighting_off": is_lighting_off(),
			"sky_off": is_sky_off(),
		},
	}


## Restores a snapshot. Settings for modes whose module is missing are still
## stored but silently inert (no warning — the module may simply not be
## running); a saved mode is only activated if it is available.
func restore(data: Dictionary) -> void:
	_restoring = true
	var modes: Dictionary = data.get("settings", {})
	for mode_key: String in modes:
		var mode := int(mode_key)
		var mode_settings: Dictionary = modes[mode_key]
		for key: String in mode_settings:
			apply_setting(mode, key, mode_settings[key])
	var saved_mode: int = int(data.get("mode", Mode.DISABLED))
	if available_modes.has(saved_mode):
		set_mode(saved_mode)
	var toggles: Dictionary = data.get("toggles", {})
	if toggles.has("textures_off"):
		set_textures_off(bool(toggles["textures_off"]))
	if toggles.has("lighting_off"):
		set_lighting_off(bool(toggles["lighting_off"]))
	if toggles.has("sky_off"):
		set_sky_off(bool(toggles["sky_off"]))
	_restoring = false
	state_restored.emit()


# --- Scene toggles ---------------------------------------------------------


func is_textures_off() -> bool:
	return _textures_off


func set_textures_off(off: bool) -> void:
	if off == _textures_off or _level_root == null:
		return
	_textures_off = off
	for node in _level_root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi.mesh == null:
			continue
		if not _textures_saved.has(mi):
			var saved: Array = []
			for i in mi.mesh.get_surface_count():
				saved.append(mi.get_surface_override_material(i))
			_textures_saved[mi] = saved
		for i in mi.mesh.get_surface_count():
			if off:
				mi.set_surface_override_material(i, _white_material)
			else:
				mi.set_surface_override_material(i, _textures_saved[mi][i])
	if not _restoring:
		feature_state_changed.emit()


func toggle_textures() -> void:
	set_textures_off(not _textures_off)


func is_lighting_off() -> bool:
	return _lighting_off


func set_lighting_off(off: bool) -> void:
	if off == _lighting_off:
		return
	_lighting_off = off
	for light in _lights:
		if not _lighting_saved.has(light):
			_lighting_saved[light] = light.light_energy
		light.light_energy = 0.0 if off else _lighting_saved[light]
	if not _restoring:
		feature_state_changed.emit()


func toggle_lighting() -> void:
	set_lighting_off(not _lighting_off)


func is_sky_off() -> bool:
	return _sky_off


func set_sky_off(off: bool) -> void:
	if off == _sky_off or _env == null:
		return
	_sky_off = off
	if off:
		if _sky_saved.is_empty():
			_sky_saved = {
				"background_mode": _env.background_mode,
				"background_color": _env.background_color,
				"ambient_light_source": _env.ambient_light_source,
				"ambient_light_color": _env.ambient_light_color,
				"ambient_light_energy": _env.ambient_light_energy,
				"reflected_light_source": _env.reflected_light_source,
			}
		_env.background_mode = Environment.BG_COLOR
		_env.background_color = Color(0.0, 0.0, 0.0)
		_env.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED
		_env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	else:
		for key: String in _sky_saved:
			_env.set(key, _sky_saved[key])
	if not _restoring:
		feature_state_changed.emit()


func toggle_sky() -> void:
	set_sky_off(not _sky_off)


# --- Godot 4.8 multi-bounce AO (project setting, restart required) ---------


static func multi_bounce_supported() -> bool:
	var version := Engine.get_version_info()
	return version["major"] > 4 or (version["major"] == 4 and version["minor"] >= 8)


func is_multi_bounce_enabled() -> bool:
	return ProjectSettings.get_setting(MULTI_BOUNCE_SETTING, false)


func set_multi_bounce_enabled(enabled: bool) -> void:
	ProjectSettings.set_setting(MULTI_BOUNCE_SETTING, enabled)
	ProjectSettings.save()
