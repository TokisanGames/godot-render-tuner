class_name GRTEffects
extends Node
## Owns effect-family selection and per-mode settings. Built-in SSAO is handled
## directly through the Environment; XeGTAO / CORTAO are self-contained modules
## probed from res://addons/render_tuner/modules/... (see design_notes.md) and
## only appear in the UI when their scripts exist.
##
## This is deliberately separate from GRTSceneToggles: toggles are diagnostic
## scene views, while this class drives renderer effects.

signal mode_changed(mode: int)
signal mode_settings_changed(mode: int)
## Emitted once after restore() has applied everything, so UI widgets can
## re-read the live state.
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
## The environment adoption() last read. A host that swaps its environment at
## startup (some hosts rebuild their WorldEnvironment while booting) is
## re-read once the new resource appears, as long as the user has not
## configured anything yet.
var _adopted_env: Environment
## True once a saved grt_config.ini has been restored: saved config always
## wins over whatever the host environment happens to contain.
var _config_loaded: bool = false
## True once the user changes a mode or setting: stop mirroring the host.
var _user_modified: bool = false
## True while restore() loads the saved state: boot must not look like a user
## edit, or the boot applier would rewrite grt_config.ini and replace a saved
## mode whose optional module is currently deleted with the fallback mode.
var _restoring: bool = false
var _env: Environment
var _camera: Camera3D
var _modules: Dictionary = {}  # Mode -> module instance
var _settings: Dictionary = {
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


func _ready() -> void:
	_detect_modules()


## Re-points the effects at the host's environment and the camera that renders
## the tuned view. A host that swaps either loses neither the active mode nor
## the camera it is attached to.
func configure(env: Environment, camera: Camera3D) -> void:
	var env_changed: bool = _env != null and env != _env
	# A freed camera counts as changed too. A freed Object compares equal to
	# null in Variant comparisons, so the freed reference is normalized first:
	# without this, handing the effects back after the session's fly camera
	# was freed looked like a no-op and the active module effect stayed
	# attached only to the dead camera (AO toggling with the overlay).
	var cam_changed: bool = camera != (_camera if is_instance_valid(_camera) else null)
	_env = env
	_camera = camera
	GRTLog.debug("effects configure: env=%s camera=%s changed=%s" % [env, camera, cam_changed])
	# Read the scene's existing AO state before any saved config is restored. A
	# host game that already has SSAO on keeps its mode and values instead of
	# GRT forcing its own defaults onto the environment. A host may also swap
	# its environment shortly after startup, so re-read while nothing has been
	# restored or edited yet.
	if env != _adopted_env and not _config_loaded and not _user_modified:
		_adopt_environment_ssao()
	if env_changed and (_config_loaded or _user_modified):
		# Replay the active mode onto the replacement environment (only once
		# the user or a saved config actually chose it).
		match _mode:
			Mode.SSAO:
				_apply_ssao_settings()
			_:
				if _env != null:
					_env.ssao_enabled = false
	if cam_changed and _modules.has(_mode):
		# Re-attach the active module to the live camera. This is what makes a
		# saved module mode actually visible again after a scene change: the
		# effect used to stay attached to the previous scene's camera (or die
		# with it) while the panel kept reporting the mode as selected.
		_activate_module(_mode)


func _adopt_environment_ssao() -> void:
	_adopted_env = _env
	if _env == null:
		return
	for entry: Dictionary in SSAO_SCHEMA:
		var key: String = entry["key"]
		var value: Variant = _env.get("ssao_" + key)
		if value != null:
			_settings[Mode.SSAO][key] = value
	_mode = Mode.SSAO if bool(_env.get("ssao_enabled")) else Mode.DISABLED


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
	var module: Variant = module_script.new()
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
	if not _restoring:
		_user_modified = true

	match mode:
		Mode.DISABLED:
			if _env != null:
				_env.ssao_enabled = false
		Mode.SSAO:
			_apply_ssao_settings()
		_:
			if _env != null:
				_env.ssao_enabled = false
			_activate_module(mode)

	# Deactivate and detach any module effects that are not the new mode
	# (future proofing): an effect left in the compositor's array stays there
	# even while inactive.
	for other: int in _modules:
		if other != mode:
			_detach_module(other)

	if not _restoring:
		mode_changed.emit(mode)


## Activates a module effect: attaches it to the camera's Compositor, applies
## the mode's stored settings, then enables it.
func _activate_module(mode: int) -> void:
	GRTLog.debug("effects activate module: mode=%d camera=%s" % [mode, _camera])
	var module: Variant = _modules.get(mode)
	if module == null:
		return
	var compositor: Compositor = _ensure_compositor()
	if compositor != null:
		# Engine array properties return copies; mutate then assign back.
		var effects: Array[CompositorEffect] = compositor.compositor_effects
		if not effects.has(module):
			effects.append(module)
			compositor.compositor_effects = effects
	_apply_module_settings(mode)
	module.set_active(true)


## Detaches a module effect from the camera's Compositor and deactivates it,
## so a switched-away mode leaves nothing behind in the compositor array.
func _detach_module(mode: int) -> void:
	var module: Variant = _modules.get(mode)
	if module == null:
		return
	if _camera != null and is_instance_valid(_camera) \
			and _camera.compositor != null:
		var compositor: Compositor = _camera.compositor
		var effects: Array[CompositorEffect] = compositor.compositor_effects
		var index: int = effects.find(module)
		if index >= 0:
			effects.remove_at(index)
			compositor.compositor_effects = effects
	if module.has_method("set_active"):
		module.set_active(false)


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
	var module: Variant = _modules.get(mode)
	if module != null and mode_settings.is_empty():
		for entry: Dictionary in get_mode_schema(mode):
			mode_settings[entry["key"]] = entry.get("default")
	for key: String in mode_settings:
		if module.has_method("apply_setting"):
			module.apply_setting(key, mode_settings[key])


func get_mode_hint(mode: int) -> String:
	var module: Variant = _modules.get(mode)
	if module != null and module.has_method("get_hint"):
		return module.get_hint()
	return ""


func get_mode_schema(mode: int) -> Array:
	match mode:
		Mode.SSAO:
			return SSAO_SCHEMA
		_:
			var module: Variant = _modules.get(mode)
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
	if not _restoring:
		_user_modified = true
	if mode == _mode:
		_apply_setting_live(mode, key, value)


func _apply_setting_live(mode: int, key: String, value: Variant) -> void:
	match mode:
		Mode.SSAO:
			if _env != null:
				_env.set("ssao_" + key, value)
		_:
			var module: Variant = _modules.get(mode)
			if module != null and module.has_method("apply_setting"):
				module.apply_setting(key, value)
	if not _restoring:
		mode_settings_changed.emit(mode)


func _apply_ssao_settings() -> void:
	if _env == null:
		return
	_env.ssao_enabled = true
	for key: String in _settings[Mode.SSAO]:
		_env.set("ssao_" + key, _settings[Mode.SSAO][key])


# --- Persistence (grt_config.ini) ------------------------------------------


## Snapshot of the active mode and every mode's settings, for persistence.
## Scene toggles are serialized by GRTSceneToggles and merged into the same
## "ao" dict by GRTAutoload.save_settings(), keeping the ini shape unchanged.
func serialize() -> Dictionary:
	var modes: Dictionary = {}
	for mode: int in _settings:
		modes[str(mode)] = _settings[mode].duplicate()
	return {
		"mode": _mode,
		"settings": modes,
	}


## Restores a snapshot. Settings for modes whose module is missing are still
## stored but silently inert (no warning — the module may simply not be
## running); a saved mode is only activated if it is available. A "toggles" key
## in the same dict (the pre-split shape) is ignored here.
func restore(data: Dictionary) -> void:
	_restoring = true
	_config_loaded = true
	var modes: Dictionary = data.get("settings", {})
	for mode_key: String in modes:
		var mode := int(mode_key)
		var mode_settings: Dictionary = modes[mode_key]
		for key: String in mode_settings:
			apply_setting(mode, key, mode_settings[key])
	var saved_mode: int = int(data.get("mode", Mode.DISABLED))
	if available_modes.has(saved_mode):
		set_mode(saved_mode)
	_restoring = false
	state_restored.emit()


# --- Godot 4.8 multi-bounce AO (project setting, restart required) ---------


static func multi_bounce_supported() -> bool:
	var version: Dictionary = Engine.get_version_info()
	return version["major"] > 4 or (version["major"] == 4 and version["minor"] >= 8)


func is_multi_bounce_enabled() -> bool:
	return ProjectSettings.get_setting(MULTI_BOUNCE_SETTING, false)


func set_multi_bounce_enabled(enabled: bool) -> void:
	ProjectSettings.set_setting(MULTI_BOUNCE_SETTING, enabled)
	ProjectSettings.save()
