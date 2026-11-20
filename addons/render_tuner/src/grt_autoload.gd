class_name GRTAutoload
extends Node
## Autoload singleton (registered as "GRT"). With the plugin installed it
## consumes nothing while the game runs: no per-frame polling, no UI. It only
## reacts to events:
##
## - Scene content arriving (a WorldEnvironment or a new root child, e.g. a
##   loading screen finishing): applies grt_config.ini for the current scene —
##   the environment (WorldEnvironment, else the world's own Environment), the
##   first DirectionalLight3D and the active camera — unless the overlay's
##   "load environment settings at start" setting is off. The scene's existing
##   SSAO state is always read so the panel can mirror it, but nothing is
##   written until the operator changes something.
## - The overlay hotkey opens or closes the tuner session (GRTTuner).
##
## Nodes created here (effects, scene toggles, render options, tuner session)
## live under the autoload, never inside the user's scene. If the editor plugin
## has been disabled, this autoload early-exits: a stale entry in an exported
## project then does nothing.

const PLUGIN_PATH := "res://addons/render_tuner/plugin.cfg"

## Canonical defaults for the overlay meta settings ([global] "tuner" in
## grt_config.ini). meta_get() falls back to these when a key is not stored.
## hotkey_mods is a bitmask: 1=Ctrl, 2=Alt, 4=Shift, 8=Meta (2 = Alt only —
## a left-hand toggle, Alt + `).
const META_DEFAULTS: Dictionary = {
	"apply_at_start": true,
	"persist": true,
	"overlay_in_export": false,
	"hotkey_key": KEY_QUOTELEFT,
	"hotkey_mods": 2,
}

## Plugin version, mirrored from plugin.cfg's `version` — bump both together.
## Read-only by design, for hosts that want to show or check it.
@export_custom(PROPERTY_HINT_NONE, "", PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_READ_ONLY)
var version: String = "0.3.0-dev"

signal tuner_meta_changed(key: String)

## The shared effects model, created lazily on first use. Child of this autoload.
var effects: GRTEffects
## The shared scene toggles, created lazily on first use.
var toggles: GRTSceneToggles
## The shared render-options provider, created lazily on first use.
var render_options: GRTRenderOptions
var store: GRTConfigStore
## The active tuner session, created by open_tuner() and freed by
## close_tuner(). Null while the game runs untouched.
var tuner: GRTTuner

## Overlay meta settings ([global] "tuner" in grt_config.ini):
## apply_at_start, persist, overlay_in_export, hotkey_key.
var _tuner_meta: Dictionary = {}
## Cached hotkey from the meta: physical keycode + modifier bitmask
## (1=Ctrl, 2=Alt, 4=Shift, 8=Meta).
var _hotkey_key: int = KEY_QUOTELEFT
var _hotkey_mods: int = 2
var _apply_scheduled: bool = false
var _reapply_scheduled: bool = false


func _ready() -> void:
	if not plugin_enabled():
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	store = GRTConfigStore.new()
	_tuner_meta = store.load_tuner()
	_hotkey_key = int(_tuner_meta.get("hotkey_key", META_DEFAULTS["hotkey_key"]))
	_hotkey_mods = int(_tuner_meta.get("hotkey_mods", META_DEFAULTS["hotkey_mods"]))
	# Event-based scene watch: no per-frame polling. A scene bringing its
	# environment (or any new root child — loading screens, UI layers) into
	# the tree is the moment saved settings may need applying; a host freeing
	# its environment or camera orphans the providers and needs a re-resolve.
	get_tree().node_added.connect(_on_node_added)
	get_tree().node_removed.connect(_on_node_removed)
	# Input priority: this autoload must stay the LAST root child so its
	# `_input` hotkey handler runs before any host node's `_input`.
	get_tree().root.child_order_changed.connect(_reassert_order)
	GRTLog.debug("autoload ready: store=%s meta=%s" % [store._path, _tuner_meta])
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
func _on_node_added(node: Node) -> void:
	if node is WorldEnvironment or node is Camera3D \
			or node.get_parent() == get_tree().root:
		_schedule_apply()


## A host freeing its WorldEnvironment (rebuilding lighting, leaving a scene)
## orphans the providers' cached environment: re-resolve as soon as the tree
## settles, so the saved settings land on whatever environment is live now.
func _on_node_removed(node: Node) -> void:
	if node is WorldEnvironment or node is Camera3D:
		_schedule_apply()


func _schedule_apply() -> void:
	if _apply_scheduled:
		return
	_apply_scheduled = true
	_run_scheduled_apply.call_deferred()


func _run_scheduled_apply() -> void:
	_apply_scheduled = false
	var scene: Node = get_tree().current_scene
	# While a session is open, only re-wire the providers: saved state
	# must not be re-applied over the operator's live changes.
	_apply_for_scene(scene, tuner == null)
	# A boot can schedule this before Main::start assigns current_scene; the
	# null-scene pass still applies the [global] config via a root scan, and
	# this extra pass picks the scene section up as soon as the scene is known.
	if scene == null and not _reapply_scheduled:
		_reapply_scheduled = true
		_run_reapply.call_deferred()


func _run_reapply() -> void:
	_reapply_scheduled = false
	var scene: Node = get_tree().current_scene
	if scene != null:
		_apply_for_scene(scene, tuner == null)


## The overlay hotkey: Alt+<key> (default `, rebindable in the
## overlay). Detected in `_input` — the autoload keeps itself as the LAST root
## child so its `_input` runs before any host node's `_input`, which is what
## lets it survive games that consume keys (their UIs commonly
## `accept_event()` them). Toggles the tuner session.
func _input(event: InputEvent) -> void:
	if store == null or not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if not key.pressed or key.echo:
		return
	# While a rebind capture is active the session's shim owns the keys.
	if tuner != null and tuner.hotkey_capture:
		return
	if key.physical_keycode != _hotkey_key or not _mods_match(key):
		return
	if GRTConfigStore.is_exported() and not meta_get("overlay_in_export", false):
		return  # Shipping build with the overlay disabled: ignore the hotkey.
	if tuner == null:
		open_tuner()
	else:
		close_tuner()
	get_viewport().set_input_as_handled()


## The event's modifiers must match the stored binding exactly, so the plain
## key (and other modifier combos) never trigger the overlay by accident.
func _mods_match(key: InputEventKey) -> bool:
	return key.ctrl_pressed == bool(_hotkey_mods & 1) \
			and key.alt_pressed == bool(_hotkey_mods & 2) \
			and key.shift_pressed == bool(_hotkey_mods & 4) \
			and key.meta_pressed == bool(_hotkey_mods & 8)


static func plugin_enabled() -> bool:
	var enabled: PackedStringArray = ProjectSettings.get_setting(
			"editor_plugins/enabled", PackedStringArray())
	return enabled.has(PLUGIN_PATH)


## Creates the tuner session. No-op while one is open, and in exported builds
## while the overlay is disabled.
func open_tuner() -> void:
	if tuner != null or store == null:
		return
	if GRTConfigStore.is_exported() and not meta_get("overlay_in_export", false):
		return
	tuner = GRTTuner.new()
	tuner.name = "GRTTuner"
	tuner.autoload = self
	add_child(tuner)
	GRTLog.debug("tuner session opened")


## Closes the tuner session. The session's _exit_tree restores the pause
## state, mouse mode and the providers' camera.
func close_tuner() -> void:
	if tuner == null:
		return
	var session: GRTTuner = tuner
	tuner = null
	session._closing = true
	session.queue_free()
	GRTLog.debug("tuner session closed")


## Re-reads the overlay meta from the store (after an external ini change or
## a store reload) and announces it, so open panels refresh their labels.
func reload_meta() -> void:
	if store == null:
		return
	_tuner_meta = store.load_tuner()
	_hotkey_key = int(_tuner_meta.get("hotkey_key", META_DEFAULTS["hotkey_key"]))
	_hotkey_mods = int(_tuner_meta.get("hotkey_mods", META_DEFAULTS["hotkey_mods"]))
	tuner_meta_changed.emit("hotkey_key")
	GRTLog.debug("meta reloaded: %s" % _tuner_meta)


## Reads one overlay meta setting, falling back to the canonical default.
func meta_get(key: String, default: Variant = null) -> Variant:
	if _tuner_meta.has(key):
		return _tuner_meta[key]
	return META_DEFAULTS.get(key, default)


## Writes one overlay meta setting (persisted immediately in the ini's
## [global] "tuner" dict — meta settings are the overlay's own state and are
## not gated by the persist toggle).
func set_tuner_meta(key: String, value: Variant) -> void:
	if store == null:
		return
	_tuner_meta[key] = value
	if key == "hotkey_key":
		_hotkey_key = int(value)
	elif key == "hotkey_mods":
		_hotkey_mods = int(value)
	store.save_tuner(_tuner_meta)
	tuner_meta_changed.emit(key)


## The effects model is shared: the tuner session, the overlay and explicit API
## calls all go through this one instance.
func ensure_effects(env: Environment, camera: Camera3D) -> GRTEffects:
	if effects == null:
		effects = GRTEffects.new()
		effects.name = "GRTEffects"
		add_child(effects)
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
		add_child(toggles)
	toggles.configure(env, lights, level_root)
	return toggles


func ensure_render_options(viewport: Viewport, env: Environment,
		sun: DirectionalLight3D) -> GRTRenderOptions:
	if render_options == null:
		render_options = GRTRenderOptions.new()
		render_options.name = "GRTRenderOptions"
		add_child(render_options)
	render_options.configure(viewport, env, sun)
	return render_options


## Writes the full current state of every provider into one scope section.
## Effects and toggles share the "ao" dict so the on-disk shape is unchanged.
func save_settings(section: String, source_effects: GRTEffects,
		source_toggles: GRTSceneToggles, options: GRTRenderOptions) -> void:
	if store == null:
		return
	store.set_value(section, "render", options.serialize())
	var ao_data: Dictionary = source_effects.serialize()
	ao_data["toggles"] = source_toggles.serialize()
	store.set_value(section, "ao", ao_data)
	store.save()


## Applies the saved config for `scene`. `scene` may be null when the apply
## runs before Main::start has assigned the current scene: the scan then falls
## back to the root window (the scene's WorldEnvironment and camera are under
## it) and only the [global] section applies. When `allow_restore` is false (a
## tuner session is open) the providers are still wired to the scene's
## environment but saved state is not re-applied over the operator's live
## changes. The restore itself is gated by the overlay's "load environment
## settings at start" setting; reading the scene's existing SSAO (adoption)
## always happens so the panel mirrors reality.
func _apply_for_scene(scene: Node = null, allow_restore: bool = true) -> void:
	var scan_root: Node = scene if scene != null else get_tree().root
	var env: Environment = GRTScene.find_environment(scan_root)
	if env == null:
		GRTLog.debug("apply: no environment found for scene=%s" % scene)
		return
	var sun: DirectionalLight3D = GRTScene.find_sun(scan_root)
	var lights: Array[DirectionalLight3D] = GRTScene.find_lights(get_tree().root)
	var viewport: Viewport = scan_root.get_viewport()
	var options: GRTRenderOptions = ensure_render_options(viewport, env, sun)
	# While a session is open its fly camera owns the view; otherwise the
	# game's current camera hosts the effects.
	var camera: Camera3D = GRTScene.find_camera(scan_root)
	if tuner != null and tuner.camera != null:
		camera = tuner.camera
	var level_root: Node = scene if scene != null else scan_root
	var manager: GRTEffects = ensure_effects(env, camera)
	var scene_toggles: GRTSceneToggles = ensure_toggles(env, lights, level_root)
	var restore_on: bool = allow_restore and meta_get("apply_at_start", true)
	GRTLog.debug("apply: scene=%s env=%s camera=%s session=%s restore=%s" % [scene,
			env, camera, tuner != null, restore_on])
	if not restore_on:
		return
	var section: String = GRTConfigStore.scene_section_for(scene)
	# Global first, then the scene's section overrides per key.
	var scopes: Array[String] = [GRTConfigStore.GLOBAL_SECTION]
	if section != GRTConfigStore.GLOBAL_SECTION:
		scopes.append(section)
	for scope: String in scopes:
		var render_data: Dictionary = store.get_value(scope, "render", {})
		if not render_data.is_empty():
			options.restore(render_data)
		var ao_data: Dictionary = store.get_value(scope, "ao", {})
		if not ao_data.is_empty():
			# Scene toggles first: the effects' state_restored signal (the UI
			# refresh hook) then fires with every provider already restored.
			scene_toggles.restore(ao_data)
			manager.restore(ao_data)
			GRTLog.debug("apply: restored ao mode=%s from [%s]"
					% [manager.get_mode(), scope])


func _notification(what: int) -> void:
	# A quit with pending writes must not lose them: the tuner's deferred
	# save would never run once the tree is being torn down.
	if what == NOTIFICATION_WM_CLOSE_REQUEST and store != null:
		store.save()
