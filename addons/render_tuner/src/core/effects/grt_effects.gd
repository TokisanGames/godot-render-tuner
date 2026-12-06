class_name GRTEffects
extends Node
## Owns effect-family selection. Families are the unit of choice — "ao",
## "gi", or a section a module names — and each family holds selectable members: the built-ins
## ("disabled", "ssao") plus one per discovered module under
## res://addons/render_tuner/src/modules/ (a directory whose script extends
## CompositorEffect and speaks the schema/apply_setting contract, joining the
## family whose section name its get_section() returns; modules are optional
## and deletable).
##
## Every discovered module gets a settings interface registered in the catalog
## (source section = the module's id), so its tuning is readable, editable and
## persisted even while another member is selected; the family section's
## selector decides which member's rows are visible and which effect renders.
## The selection per family is persisted under the "effects" section as
## {ao: "cortao"}.
##
## Module effects render through the rendering camera's Compositor. Where they
## live is GRTCompositorHost's job: this model only attaches the selected
## member's effect and detaches switched-away ones; Core re-points the host's
## camera (scene changes, session open and close, late host cameras) and the
## attached effects move with it.

## Emitted after the operator (or a restore) changes a family's selection.
signal selection_changed(family: String)
## Emitted once after restore() applied a saved selection, so UI can re-read.
signal state_restored

## The built-in families. Modules may add more: see _family_for().
const BUILTIN_FAMILIES: Array[String] = ["ao", "gi"]
const MODULES_DIR := "res://addons/render_tuner/src/modules"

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
## Every family, built-ins first, then those modules added.
var _families: Array[String] = []
## family -> its panel section's name ("Ambient Occlusion").
var _family_names: Dictionary = {}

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
## family -> a saved selection whose module is not installed. Saved again
## until another selection is made or Clear All, so deleting a module and
## putting it back keeps its selection.
var _missing: Dictionary = {}
var _env: Environment
## Where active module effects live: the rendering camera's Compositor.
var _compositor := GRTCompositorHost.new()


func _ready() -> void:
	for family: String in BUILTIN_FAMILIES:
		_families.append(family)
		_family_names[family] = GRTLayout.SECTIONS[family]["name"]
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
## CompositorEffect and speaks the settings contract, added to the family whose
## section get_section() names (a new family for a new name). Registers each module's
## settings interface so its tuning survives selection switches and module
## state resets between runs.
func _discover_modules() -> void:
	if settings == null or not DirAccess.dir_exists_absolute(MODULES_DIR):
		return
	var dirs: PackedStringArray = DirAccess.get_directories_at(MODULES_DIR)
	for dir_name: String in dirs:
		var module: CompositorEffect = _load_module(MODULES_DIR + "/" + dir_name)
		if module == null:
			continue
		# The module names the panel section it is an option in.
		var section_name: String = str(module.get_section()).strip_edges() \
				if module.has_method("get_section") else ""
		if section_name.is_empty():
			push_warning("GRT: module %s skipped: it needs get_section() -> String, "
					% dir_name + "e.g. \"Ambient Occlusion\"")
			continue
		var family: String = _family_for(section_name)
		if _members[family].has(dir_name):
			continue
		var title: String = EFFECT_TITLES.get(dir_name, dir_name.capitalize())
		_members[family][dir_name] = {"title": title, "module": module,
			"provider": GRTModuleEffectProvider.new(module, family, dir_name, title,
				_family_names[family])}
		settings.register_provider(_members[family][dir_name]["provider"])


## The family whose section is called `section_name` (case ignored), created
## with a "None" member when no built-in or earlier module uses that name.
func _family_for(section_name: String) -> String:
	for family: String in _families:
		if _family_names[family].to_lower() == section_name.to_lower():
			return family
	var family: String = section_name.to_snake_case()
	while _members.has(family):
		family += "_"
	_families.append(family)
	_family_names[family] = section_name
	_members[family] = {}
	_selected[family] = "disabled"
	_add_builtin(family, "disabled")
	return family


## Loads the first CompositorEffect script in `dir` (not recursive).
func _load_module(dir: String) -> CompositorEffect:
	for path: String in GRTAutoload.script_files(dir):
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
	# Moves the attached module effects to the camera that renders now. A
	# freed camera (freed with a previous scene) also counts as changed.
	var cam_changed: bool = _compositor.set_camera(camera)
	_env = env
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
		for family: String in _families:
			_apply_enable_flags(family)


## The camera hosting the module effects (the rendering camera), or null.
func get_camera() -> Camera3D:
	return _compositor.get_camera()


## Mirrors the host environment's feature flags into the selections: SSAO on
## selects the built-in AO effect, SSIL/SDFGI on select those GI members.
## Values need no adoption — the environment interface's baseline IS the
## scene's own state. With two flags on (a host may run SSIL AND SDFGI), the
## first family member wins; selecting later makes the family exclusive.
func _adopt_environment_state() -> void:
	_adopted_env = _env
	if _env == null:
		return
	for family: String in _families:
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


## Every effect family (each is one panel section with a mode strip).
func families() -> Array[String]:
	return _families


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
		_missing.erase(family)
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
	_compositor.attach(module)
	# Bring the module's saved tuning with it (interface overrides replay).
	if settings != null:
		settings.apply_overrides(id)
	if module.has_method("set_active"):
		module.set_active(true)
	GRTLog.debug("effects activate: %s camera=%s" % [id, get_camera()])


## Detaches a module effect from the camera's Compositor and deactivates it,
## so a switched-away family member leaves nothing behind in the array.
func _detach_module(module: CompositorEffect) -> void:
	_compositor.detach(module)
	if module.has_method("set_active"):
		module.set_active(false)


# --- Persistence ------------------------------------------------------------


## Snapshot of the per-family selection. With `keep_missing` (saving), a
## saved selection whose module is not installed is written back instead.
func serialize(keep_missing: bool = false) -> Dictionary:
	var out: Dictionary = {}
	for family: String in _families:
		out[family] = _selected.get(family, "disabled")
	if keep_missing:
		out.merge(_missing, true)
	return out


## Restores a saved selection. An id whose module is missing is ignored
## (the module may simply not be installed); the family keeps its current
## selection, and the saved id is kept for the next save.
func restore(data: Dictionary) -> void:
	_restoring = true
	_config_loaded = true
	for family: String in data:
		if _members.has(family) and _members[family].has(data[family]):
			_missing.erase(family)
			set_effect(family, data[family])
		elif data[family] is String:
			_missing[family] = data[family]
	_restoring = false
	state_restored.emit()
