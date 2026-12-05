class_name GRTEffects
extends Node
## Owns effect-family selection. Families are the unit of choice — "ao" today,
## "gi" later — and each family holds selectable members: the built-ins
## ("disabled", "ssao") plus one per discovered module under
## res://addons/render_tuner/modules/ (a directory whose script extends
## CompositorEffect and speaks the schema/apply_setting contract; modules are
## optional and deletable).
##
## Every discovered module gets a settings interface registered in the catalog
## (source section = the module's id), so its tuning is readable, editable and
## persisted even while another member is selected; the family section's
## selector decides which member's rows are visible and which effect renders.
## The selection per family is persisted under the "effects" section as
## {ao: "cortao"}.
##
## Module effects render through the camera's Compositor; they follow the
## camera that is actually rendering the view — scene changes, session open
## and close, and late host cameras all re-point them (a freed camera counts
## as changed even though freed Objects compare equal to null).

## Emitted after the operator (or a restore) changes a family's selection.
signal selection_changed(family: String)
## Emitted once after restore() applied a saved selection, so UI can re-read.
signal state_restored

const FAMILIES: Array[String] = ["ao", "gi"]
const MODULES_DIR := "res://addons/render_tuner/modules"

## Built-in members' environment enable flags: family -> member id -> the
## Environment property that turns it on. Activating a member applies the
## whole family's flags (selected member on, siblings off), so family
## selection is exclusive — enabling SSIL disables SDFGI and vice versa,
## exactly like the AO selector owns ssao_enabled.
const ENABLE_FLAGS: Dictionary = {
	"ao": {"ssao": "ssao_enabled"},
	"gi": {"ssil": "ssil_enabled", "sdfgi": "sdfgi_enabled"},
}

## The family the 1-4 number keys drive (the panel shows the hints only for
## this one; other families are selected in the panel).
const HOTKEY_FAMILY := "ao"

## Titles for the built-ins and the shipped modules; unknown ids fall back to
## the capitalized id (a dropped-in module directory named "myao" -> "Myao").
const EFFECT_TITLES: Dictionary = {
	"disabled": "Disabled",
	"ssao": "SSAO (built-in)",
	"xegtao": "XeGTAO",
	"cortao": "CORTAO",
	"ssil": "SSIL",
	"sdfgi": "SDFGI",
}

var settings: GRTSettings

## family -> member records: id -> {title, module, provider?}. Built-ins have
## no module; modules carry their CompositorEffect instance and their settings
## interface (which holds the module's tuning).
var _members: Dictionary = {}
## family -> selected member id
var _selected: Dictionary = {}
## The environment adoption last read. A host that swaps its environment at
## startup (some hosts rebuild their WorldEnvironment while booting) is
## re-read once the new resource appears, as long as nothing is restored or
## edited yet.
var _adopted_env: Environment
## True once a saved selection has been restored: saved config wins over the
## host environment's own SSAO state.
var _config_loaded: bool = false
## True once the user changes a selection: stop mirroring the host.
var _user_modified: bool = false
## True while restore() applies a saved selection: boot must not look like a
## user edit (it would make a later save rewrite the saved selection).
var _restoring: bool = false
var _env: Environment
var _camera: Camera3D


func _ready() -> void:
	for family: String in FAMILIES:
		_members[family] = {}
		_selected[family] = "disabled"
		_add_builtin(family, "disabled")
		for member_id: String in ENABLE_FLAGS.get(family, {}):
			_add_builtin(family, member_id)
	_discover_modules()


func _add_builtin(family: String, id: String) -> void:
	_members[family][id] = {"title": EFFECT_TITLES.get(id, id.capitalize()),
		"module": null}


## Probes MODULES_DIR: one member per subdirectory whose .gd script extends
## CompositorEffect and speaks the settings contract. Registers each module's
## settings interface so its tuning survives selection switches and module
## state resets between runs.
func _discover_modules() -> void:
	if settings == null or not DirAccess.dir_exists_absolute(MODULES_DIR):
		return
	var dirs: PackedStringArray = DirAccess.get_directories_at(MODULES_DIR)
	for dir_name: String in dirs:
		if _members["ao"].has(dir_name):
			continue
		var module: CompositorEffect = _load_module(MODULES_DIR + "/" + dir_name)
		if module == null:
			continue
		var title: String = EFFECT_TITLES.get(dir_name, dir_name.capitalize())
		_members["ao"][dir_name] = {"title": title, "module": module,
			"provider": GRTModuleEffectProvider.new(module, "ao", dir_name, title)}
		settings.register_provider(_members["ao"][dir_name]["provider"])


## Loads the first CompositorEffect script in `dir` (not recursive).
func _load_module(dir: String) -> CompositorEffect:
	var files: PackedStringArray = DirAccess.get_files_at(dir)
	for file_name: String in files:
		if not file_name.ends_with(".gd"):
			continue
		var path: String = dir + "/" + file_name
		var script: GDScript = load(path)
		if script == null or script.get_instance_base_type() != &"CompositorEffect":
			continue
		var module: Variant = script.new()
		if module is CompositorEffect:
			return module
		push_warning("GRT: module script %s is not a CompositorEffect" % path)
	return null


## Re-points the effects at the host's environment and the camera that renders
## the tuned view. A host that swaps either loses neither the selection nor
## the camera the active effect is attached to.
func configure(env: Environment, camera: Camera3D) -> void:
	var env_changed: bool = env != (_env if is_instance_valid(_env) else null)
	# A freed camera (freed with a previous scene) also counts as changed.
	var cam_changed: bool = camera != (_camera if is_instance_valid(_camera) else null)
	_env = env
	_camera = camera
	GRTLog.debug("effects configure: env=%s camera=%s changed=%s" % [env, camera,
			env_changed or cam_changed])
	# Read the scene's existing AO state before any saved config is restored.
	# A host game that already has SSAO on keeps that selection instead of GRT
	# forcing its own defaults onto the environment. A host may also swap its
	# environment shortly after startup, so re-read while nothing has been
	# restored or edited yet.
	if env != _adopted_env and not _config_loaded and not _user_modified:
		_adopt_environment_state()
	if env_changed and _env != null and (_config_loaded or _user_modified):
		# Replay the selections onto the replacement environment (the enable
		# flags: module effects follow the camera, property rows follow the
		# environment through the settings facade's own replay). A host that
		# swaps its environment before anything is restored or edited keeps
		# the replacement as-is — adoption re-reads it below.
		for family: String in FAMILIES:
			_apply_enable_flags(family)
	if cam_changed:
		_activate_current("ao")


## Mirrors the host environment's feature flags into the selections: SSAO on
## selects the built-in AO effect, SSIL/SDFGI on select those GI members.
## Values need no adoption — the environment interface's baseline IS the
## scene's own state. With two flags on (a host may run SSIL AND SDFGI), the
## first family member wins; selecting later makes the family exclusive.
func _adopt_environment_state() -> void:
	_adopted_env = _env
	if _env == null:
		return
	for family: String in FAMILIES:
		var flags: Dictionary = ENABLE_FLAGS.get(family, {})
		var selected: String = "disabled"
		for member_id: String in flags:
			if bool(_env.get(flags[member_id])):
				selected = member_id
				break
		if _selected[family] != selected:
			_selected[family] = selected
			_activate_current(family)
	GRTLog.debug("effects adoption: selections=%s" % [_selected])


## Applies a family's enable flags to the live environment: the selected
## member's flag on, every sibling's off. This is what makes family selection
## exclusive (SSIL vs SDFGI) and what hands the flags back on env swaps.
func _apply_enable_flags(family: String) -> void:
	if _env == null:
		return
	var flags: Dictionary = ENABLE_FLAGS.get(family, {})
	var selected: String = _selected.get(family, "")
	for member_id: String in flags:
		_env.set(flags[member_id], member_id == selected)


# --- Family selection API ---------------------------------------------------


func get_effect(family: String) -> String:
	return _selected.get(family, "")


func get_effect_title(family: String) -> String:
	var member: Dictionary = _current(family)
	return member["title"] if not member.is_empty() else ""


## Display title for any selectable member of a family (selector, notes).
func get_title(family: String, id: String) -> String:
	var member: Dictionary = _members.get(family, {}).get(id, {})
	return member["title"] if not member.is_empty() else id.capitalize()


func available_effects(family: String) -> Array[String]:
	var out: Array[String] = []
	for id: String in _members.get(family, {}):
		out.append(id)
	return out


func get_effect_hint(family: String) -> String:
	var member: Dictionary = _current(family)
	var module: CompositorEffect = member.get("module")
	if module == null or not is_instance_valid(module):
		return ""
	return module.get_hint() if module.has_method("get_hint") else ""


## A family member's CompositorEffect instance (null for built-ins).
func get_module(family: String, id: String) -> CompositorEffect:
	var member: Dictionary = _members.get(family, {}).get(id, {})
	return member.get("module")


## Selects an effect for a family: deactivates the previous one, activates the
## new one, and announces the change. A restore routes through here too.
func set_effect(family: String, id: String) -> void:
	var pool: Dictionary = _members.get(family, {})
	if not pool.has(id):
		push_warning("GRT: %s effect not available: %s" % [family, id])
		return
	if _selected.get(family, "") == id:
		return
	var previous: Dictionary = _current(family)
	_selected[family] = id
	if not _restoring:
		_user_modified = true
	if not previous.is_empty() and previous.get("module") != null \
			and is_instance_valid(previous["module"]):
		_detach_module(previous["module"])
	# Exclusive family: the selected member's flag on, siblings off — enabling
	# SSIL disables SDFGI, enabling SSAO leaves GI alone, and so on.
	_apply_enable_flags(family)
	_activate_current(family)
	if not _restoring:
		selection_changed.emit(family)


func _current(family: String) -> Dictionary:
	return _members.get(family, {}).get(_selected.get(family, ""), {})


## Applies the selection's renderer state for the live targets: built-ins via
## the environment flag, modules via compositor attach + saved overrides.
func _activate_current(family: String) -> void:
	var id: String = _selected.get(family, "")
	var member: Dictionary = _current(family)
	if member.is_empty():
		return
	var module: CompositorEffect = member.get("module")
	if module == null or not is_instance_valid(module):
		return  # Built-ins activate through the family's enable flags alone.
	var compositor: Compositor = _ensure_compositor()
	if compositor != null:
		# Engine array properties return copies; mutate then assign back.
		var effects: Array[CompositorEffect] = compositor.compositor_effects
		if not effects.has(module):
			effects.append(module)
			compositor.compositor_effects = effects
	# Bring the module's saved tuning with it (interface overrides replay).
	if settings != null:
		settings.apply_overrides(id)
	if module.has_method("set_active"):
		module.set_active(true)
	GRTLog.debug("effects activate: %s camera=%s" % [id, _camera])


## Detaches a module effect from the camera's Compositor and deactivates it,
## so a switched-away family member leaves nothing behind in the array.
func _detach_module(module: CompositorEffect) -> void:
	if _camera != null and is_instance_valid(_camera) and _camera.compositor != null:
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


# --- Persistence ------------------------------------------------------------


## Snapshot of the per-family selection, for the ini's settings.effects dict.
func serialize() -> Dictionary:
	var out: Dictionary = {}
	for family: String in FAMILIES:
		out[family] = _selected.get(family, "disabled")
	return out


## Restores a saved selection. An id whose module is missing is ignored
## (silently — the module may simply not be installed); the family keeps its
## current selection, and the saved selection is not rewritten.
func restore(data: Dictionary) -> void:
	_restoring = true
	_config_loaded = true
	for family: String in data:
		if _members.has(family) and _members[family].has(data[family]):
			set_effect(family, data[family])
	_restoring = false
	state_restored.emit()
