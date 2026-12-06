class_name GRTSceneToggles
extends Node
## Scene-level comparison toggles for the tuner session: textures off (flat
## white materials), lighting off (every directional light zeroed) and sky off
## (a black background with ambient/reflections disabled). These are diagnostic
## views, not render settings: nothing here is a renderer property, so they
## live outside the effects model.
##
## The toggles are always applied to the whole game tree rather than the level
## root: hosts keep content outside the current scene (a player spawned by boot
## code, generated MultiMesh props, environments at the viewport level), and a
## Sky3D rig commonly has more than one directional light.

signal feature_state_changed
## Emitted after restore() has applied the saved toggles, so UI widgets can
## re-read the live state without a save-on-change signal.
signal state_restored

const TOGGLE_KEYS: Array[String] = ["textures_off", "lighting_off", "sky_off"]

var _env: Environment
var _lights: Array[Light3D] = []
var _level_root: Node

var _white_material: StandardMaterial3D
var _textures_saved: Dictionary = {}  # MeshInstance3D -> Array[Material]
var _multimesh_saved: Dictionary = {}  # Mesh (MultiMesh base) -> Array[Material]
var _textures_off: bool = false
var _lighting_saved: Dictionary = {}  # Light3D -> energy
var _lighting_off: bool = false
var _sky_saved: Dictionary = {}
var _sky_off: bool = false
## True while restore() loads saved state: applying it must not look like a
## user edit to the session's save-on-change wiring.
var _restoring: bool = false


## Re-points the toggles at the host's environment, lights and level root, and
## replays every active toggle onto a replacement. Called on first wiring and
## whenever a host swaps its scene content.
func configure(env: Environment, lights: Array,
		level_root: Node) -> void:
	var env_changed: bool = _env != null and env != _env
	var root_changed: bool = _level_root != null and level_root != _level_root
	_env = env
	_level_root = level_root
	_lights.assign(lights)
	GRTLog.debug("toggles configure: lights=%d env=%s" % [lights.size(), env])
	if _white_material == null:
		_white_material = StandardMaterial3D.new()
		_white_material.albedo_color = Color(0.9, 0.9, 0.9)
		_white_material.roughness = 0.9
	if env_changed and _sky_off:
		# Re-capture the replacement's sky state, then black it again.
		_sky_saved = {}
		_sky_off = false
		set_sky_off(true)
	if _lighting_off:
		# Zero any light that arrived with the re-point (a replacement sun).
		_apply_lighting_state()
	if root_changed and _textures_off:
		# New level: re-white its meshes (the old overrides died with them).
		_textures_saved = {}
		_textures_off = false
		set_textures_off(true)


# --- Persistence -----------------------------------------------------------


## Snapshot of the three toggles, for the ini's "ao" dict.
func serialize() -> Dictionary:
	return {
		"textures_off": is_textures_off(),
		"lighting_off": is_lighting_off(),
		"sky_off": is_sky_off(),
	}


## Restores a saved toggle snapshot. Missing keys leave the current state
## alone, matching the old manager's per-key restore.
func restore(data: Dictionary) -> void:
	_restoring = true
	if data.has("textures_off"):
		set_textures_off(bool(data["textures_off"]))
	if data.has("lighting_off"):
		set_lighting_off(bool(data["lighting_off"]))
	if data.has("sky_off"):
		set_sky_off(bool(data["sky_off"]))
	_restoring = false
	state_restored.emit()


# --- Textures --------------------------------------------------------------


func is_textures_off() -> bool:
	return _textures_off


func set_textures_off(off: bool) -> void:
	if off == _textures_off or _level_root == null:
		return
	_textures_off = off
	# Walk the whole game tree, not just the level root: hosts keep content
	# outside the current scene (a player spawned by boot code, generated
	# MultiMesh props, environments at the viewport level). MultiMesh
	# instances are their own node type with resource-held materials.
	var tree_root: Node = _level_root.get_tree().root
	for node: Node in tree_root.find_children("*", "MeshInstance3D", true, false):
		var mi: MeshInstance3D = node as MeshInstance3D
		if mi == null or not is_instance_valid(mi) or mi.mesh == null:
			continue
		if not _textures_saved.has(mi):
			var saved: Array = []
			for i: int in mi.mesh.get_surface_count():
				saved.append(mi.get_surface_override_material(i))
			_textures_saved[mi] = saved
		for i: int in mi.mesh.get_surface_count():
			if off:
				mi.set_surface_override_material(i, _white_material)
			else:
				mi.set_surface_override_material(i, _textures_saved[mi][i])
	for node: Node in tree_root.find_children("*", "MultiMeshInstance3D", true, false):
		var mmi: MultiMeshInstance3D = node as MultiMeshInstance3D
		if mmi == null or not is_instance_valid(mmi) or mmi.multimesh == null:
			continue
		_toggle_multimesh(mmi.multimesh, off)
	if not _restoring:
		feature_state_changed.emit()


## MultiMesh materials live on the shared MultiMesh's mesh resource, not on
## instance surface overrides — swap them there so every instance toggles.
func _toggle_multimesh(mm: MultiMesh, off: bool) -> void:
	var base: Mesh = mm.mesh
	if base == null:
		return
	if not _multimesh_saved.has(base):
		var saved: Array = []
		for i: int in base.get_surface_count():
			saved.append(base.surface_get_material(i))
		_multimesh_saved[base] = saved
	for i: int in base.get_surface_count():
		if off:
			base.surface_set_material(i, _white_material)
		else:
			base.surface_set_material(i, _multimesh_saved[base][i])


func toggle_textures() -> void:
	set_textures_off(not _textures_off)


# --- Lighting --------------------------------------------------------------


func is_lighting_off() -> bool:
	return _lighting_off


func set_lighting_off(off: bool) -> void:
	if off == _lighting_off:
		return
	_lighting_off = off
	_apply_lighting_state()
	if not _restoring:
		feature_state_changed.emit()


## Applies the current toggle state. Off: saves each light's energy (once)
## and zeroes it; called again from configure() after a light re-point, so a
## replacement sun is zeroed too. On: restores exactly the energies GRT
## zeroed, then forgets them — while lighting is on the host owns its lights'
## energy (a day/night rig animates it), so nothing is ever written.
func _apply_lighting_state() -> void:
	GRTLog.debug("lighting state: %d lights, off=%s" % [_lights.size(), _lighting_off])
	if _lighting_off:
		for light: Variant in _lights:
			if not is_instance_valid(light):
				continue
			if not _lighting_saved.has(light):
				_lighting_saved[light] = light.light_energy
			light.light_energy = 0.0
		return
	for light: Variant in _lighting_saved:
		if is_instance_valid(light):
			light.light_energy = _lighting_saved[light]
	_lighting_saved.clear()


func toggle_lighting() -> void:
	set_lighting_off(not _lighting_off)


# --- Sky -------------------------------------------------------------------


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
