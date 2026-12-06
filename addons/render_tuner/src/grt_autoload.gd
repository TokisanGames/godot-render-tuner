class_name GRTAutoload
extends Node
## Autoload singleton (registered as "GRT"). With the plugin installed it
## consumes nothing while the game runs: no per-frame polling, no UI. It only
## reacts to events:
##
## - Scene content arriving (a WorldEnvironment or a new root child, e.g. a
##   loading screen finishing): applies grt_config.ini for the current scene —
##   the environment (WorldEnvironment, else the world's own Environment), the
##   sun, the viewport and the active camera — unless the overlay's
##   "load environment settings at start" preference is off. The scene's
##   existing state is always read so the panel can mirror it, but nothing is
##   written until the operator changes something.
## - The overlay hotkey opens or closes the tuner session (GRTTuner).
##
## Nodes created here (the settings engine, the effects model, the scene
## toggles, the tuner session) live under the autoload, never inside the
## user's scene. If the editor plugin has been disabled, this autoload
## early-exits: a stale entry in an exported project then does nothing.

const PLUGIN_PATH: String = "res://addons/render_tuner/plugin.cfg"

## Plugin version, mirrored from plugin.cfg's `version` — bump both together.
## Read-only by design, for hosts that want to show or check it.
@export_custom(PROPERTY_HINT_NONE, "", PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_READ_ONLY)
var version: String = "0.3.0"

## The event-fed index of the few node kinds targets are resolved from
## (seeded once at startup, then maintained by node_added / node_removed).
var index: GRTNodeIndex
## Core's single resolved view of the host game (game viewport, game camera,
## the rendering camera, environment, sun, lights, level root). Re-resolved by
## retarget() on tree events; a session sets its camera_override.
var scene: GRTScene
## The keyed settings facade over the provider catalog.
var settings: GRTSettings
## The shared effects model, created lazily on first use. Child of this autoload.
var effects: GRTEffects
## The shared scene toggles, created lazily on first use.
var toggles: GRTSceneToggles
## The overlay's own preferences (apply_at_start, persist, overlay_in_export,
## hotkey). Stored in the ini's [global] settings.grt dict.
var prefs: GRTPrefs
var store: GRTConfigStore
## The active tuner session, created by open_tuner() and freed by
## close_tuner(). Null while the game runs untouched.
var tuner: GRTTuner

## The root window, cached for the per-node event filter.
var _root: Window
var _apply_scheduled: bool = false
## The config section apply_scene() named for its level ("" = derive it from
## the level's scene file path).
var _scene_id: String = ""
## Process frame of the last apply_scene(): tree events from the same load
## still re-resolve targets but must not restore the config a second time.
var _applied_frame: int = -1
var _reapply_scheduled: bool = false
var _seeded: bool = false
## Profiles are saved in ini sections "custom1" ... "custom9", "custom0".
const PROFILE_PREFIX: String = "custom"
## The scene toggles' own state: everything shown.
const SCENE_DEFAULTS: Dictionary = {"textures_off": false, "lighting_off": false, "sky_off": false}
## Optional integration specs for other plugins; see _discover_integrations().
const INTEGRATIONS_DIR: String = "res://addons/render_tuner/src/integrations"
var _retarget_scheduled: bool = false
var _retarget_pending: Array[GRTIntegrationProvider] = []


func _ready() -> void:
	if not plugin_enabled():
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	store = GRTConfigStore.new()
	_root = get_tree().root
	index = GRTNodeIndex.new()
	scene = GRTScene.new(index)
	settings = GRTSettings.new()
	# Integrations shipped in src/integrations/ (optional, deletable); each
	# registers only when the project has the plugin's class. Registered
	# before the seed so the seed indexes their nodes.
	for spec: Dictionary in _discover_integrations():
		register_integration(spec)
	prefs = GRTPrefs.new()
	prefs.load(store.load_settings(GRTConfigStore.GLOBAL_SECTION).get("grt", {}))
	prefs.prefs_changed.connect(_save_prefs)
	# Event-based scene watch: no per-frame polling. A scene bringing its
	# environment (or any new root child — loading screens, UI layers) into
	# the tree is the moment saved settings may need applying; a host freeing
	# its environment or camera orphans the providers and needs a re-resolve.
	get_tree().node_added.connect(_on_node_added)
	get_tree().node_removed.connect(_on_node_removed)
	# The one walk of the tree GRT ever does: the boot scene is already in the
	# tree, so seed the index with it. Events keep it current from here on.
	index.seed(get_tree().root)
	_seeded = true
	# Input priority: this autoload must stay the LAST root child so its
	# `_input` hotkey handler runs before any host node's `_input`.
	get_tree().root.child_order_changed.connect(_reassert_order)
	GRTLog.debug("autoload ready: store=%s prefs=%s" % [store._path, prefs.serialize()])
	# The boot scene is already in the tree by the time the autoload's _ready
	# runs (Main::start adds it first), so no node_added event will fire for
	# it: apply the saved config for it right here. Everything that arrives
	# later — scene changes, rebuilt environments, spawned cameras — is
	# covered by the hooks above.
	_apply_for_scene(get_tree().current_scene, true)


## Root-child order, re-asserted whenever anything (the host, the session,
## this autoload) adds, removes or moves a root child:
## - this autoload last: its `_input` sees the overlay hotkey before any
##   host `_input` handler can consume it;
## - the session UI layer second-to-last while a session is open: its input
##   shim still runs before the host's UI, right after this handler.
## Moving only fires when the position actually changes, so this terminates.
func _reassert_order() -> void:
	if not is_inside_tree():
		return
	# The signal can fire while a parent is mid `add_child` ("busy setting up
	# children"): defer the actual moves to the end of the frame.
	_reassert_order_deferred.call_deferred()


func _reassert_order_deferred() -> void:
	if not is_inside_tree():
		return
	var root: Window = get_tree().root
	if get_index() != root.get_child_count() - 1:
		root.move_child(self, root.get_child_count() - 1)
	if tuner != null and tuner._ui_layer != null \
			and is_instance_valid(tuner._ui_layer) \
			and tuner._ui_layer.get_parent() == root:
		var target: int = root.get_child_count() - 2
		if tuner._ui_layer.get_index() != target:
			root.move_child(tuner._ui_layer, target)


## Cheap filter on every node addition: only a WorldEnvironment, a Camera3D
## (the host spawning or switching its view — the effects must follow it),
## or a direct child of the root (scene roots, loading screens, UI layers) can
## change what the saved config applies to or which camera renders.
##
## While a session is open the filter is wider — lights (sun swaps), canvas
## layers (a host layer above the tuner UI) and SubViewports (the game view
## moving) — because the session re-resolves on events instead of scanning
## the tree periodically. Outside a session those would only cost restores.
##
## This runs for every node a level loads, so the common case (an irrelevant
## node) costs one index probe and one parent check.
func _on_node_added(node: Node) -> void:
	if index.candidates.has(node.get_class()) and index.add(node):
		if node is WorldEnvironment or node is Camera3D \
				or (tuner != null and _session_relevant(node)):
			_schedule_apply()
			return
	if node.get_parent() == _root:
		_schedule_apply()


## A host freeing its WorldEnvironment (rebuilding lighting, leaving a scene)
## orphans the providers' cached environment: re-resolve as soon as the tree
## settles, so the saved settings land on whatever environment is live now.
func _on_node_removed(node: Node) -> void:
	if index.candidates.has(node.get_class()) and index.remove(node):
		if node is WorldEnvironment or node is Camera3D \
				or (tuner != null and _session_relevant(node)):
			_schedule_apply()


func _session_relevant(node: Node) -> bool:
	if node is DirectionalLight3D or node is SubViewport:
		return true
	# The session's own UI layer is not a host change.
	return node is CanvasLayer and node != tuner._ui_layer


func _schedule_apply() -> void:
	if _apply_scheduled:
		return
	_apply_scheduled = true
	_run_scheduled_apply.call_deferred()


func _run_scheduled_apply() -> void:
	_apply_scheduled = false
	var current: Node = get_tree().current_scene
	# While a session is open, only re-wire the session's view: saved state
	# must not be re-applied over the operator's live changes.
	if tuner != null:
		if is_instance_valid(tuner) and tuner.is_inside_tree():
			tuner.refresh_from_tree()
		return
	# The loader already applied this load through apply_scene().
	if _applied_frame == Engine.get_process_frames():
		retarget()
		return
	_apply_for_scene(current, true)
	# A boot can schedule this before Main::start assigns current_scene; the
	# null-scene pass still applies the [global] config via a root scan, and
	# this extra pass picks the scene section up as soon as the scene is known.
	if current == null and not _reapply_scheduled:
		_reapply_scheduled = true
		_run_reapply.call_deferred()


func _run_reapply() -> void:
	_reapply_scheduled = false
	var current: Node = get_tree().current_scene
	if current != null:
		_apply_for_scene(current, tuner == null)


## The overlay hotkey (default Alt+`, rebindable in the overlay). Detected in
## `_input` — the autoload keeps itself as the LAST root child so its `_input`
## runs before any host node's `_input`, which is what lets it survive games
## that consume keys (their UIs commonly `accept_event()` them). Toggles the
## tuner session.
func _input(event: InputEvent) -> void:
	if store == null or not (event is InputEventKey):
		return
	var key: InputEventKey = event as InputEventKey
	if not key.pressed or key.echo:
		return
	# While a rebind capture is active the session's shim owns the keys.
	if tuner != null and tuner.hotkey_capture:
		return
	if not prefs.matches_hotkey(key):
		return
	if GRTConfigStore.is_exported() and not bool(prefs.get_value("overlay_in_export", false)):
		return  # Shipping build with the overlay disabled: ignore the hotkey.
	if tuner == null:
		open_tuner()
	else:
		close_tuner()
	get_viewport().set_input_as_handled()


static func plugin_enabled() -> bool:
	var enabled: PackedStringArray = ProjectSettings.get_setting(
			"editor_plugins/enabled", PackedStringArray())
	return enabled.has(PLUGIN_PATH)


## Creates the tuner session. No-op while one is open, and in exported builds
## while the overlay is disabled.
func open_tuner() -> void:
	if tuner != null or store == null:
		return
	if GRTConfigStore.is_exported() and not bool(prefs.get_value("overlay_in_export", false)):
		return
	tuner = GRTTuner.new()
	tuner.name = "GRTTuner"
	tuner.autoload = self
	add_child(tuner, true)
	GRTLog.debug("tuner session opened")


## Closes the tuner session. The session's _exit_tree restores the pause
## state, mouse mode and the providers' targets.
func close_tuner() -> void:
	if tuner == null:
		return
	var session: GRTTuner = tuner
	tuner = null
	session._closing = true
	session.queue_free()
	GRTLog.debug("tuner session closed")


## Re-reads the overlay prefs from the store (after an external ini change or
## a store reload) and announces it, so open panels refresh their labels.
func reload_prefs() -> void:
	if store == null or prefs == null:
		return
	prefs.load(store.load_settings(GRTConfigStore.GLOBAL_SECTION).get("grt", {}))
	prefs.prefs_changed.emit("hotkey_key")
	GRTLog.debug("prefs reloaded: %s" % prefs.serialize())


## Persists the overlay's own preferences immediately: they are the overlay's
## state and are not gated by the persist toggle (otherwise it could never be
## turned back on). Merged into the stored [global] settings so a concurrent
## tuning save is not clobbered. (Default arg so it can hang on
## prefs_changed, which carries the changed key.)
func _save_prefs(_key: String = "") -> void:
	if store == null:
		return
	var data: Dictionary = store.load_settings(GRTConfigStore.GLOBAL_SECTION)
	data["grt"] = prefs.serialize()
	store.save_settings(GRTConfigStore.GLOBAL_SECTION, data)


## The keyed settings facade is shared: the tuner session, the panel and the
## boot applier all go through this one instance.
func ensure_settings(env: Environment, viewport: Viewport,
		sun: DirectionalLight3D) -> GRTSettings:
	if settings == null:
		settings = GRTSettings.new()
	if settings.rebind_targets(env, viewport, sun):
		GRTLog.debug("settings targets rebound: env=%s viewport=%s sun=%s"
				% [env, viewport, sun])
	return settings


## The effects model is shared: the tuner session, the panel and explicit API
## calls all go through this one instance. Created after ensure_settings so
## module discovery can register its providers in the catalog.
func ensure_effects(env: Environment, camera: Camera3D) -> GRTEffects:
	if effects == null:
		effects = GRTEffects.new()
		effects.name = "GRTEffects"
		effects.settings = settings
		add_child(effects, true)
	effects.configure(env, camera)
	return effects


## The scene toggles are shared with the effects: the panel and hotkeys drive
## one instance, and it always sees every directional light the "lighting off"
## toggle should zero.
func ensure_toggles(env: Environment, lights: Array,
		level_root: Node) -> GRTSceneToggles:
	if toggles == null:
		toggles = GRTSceneToggles.new()
		toggles.name = "GRTSceneToggles"
		add_child(toggles, true)
	toggles.configure(env, lights, level_root)
	return toggles


## Composes the full state of every provider into one scope section and
## writes it: provider deltas from the settings facade, the per-family effect
## selection, the scene toggles, and — global scope only — the display-layout
## preferences (section priorities, sub-scope selections) and the overlay's
## own preferences preserved from the stored ini.
func save_state(scope: String) -> void:
	if store == null or settings == null or effects == null or toggles == null:
		return
	var data: Dictionary = settings.serialize()
	data["effects"] = effects.serialize(true)
	data["scene"] = toggles.serialize()
	var stored: Dictionary = store.load_settings(scope)
	if stored.has("grt"):
		data["grt"] = stored["grt"]
	# Keep what GRT cannot see right now: a deleted module's or integration's
	# settings, and those of nodes this scene does not have (VoxelGI, probes).
	# Only Clear All removes them.
	for source: String in stored:
		if data.has(source) or source in ["effects", "scene", "grt", "ui"]:
			continue
		var provider: GRTSettingsProvider = settings.catalog.get_provider(source)
		if provider == null or not provider.is_available() or not provider.has_target():
			data[source] = stored[source]
	if scope == GRTConfigStore.GLOBAL_SECTION:
		data["ui"] = settings.ui_meta()
	store.save_settings(scope, data)


## Clears the saved tuning in config section `scope` ([global] or a scene's
## section): the stored settings are erased (with `write`; the overlay's own
## preferences and the global layout stay), every setting, effect selection
## and scene toggle goes back to the game's starting state, and whatever is
## still saved for this scene is applied again (the [global] settings after a
## scene's were cleared, the scene's after [global] was).
func clear_saved(scope: String, write: bool = true) -> void:
	if settings == null or effects == null or toggles == null:
		return
	if write and store != null:
		var stored: Dictionary = store.load_settings(scope)
		var kept: Dictionary = {}
		for key: String in ["grt", "ui"]:
			if stored.has(key):
				kept[key] = stored[key]
		if kept.is_empty():
			store.erase_section(scope)
		else:
			store.save_settings(scope, kept)
	_reset_to_game()
	_apply_for_scene(get_tree().current_scene, true)


## Puts every setting, effect selection and scene toggle back to the game's
## own state (nothing is written).
func _reset_to_game() -> void:
	settings.clear_all()
	effects.restore(_game_selection())
	toggles.restore(SCENE_DEFAULTS)


## The game's own effect selection: whichever built-in member its environment
## had enabled when GRT first saw it.
func _game_selection() -> Dictionary:
	var selection: Dictionary = {}
	for family: String in effects.families():
		var flags: Dictionary = GRTEffects.ENABLE_FLAGS.get(family, {})
		var selected: String = "disabled"
		for member: String in flags:
			if bool(settings.get_baseline("environment", flags[member])):
				selected = member
				break
		selection[family] = selected
	return selection


# --- Profiles ---------------------------------------------------------------


## The ini section of profile `slot` (the number key: 1-9, 0).
static func profile_section(slot: int) -> String:
	return PROFILE_PREFIX + str(slot)


## Saves the complete current state (every change from the game's own values,
## the effect selections, the scene toggles) as profile `slot`, written now.
func save_profile(slot: int) -> void:
	if store == null or settings == null:
		return
	var data: Dictionary = settings.serialize()
	data["effects"] = effects.serialize(true)
	data["scene"] = toggles.serialize()
	store.save_settings(profile_section(slot), data)


## Makes profile `slot` a new profile holding the game's own state (every
## setting back to its starting value) and switches to it.
func new_profile(slot: int) -> void:
	if store == null or settings == null:
		return
	_reset_to_game()
	save_profile(slot)


## Erases profile `slot`.
func clear_profile(slot: int) -> void:
	if store != null:
		store.erase_section(profile_section(slot))


## Puts the game back to its own state, then applies what is saved for this
## scene ([global], then the scene's section), as at scene start.
func reload_saved() -> void:
	if settings == null:
		return
	_reset_to_game()
	_apply_for_scene(get_tree().current_scene, true)


## Applies profile `slot`: everything goes back to the game's own state first,
## so a setting the profile does not change is not carried over from the last
## one. Returns false when the slot is empty. Nothing is written; the caller
## saves the new state like any other change.
func apply_profile(slot: int) -> bool:
	if store == null or settings == null:
		return false
	var data: Dictionary = store.load_settings(profile_section(slot))
	if data.is_empty():
		return false
	_reset_to_game()
	var selection: Dictionary = _game_selection()
	selection.merge(data.get("effects", {}), true)
	var scene_state: Dictionary = SCENE_DEFAULTS.duplicate()
	scene_state.merge(data.get("scene", {}), true)
	toggles.restore(scene_state)
	effects.restore(selection)
	settings.restore(data)
	return true


## The saved profile slots, in key order (1-9, then 0).
func profile_slots() -> Array[int]:
	var out: Array[int] = []
	if store == null:
		return out
	for slot: int in [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]:
		if not store.load_settings(profile_section(slot)).is_empty():
			out.append(slot)
	return out


## Public API for games with their own level loader (levels added under a
## persistent main scene, so current_scene never changes). Call it once the
## level is in the tree:
##
##     var grt: Node = get_node_or_null("/root/GRT")
##     if grt:
##         grt.apply_scene(level_root)
##
## Points GRT at `level_root` (its environment, camera and lights win over
## other loaded content) and applies the saved config: [global], then the
## level's section. `scene_id` names that section; empty uses the level's
## scene file path. While a tuner session is open the targets are re-resolved
## but nothing is restored over the operator's live changes. Passing null
## returns to following the tree's current scene.
func apply_scene(level_root: Node, scene_id: String = "") -> void:
	if scene == null:
		return  # Plugin disabled: the API does nothing.
	scene.level_override = level_root
	_scene_id = scene_id if level_root != null else ""
	_applied_frame = Engine.get_process_frames()
	_apply_for_scene(get_tree().current_scene, tuner == null)
	if tuner != null and is_instance_valid(tuner) and tuner.is_inside_tree():
		tuner.refresh_from_tree()


## The config section scene-scoped settings load from and save to: the id
## apply_scene() set, else the level's (or current scene's) file path, else
## [global].
func scene_section(current: Node = null) -> String:
	if scene == null:
		return GRTConfigStore.GLOBAL_SECTION
	if is_instance_valid(scene.level_override):
		if not _scene_id.is_empty():
			return _scene_id
		return GRTConfigStore.scene_section_for(scene.level_override)
	if current == null:
		current = get_tree().current_scene
	return GRTConfigStore.scene_section_for(current)


## Public API: registers a plugin's settings with GRT from a plain-data spec
## (see GRTIntegrationProvider for the keys; src/integrations/grt_sky3d.gd is
## a complete example). Needs no GRT types, so a plugin can call it guarded:
##
##     var grt: Node = get_node_or_null("/root/GRT")
##     if grt:
##         grt.register_integration({"id": "weather", "class": "Weather", ...})
##
## Returns false when the spec is malformed, its class does not exist in this
## project, or the id is taken. Rows join the panel the next time it opens.
func register_integration(spec: Dictionary) -> bool:
	if index == null:
		return false
	var provider: GRTIntegrationProvider = GRTIntegrationProvider.from_spec(spec)
	if provider == null or (settings != null
			and settings.catalog.get_provider(provider.section) != null):
		return false
	if settings == null:
		settings = GRTSettings.new()
	index.watch_class(provider.class_name_str)
	settings.register_integration(provider)
	provider.retarget_requested.connect(_schedule_retarget.bind(provider))
	GRTLog.debug("integration registered: %s (%s)" % [provider.section,
			provider.class_name_str])
	if _seeded:
		var tree_scene: Node = get_tree().current_scene
		index.adopt_existing(provider.class_name_str,
				tree_scene if tree_scene != null else get_tree().root)
		retarget()
	return true


## The specs of the integration scripts in INTEGRATIONS_DIR: every script
## with a static spec() -> Dictionary. Nothing else in GRT names them, so
## deleting one, or the whole folder, only removes that plugin's rows.
func _discover_integrations() -> Array[Dictionary]:
	var specs: Array[Dictionary] = []
	if not DirAccess.dir_exists_absolute(INTEGRATIONS_DIR):
		return specs
	for path: String in script_files(INTEGRATIONS_DIR):
		var script: GDScript = load(path)
		if script == null:
			continue
		for method: Dictionary in script.get_script_method_list():
			if method["name"] == "spec" and method["flags"] & METHOD_FLAG_STATIC:
				var spec: Variant = script.call("spec")
				if spec is Dictionary:
					specs.append(spec)
				break
	return specs


## The .gd scripts directly in `dir`, also in exported games (where they are
## listed under their .remap name).
static func script_files(dir: String) -> PackedStringArray:
	var out: PackedStringArray = []
	for file_name: String in DirAccess.get_files_at(dir):
		file_name = file_name.trim_suffix(".remap")
		if file_name.ends_with(".gd") and not out.has(dir + "/" + file_name):
			out.append(dir + "/" + file_name)
	return out


## Re-resolves targets (no config restore) once the tree settles: a plugin
## swapped a resource GRT points at. The plugin's own overrides are replayed
## too, since some of its properties write through to that resource.
func _schedule_retarget(provider: GRTIntegrationProvider) -> void:
	if not _retarget_pending.has(provider):
		_retarget_pending.append(provider)
	if _retarget_scheduled:
		return
	_retarget_scheduled = true
	_run_scheduled_retarget.call_deferred()


func _run_scheduled_retarget() -> void:
	_retarget_scheduled = false
	for provider: GRTIntegrationProvider in _retarget_pending:
		settings.replay_overrides(provider)
	_retarget_pending.clear()
	if tuner != null and is_instance_valid(tuner) and tuner.is_inside_tree():
		tuner.refresh_from_tree()
	else:
		retarget()


## Binds each integration to its node: the instance inside the current level
## if any, else the first one in the tree.
func _bind_integrations() -> void:
	for provider: GRTIntegrationProvider in settings.integrations():
		var pick: Node = null
		for node: Node in index.instances_of(provider.class_name_str):
			if not is_instance_valid(node) or not node.is_inside_tree():
				continue
			if pick == null or (scene.level_root != null
					and scene.level_root.is_ancestor_of(node)):
				pick = node
		if settings.bind_integration(provider, pick):
			GRTLog.debug("integration %s bound to %s" % [provider.section, pick])


## The multi-object providers' current objects: source id -> Array.
func _group_targets() -> Dictionary:
	return {
		"camera": [scene.camera_attributes, scene.view_attributes],
		"voxel_gi": scene.voxel_gis,
		"reflection_probe": scene.reflection_probes,
	}


## Re-resolves Core's view of the host game and re-points every consumer at
## it: the settings providers (environment, game viewport, sun), the effects
## (environment + the camera that renders, which hosts module compositor
## effects) and the scene toggles. The one place targets are resolved — boot,
## scene changes, tree events and the tuner session all come through here.
## Returns true when any target changed.
func retarget() -> bool:
	if scene == null:
		return false  # Plugin disabled: the API does nothing.
	var changed: bool = scene.resolve(get_tree())
	ensure_settings(scene.environment, scene.viewport, scene.sun)
	settings.rebind_groups(_group_targets())
	_bind_integrations()
	ensure_effects(scene.environment, scene.camera)
	ensure_toggles(scene.environment, scene.lights, scene.level_root)
	if changed:
		GRTLog.debug("retarget: level=%s viewport=%s camera=%s env=%s sun=%s"
				% [scene.level_root, scene.viewport, scene.camera,
				scene.environment, scene.sun])
	return changed


## Applies the saved config for `current` (the tree's current scene; null when
## the apply runs before Main::start has assigned it — then only the [global]
## section applies). When `allow_restore` is false (a tuner session is open)
## the targets are still re-resolved but saved state is not re-applied over
## the operator's live changes. The restore itself is gated by the overlay's
## "load environment settings at start" preference; reading the scene's
## existing state (adoption) always happens so the panel mirrors reality.
func _apply_for_scene(current: Node = null, allow_restore: bool = true) -> void:
	retarget()
	if scene.environment == null:
		GRTLog.debug("apply: no environment found for scene=%s" % current)
		return
	var restore_on: bool = allow_restore and bool(prefs.get_value("apply_at_start", true))
	GRTLog.debug("apply: scene=%s session=%s restore=%s" % [current,
			tuner != null, restore_on])
	if not restore_on:
		return
	var section: String = scene_section(current)
	# Global first, then the scene's section overrides per key.
	var scopes: Array[String] = [GRTConfigStore.GLOBAL_SECTION]
	if section != GRTConfigStore.GLOBAL_SECTION:
		scopes.append(section)
	for scope: String in scopes:
		var data: Dictionary = store.load_settings(scope)
		if data.is_empty():
			continue
		# Display-layout preferences (section order, sub-scope selections)
		# are global panel state: apply them from the global pass only.
		if scope == GRTConfigStore.GLOBAL_SECTION and data.has("ui"):
			settings.apply_ui_meta(data["ui"])
		# Scene toggles first: the effects' state_restored signal (the UI
		# refresh hook) then fires with every provider already restored.
		toggles.restore(data.get("scene", {}))
		effects.restore(data.get("effects", {}))
		settings.restore(data)
		GRTLog.debug("apply: restored settings from [%s] (selection=%s)"
				% [scope, effects.serialize()])


func _notification(what: int) -> void:
	# A quit with pending writes must not lose them: the tuner's deferred
	# save would never run once the tree is being torn down.
	if what == NOTIFICATION_WM_CLOSE_REQUEST and store != null:
		store.save()
