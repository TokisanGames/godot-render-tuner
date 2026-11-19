class_name GRTRenderOptions
extends Node
## Version-gated rendering options outside the AO modes: anti-aliasing
## (MSAA / FXAA / SMAA / TAA / debanding), SSIL, screen-space reflections and
## Godot 4.8's contact shadows. Uses the same schema/get/set contract as the
## AO modules so the panel renders every section with the same row builders.
##
## Feature presence is decided by runtime introspection (ClassDB), so Godot
## 4.7 only shows what exists and 4.8 gains SMAA, debanding and contact
## shadows automatically.

signal settings_changed
## Emitted once after restore() has applied every saved value, so UI widgets
## can re-read the live state.
signal state_restored

var _viewport: Viewport
var _env: Environment
var _sun: DirectionalLight3D

var _has_smaa: bool = false
var _has_debanding: bool = false
var _has_contact_shadows: bool = false

var _aa_schema: Array = []
var _ssil_schema: Array = []
var _ssr_schema: Array = []
var _contact_schema: Array = []
var _quality_schema: Array = []
## Live state for the built-in effects' render cost (see set_quality).
var _quality_state: Dictionary = {}
## True while restore() loads saved state, so a boot restore does not look
## like a user edit to the tuner session save-on-change wiring.
var _restoring: bool = false
## Quality state is global renderer state with no getter, so seed it from
## ProjectSettings once. Later configure() calls only re-point the providers;
## otherwise a scene change would discard the user's quality tuning.
var _seeded: bool = false
## True after the first configure(); later configure() calls with a different
## environment/sun are host swaps that replay the applied values below.
var _configured: bool = false
## Last values written to the environment ("ssil_*"/"ssr_*") and the sun
## ("shadow_contact_shadows_*"), replayed onto a replacement when the host
## swaps its WorldEnvironment or light after startup.
var _env_values: Dictionary = {}
var _contact_values: Dictionary = {}


func configure(viewport: Viewport, env: Environment, sun: DirectionalLight3D) -> void:
	var env_changed: bool = _env != null and env != _env
	var sun_gone: bool = _sun != null and not is_instance_valid(_sun)
	var sun_changed: bool = sun_gone or (_sun != null and sun != _sun)
	_viewport = viewport
	_env = env
	_sun = sun if is_instance_valid(sun) else null
	_detect_features()
	_build_schemas()
	if not _seeded:
		_seeded = true
		_seed_quality_state()
	if _configured and env_changed:
		# Replay what was applied to the previous environment onto the
		# replacement, so a host swap does not silently drop the tuning.
		if _env != null:
			for path: String in _env_values:
				_env.set(path, _env_values[path])
	if _configured and sun_changed and _sun != null:
		for key: String in _contact_values:
			_sun.set("shadow_contact_shadows_" + key, _contact_values[key])
	_configured = true


func _detect_features() -> void:
	# Viewport.ScreenSpaceAA: DISABLED(0), FXAA(1), and SMAA(2) on 4.8+.
	var ssaa: Array = ClassDB.class_get_enum_constants("Viewport", "ScreenSpaceAA")
	_has_smaa = ssaa.has("SCREEN_SPACE_AA_SMAA")
	_has_debanding = _has_property("Viewport", "use_debanding")
	# Contact shadows live on the Light3D base class in 4.8+.
	_has_contact_shadows = _has_property("Light3D", "shadow_contact_shadows_allow")


func _has_property(type_name: String, property: String) -> bool:
	for property_info: Dictionary in ClassDB.class_get_property_list(type_name, true):
		if property_info["name"] == property:
			return true
	return false


func _build_schemas() -> void:
	var aa_options: Array = ["Off", "FXAA"]
	var aa_values: Array = [0, 1]  # SCREEN_SPACE_AA_DISABLED, SCREEN_SPACE_AA_FXAA
	if _has_smaa:
		aa_options.append("SMAA")
		aa_values.append(2)  # SCREEN_SPACE_AA_SMAA
	_aa_schema = [
		{"key": "use_taa", "label": "TAA", "type": "bool", "default": false},
		{"key": "msaa_3d", "label": "MSAA (3D)", "type": "enum",
			"options": ["Off", "2×", "4×", "8×"], "values": [0, 1, 2, 3], "default": 0},
		{"key": "screen_space_aa", "label": "Screen-space AA", "type": "enum",
			"options": aa_options, "values": aa_values, "default": 0},
	]
	if _has_debanding:
		_aa_schema.append({"key": "use_debanding", "label": "Debanding", "type": "bool", "default": false})

	# SSIL: environment look params + the live render-cost settings (applied
	# through RenderingServer.environment_set_ssil_quality — no restart).
	_ssil_schema = [
		{"key": "enabled", "label": "Enabled", "type": "bool", "default": false},
		{"key": "quality", "label": "Quality", "type": "enum",
			"options": ["Very Low", "Low", "Medium", "High", "Ultra"],
			"values": [0, 1, 2, 3, 4], "default": 2},
		{"key": "half_size", "label": "Half Size", "type": "bool", "default": true},
		{"key": "blur_passes", "label": "Blur Passes", "type": "int",
			"min": 0, "max": 6, "default": 4},
		{"key": "adaptive_target", "label": "Adaptive Target", "type": "float",
			"min": 0.0, "max": 1.0, "step": 0.01, "default": 0.5},
		{"key": "fadeout_from", "label": "Fade In (m)", "type": "float",
			"min": 0.0, "max": 500.0, "step": 1.0, "default": 50.0},
		{"key": "fadeout_to", "label": "Fade Out (m)", "type": "float",
			"min": 0.0, "max": 1000.0, "step": 1.0, "default": 300.0},
		{"key": "radius", "label": "Radius", "type": "float",
			"min": 0.01, "max": 8.0, "step": 0.01, "default": 5.0},
		{"key": "intensity", "label": "Intensity", "type": "float",
			"min": 0.0, "max": 16.0, "step": 0.01, "default": 1.0},
		{"key": "sharpness", "label": "Sharpness", "type": "float",
			"min": 0.0, "max": 1.0, "step": 0.01, "default": 0.98},
		{"key": "normal_rejection", "label": "Normal Rejection", "type": "float",
			"min": 0.0, "max": 1.0, "step": 0.01, "default": 1.0},
	]

	_ssr_schema = [
		{"key": "enabled", "label": "Enabled", "type": "bool", "default": false},
		{"key": "max_steps", "label": "Max Steps", "type": "int",
			"min": 1, "max": 256, "default": 56},
		{"key": "fade_in", "label": "Fade In", "type": "float",
			"min": 0.0, "max": 1.0, "step": 0.01, "default": 0.15},
		{"key": "fade_out", "label": "Fade Out", "type": "float",
			"min": 0.0, "max": 1.0, "step": 0.01, "default": 1.0},
		{"key": "depth_tolerance", "label": "Depth Tolerance", "type": "float",
			"min": 0.0, "max": 1.0, "step": 0.01, "default": 0.2},
	]

	if _has_contact_shadows and _sun != null:
		# Defaults come from the engine (the light is untouched at startup).
		_contact_schema = [
			{"key": "allow", "label": "Enabled", "type": "bool",
				"default": _sun.get("shadow_contact_shadows_allow")},
			{"key": "blur", "label": "Blur", "type": "float",
				"min": 0.0, "max": 8.0, "step": 0.01,
				"default": float(_sun.get("shadow_contact_shadows_blur"))},
		]

	# SSAO's live render-cost settings (RenderingServer.environment_set_ssao_quality).
	_quality_schema = [
		{"key": "ssao_quality", "label": "Quality", "type": "enum",
			"options": ["Very Low", "Low", "Medium", "High", "Ultra"],
			"values": [0, 1, 2, 3, 4], "default": 2},
		{"key": "ssao_half_size", "label": "Half Size", "type": "bool", "default": true},
		{"key": "ssao_blur_passes", "label": "Blur Passes", "type": "int",
			"min": 0, "max": 6, "default": 2},
		{"key": "ssao_adaptive_target", "label": "Adaptive Target", "type": "float",
			"min": 0.0, "max": 1.0, "step": 0.01, "default": 0.5},
		{"key": "ssao_fadeout_from", "label": "Fade In (m)", "type": "float",
			"min": 0.0, "max": 500.0, "step": 1.0, "default": 50.0},
		{"key": "ssao_fadeout_to", "label": "Fade Out (m)", "type": "float",
			"min": 0.0, "max": 1000.0, "step": 1.0, "default": 300.0},
	]


## Seeds the one state we cannot read back at runtime. The AA/SSIL/SSR/
## contact rows read the viewport/environment/light live, so a host's existing
## settings show up in the panel without any adoption step; the global quality
## values live only in ProjectSettings.
func _seed_quality_state() -> void:
	_quality_state = {
		"ssao_quality": ProjectSettings.get_setting("rendering/environment/ssao/quality", 2),
		"ssao_half_size": ProjectSettings.get_setting("rendering/environment/ssao/half_size", true),
		"ssao_blur_passes": ProjectSettings.get_setting("rendering/environment/ssao/blur_passes", 2),
		"ssao_adaptive_target": ProjectSettings.get_setting("rendering/environment/ssao/adaptive_target", 0.5),
		"ssao_fadeout_from": ProjectSettings.get_setting("rendering/environment/ssao/fadeout_from", 50.0),
		"ssao_fadeout_to": ProjectSettings.get_setting("rendering/environment/ssao/fadeout_to", 300.0),
		"ssil_quality": ProjectSettings.get_setting("rendering/environment/ssil/quality", 2),
		"ssil_half_size": ProjectSettings.get_setting("rendering/environment/ssil/half_size", true),
		"ssil_blur_passes": ProjectSettings.get_setting("rendering/environment/ssil/blur_passes", 4),
		"ssil_adaptive_target": ProjectSettings.get_setting("rendering/environment/ssil/adaptive_target", 0.5),
		"ssil_fadeout_from": ProjectSettings.get_setting("rendering/environment/ssil/fadeout_from", 50.0),
		"ssil_fadeout_to": ProjectSettings.get_setting("rendering/environment/ssil/fadeout_to", 300.0),
	}


func has_section(section: String) -> bool:
	match section:
		"aa":
			return _aa_schema.size() > 0
		"ssil":
			return _ssil_schema.size() > 0
		"ssr":
			return _ssr_schema.size() > 0
		"contact":
			return _contact_schema.size() > 0
		"quality":
			return _quality_schema.size() > 0
	return false


func get_section_schema(section: String) -> Array:
	match section:
		"aa":
			return _aa_schema
		"ssil":
			return _ssil_schema
		"ssr":
			return _ssr_schema
		"contact":
			return _contact_schema
		"quality":
			return _quality_schema
	return []


func get_aa(key: String) -> Variant:
	if _viewport == null:
		return null
	match key:
		"msaa_3d":
			return int(_viewport.msaa_3d)
		"screen_space_aa":
			return int(_viewport.screen_space_aa)
		"use_taa":
			return _viewport.use_taa
		"use_debanding":
			return _viewport.get("use_debanding")
	return null


func set_aa(key: String, value: Variant) -> void:
	if _viewport == null:
		return
	match key:
		"msaa_3d":
			_viewport.msaa_3d = int(value)
		"screen_space_aa":
			_viewport.screen_space_aa = int(value)
		"use_taa":
			_viewport.use_taa = bool(value)
		"use_debanding":
			_viewport.set("use_debanding", value)
	if not _restoring:
		settings_changed.emit()


## SSIL section routing: the "quality"-style keys are the live render-cost
## settings (see set_quality); everything else is an Environment property.
const SSIL_QUALITY_KEYS := ["quality", "half_size", "blur_passes",
	"adaptive_target", "fadeout_from", "fadeout_to"]


func get_ssil(key: String) -> Variant:
	if SSIL_QUALITY_KEYS.has(key):
		return get_quality("ssil_" + key)
	if _env == null:
		return null
	return _env.get("ssil_" + key)


func set_ssil(key: String, value: Variant) -> void:
	if SSIL_QUALITY_KEYS.has(key):
		set_quality("ssil_" + key, value)
		return
	if _env == null:
		return
	_env.set("ssil_" + key, value)
	_env_values["ssil_" + key] = value
	if not _restoring:
		settings_changed.emit()


func get_ssr(key: String) -> Variant:
	if _env == null:
		return null
	return _env.get("ssr_" + key)


func set_ssr(key: String, value: Variant) -> void:
	if _env == null:
		return
	_env.set("ssr_" + key, value)
	_env_values["ssr_" + key] = value
	if not _restoring:
		settings_changed.emit()


func get_contact(key: String) -> Variant:
	if not is_instance_valid(_sun):
		return null
	return _sun.get("shadow_contact_shadows_" + key)


func set_contact(key: String, value: Variant) -> void:
	if not is_instance_valid(_sun):
		return
	_sun.set("shadow_contact_shadows_" + key, value)
	_contact_values[key] = value
	if not _restoring:
		settings_changed.emit()


func get_quality(key: String) -> Variant:
	return _quality_state.get(key)


func set_quality(key: String, value: Variant) -> void:
	_quality_state[key] = value
	RenderingServer.environment_set_ssao_quality(
		int(_quality_state["ssao_quality"]), bool(_quality_state["ssao_half_size"]),
		float(_quality_state["ssao_adaptive_target"]), int(_quality_state["ssao_blur_passes"]),
		float(_quality_state["ssao_fadeout_from"]), float(_quality_state["ssao_fadeout_to"]))
	RenderingServer.environment_set_ssil_quality(
		int(_quality_state["ssil_quality"]), bool(_quality_state["ssil_half_size"]),
		float(_quality_state["ssil_adaptive_target"]), int(_quality_state["ssil_blur_passes"]),
		float(_quality_state["ssil_fadeout_from"]), float(_quality_state["ssil_fadeout_to"]))
	if not _restoring:
		settings_changed.emit()


# --- Generic section dispatch + persistence (grt_config.ini) ----------------


const SECTIONS := ["aa", "ssil", "ssr", "contact", "quality"]


func get_section_value(section: String, key: String) -> Variant:
	match section:
		"aa":
			return get_aa(key)
		"ssil":
			return get_ssil(key)
		"ssr":
			return get_ssr(key)
		"contact":
			return get_contact(key)
		"quality":
			return get_quality(key)
	return null


func set_section_value(section: String, key: String, value: Variant) -> void:
	match section:
		"aa":
			set_aa(key, value)
		"ssil":
			set_ssil(key, value)
		"ssr":
			set_ssr(key, value)
		"contact":
			set_contact(key, value)
		"quality":
			set_quality(key, value)


## Snapshot of every section's current values, for persistence.
func serialize() -> Dictionary:
	var out: Dictionary = {}
	for section: String in SECTIONS:
		var schema: Array = get_section_schema(section)
		if schema.is_empty():
			continue
		var values: Dictionary = {}
		for entry: Dictionary in schema:
			values[entry["key"]] = get_section_value(section, entry["key"])
		out[section] = values
	return out


## Restores a snapshot: applies every saved value through the same setters
## the panel uses.
func restore(data: Dictionary) -> void:
	_restoring = true
	for section: String in data:
		var values: Dictionary = data[section]
		for key: String in values:
			set_section_value(section, key, values[key])
	_restoring = false
	state_restored.emit()
