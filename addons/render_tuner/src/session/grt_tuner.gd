class_name GRTTuner
extends Node
## The in-game tuner session, created on demand by the GRT autoload when the
## operator presses the overlay hotkey. There is no scene node to add: a host
## installs the plugin and the autoload, and GRT consumes nothing until the
## session opens.
##
## Opening: pauses the tree, captures the mouse, spawns a GRTFlyCamera that
## copies the currently active camera's transform and FOV, and builds the
## settings panel, HUD and root-level input shim in a CanvasLayer raised above
## the game's UI. Closing (X button or the hotkey again) frees all of that,
## restores the pre-open pause state and mouse mode, and hands the effects and
## scene toggles back to the game's current camera.
##
## The fly camera never shows the host's depth of field (it carries its own
## copy of the camera attributes with both DOF directions forced off), and the
## panel/HUD use Godot's built-in default theme so a host project theme cannot
## restyle them. Hotkeys are raw physical keycodes — the host InputMap is
## neither used nor modified, and quitting the game stays the host's job.

## Where the panel writes: all scenes (global) or overrides for this scene.
enum Scope { GLOBAL, THIS_SCENE }

## Never put the tuner UI below this canvas layer. It is raised above the
## highest existing game CanvasLayer so the panel always gets input first.
const UI_LAYER_MIN := 64

## The GRT autoload that owns this session. Set before the node enters the
## tree; provides the shared providers and the ini store.
var autoload: GRTAutoload
## When false, panel changes stay session-only (testing): nothing is written
## to grt_config.ini. Seeded from the overlay's persist preference at open;
## tools may also set it directly without touching the stored preference.
var persist: bool = true
## When true, the next pressed key is captured as the new overlay hotkey
## (Esc cancels). Driven by the panel's hotkey button, forwarded by the
## input shim.
var hotkey_capture: bool = false

## Where the panel writes: all scenes (global) or overrides for this scene.
var scope: int = Scope.GLOBAL

var effects: GRTEffects
var toggles: GRTSceneToggles
## The host view the session drives: level root, environment, sun and lights.
## Its camera is the session's fly camera while the session is open.
var scene: GRTScene
var camera: GRTFlyCamera
var panel: GRTPanel
var hud: GRTHud
var _mouse_captured: bool = false
var _save_queued: bool = false
## Host state captured at open and restored at close.
var _was_paused: bool = false
var _prev_mouse_mode: Input.MouseMode = Input.MOUSE_MODE_VISIBLE
## The game's current camera at open. Restored at close: the fly camera took
## "current" from it, so handing the view back is part of teardown.
var _prev_camera: Camera3D
## The engine's built-in default theme, assigned to the panel and HUD roots.
## An empty Theme is not enough: theme lookups walk past themes that lack an
## item, so the game's project theme would still style everything. Assigning
## the built-in default satisfies every lookup at the tuner's roots and stops
## the chain there.
var _default_theme: Theme
var _ui_layer: CanvasLayer
var _input_shim: GRTInputShim
## True while this session is being closed by the autoload: only then does
## `_exit_tree` restore the host state (a quit tears the whole tree down and
## the parents are busy mid-removal — nothing to restore, writes to flush).
var _closing: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	# Host state snapshot: closing restores exactly these, so a game that was
	# already paused stays paused after the tuner goes away.
	_was_paused = get_tree().paused
	_prev_mouse_mode = Input.mouse_mode
	# The game's camera may live in a SubViewport (a game rendering its 3D
	# through one has no camera in the root window): search every viewport.
	_prev_camera = GRTScene.find_camera(get_tree().root)
	# The session always opens in mouse-free mode (the host may have captured
	# it before the overlay came up): the snapshot above restores whatever the
	# host had at close.
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	scene = GRTScene.new()
	scene.level_root = get_tree().current_scene
	scene.environment = GRTScene.resolve_environment(scene.level_root,
			get_tree().root, _prev_camera)
	scene.sun = GRTScene.resolve_sun(scene.level_root, get_tree().root, _prev_camera)
	scene.lights = GRTScene.find_lights(get_tree().root,
			GRTScene.camera_world(_prev_camera))
	persist = bool(autoload.prefs.get_value("persist", true))
	# The fly camera starts where the game's view is right now: transform, FOV
	# and render setup copied from whatever camera is current at open, and it
	# lives in the viewport that actually shows the game's 3D.
	camera = GRTFlyCamera.spawn(_prev_camera,
			GRTScene.find_game_viewport(get_tree().root))
	scene.camera = camera
	_wire_camera()
	autoload.ensure_settings(scene.environment, _game_viewport(), scene.sun)
	effects = autoload.ensure_effects(scene.environment, camera)
	toggles = autoload.ensure_toggles(scene.environment, scene.lights,
			scene.level_root)

	_create_ui_layer()
	_build_ui.call_deferred()

	effects.selection_changed.connect(_queue_save)
	toggles.feature_state_changed.connect(_queue_save)
	autoload.settings.settings_changed.connect(_queue_save)

	# Re-check the layer priority and state once the tree settles.
	_reconcile.call_deferred()

	# The session opens in mouse-free mode so the operator can use the panel
	# right away; clicking the game view recaptures it for flying.
	get_tree().paused = true


## Keeps the tuner in control of the view and of the pause state. Host code
## can undo both while the session is open: a game may spawn its own camera
## and unpause the tree once loading finishes. Without this, the game's camera
## renders and the panel/effects drive a camera that is not on screen.
func _process(_delta: float) -> void:
	if not get_tree().paused:
		get_tree().paused = true
	# A host UI may make the mouse visible on motion; keep it captured while
	# the user has not explicitly released it for panel interaction.
	if _mouse_captured and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	if camera != null and is_instance_valid(camera):
		# Compare within the camera's own viewport: a SubViewport-hosted game
		# renders through a different viewport than the tuner lives in.
		if camera.get_viewport().get_camera_3d() != camera:
			camera.make_current()
	# Per-frame checks are property reads only — never tree scans: a scan of
	# a large game tree (find_children walks every node and its script chain)
	# costs hundreds of ms and hitches the frame. Structural changes (cameras,
	# lights, environments, canvas layers, viewports entering or leaving)
	# arrive as tree events through the autoload instead (refresh_from_tree).
	var stale: bool = (scene.sun != null and not is_instance_valid(scene.sun)) \
			or (effects != null and effects._camera != camera)
	if camera != null and is_instance_valid(camera):
		# The host swapping its camera environment/attributes (day/night,
		# interiors) or its world's environment.
		camera.sync_from_host(_prev_camera)
		var live_env: Environment = GRTScene.camera_environment(camera)
		if live_env != null and live_env != scene.environment:
			stale = true
	if stale:
		_refresh_scene_refs()


## Tree-event hook (driven by the autoload's node_added/node_removed filter):
## re-resolves the host view and the UI layer's priority once per burst of
## structural changes.
func refresh_from_tree() -> void:
	_refresh_scene_refs()
	_refresh_ui_layer()


func _exit_tree() -> void:
	if not _closing:
		# Tree teardown (quit): flush pending writes; the host state does not
		# need restoring and the parents are busy mid-removal.
		if _save_queued:
			_save()
		return
	if _ui_layer != null and is_instance_valid(_ui_layer):
		_ui_layer.queue_free()
	_ui_layer = null
	panel = null
	hud = null
	_input_shim = null
	# Free the fly camera BEFORE resolving the hand-back: a queue_free would
	# leave it current for one more frame and the effects would keep a camera
	# that is about to die (its attached effect dying with it).
	var cam_viewport: Viewport = null
	if camera != null and is_instance_valid(camera):
		cam_viewport = camera.get_viewport()
		camera.free()  # free() detaches; the parent may already be gone at quit
	camera = null
	# Give the view back to the game's camera, then hand the effects over to
	# it (the effects re-attach their active module to that camera).
	if _prev_camera != null and is_instance_valid(_prev_camera):
		_prev_camera.make_current()
	var hand_back: Camera3D = _prev_camera if _prev_camera != null \
			and is_instance_valid(_prev_camera) else null
	if hand_back == null and cam_viewport != null:
		hand_back = cam_viewport.get_camera_3d()
	if scene != null:
		scene.camera = hand_back
		if effects != null:
			effects.configure(scene.environment, hand_back)
		if toggles != null:
			toggles.configure(scene.environment,
					GRTScene.find_lights(get_tree().root), scene.level_root)
	get_tree().paused = _was_paused
	Input.set_mouse_mode(_prev_mouse_mode)
	_mouse_captured = false
	# Flush a pending deferred save immediately, and retry any write that
	# failed earlier (a locked file on close would otherwise lose the change:
	# the store keeps its dirty state until a save succeeds).
	if _save_queued:
		_save()
	elif autoload.store != null:
		autoload.store.save()


## The operator asked to close (X button). The autoload owns the lifecycle.
func request_close() -> void:
	autoload.close_tuner()


## Re-points the tuner at the scene's live environment, sun and root after a
## host swap. The effects, toggles and render options keep their state; only
## their providers change. Returns true when something changed.
func _refresh_scene_refs() -> bool:
	if not is_inside_tree() or scene == null:
		return false
	if scene.level_root == null or not is_instance_valid(scene.level_root):
		scene.level_root = get_tree().current_scene
	var attrs_changed: bool = false
	if camera != null and is_instance_valid(camera):
		attrs_changed = camera.sync_from_host(_prev_camera)
	# The effects' camera must be ours while the session owns the view.
	var camera_mine: bool = effects == null or effects._camera == camera
	var changed: bool = scene.resolve(scene.level_root, get_tree().root, camera)
	if not changed and camera_mine:
		return attrs_changed
	if effects != null:
		effects.configure(scene.environment, camera)
	if toggles != null:
		toggles.configure(scene.environment, scene.lights, scene.level_root)
	# Re-point the settings providers at the live environment/viewport/sun
	# (a target change captures a fresh baseline and replays the overrides).
	autoload.ensure_settings(scene.environment, _game_viewport(), scene.sun)
	if panel != null:
		panel.retarget_sun(scene.sun)
	return true


## Deferred tidy-up once the scene tree has finished setting up.
func _reconcile() -> void:
	_refresh_scene_refs()
	_refresh_ui_layer()
	if not get_tree().paused:
		get_tree().paused = true
	if camera != null and is_instance_valid(camera):
		camera.make_current()


## Creates the tuner UI layer at the root window and raises it above every
## existing game CanvasLayer. A game that renders through a SubViewport keeps
## its HUD in root layers; a CanvasLayer inside the SubViewport would render
## below them. The autoload owns the root-child ORDER (this layer ends up
## second-to-last, right before the autoload, so the shim's `_input` runs
## before the host's UI); this function only manages the layer VALUE.
func _create_ui_layer() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.name = "GRTUI"
	_ui_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	# The root can still be busy adding the scene's own children (add_child
	# then fails with "Parent node is busy setting up children"), so queue the
	# attachment and let _build_ui wait for it.
	get_tree().root.add_child.call_deferred(_ui_layer)


## Builds the panel, HUD and input shim into the root UI layer. Deferred from
## _ready, and re-deferred until the layer has actually entered the tree.
func _build_ui() -> void:
	if _ui_layer == null or not is_instance_valid(_ui_layer):
		return
	if not _ui_layer.is_inside_tree():
		_build_ui.call_deferred()
		return
	_refresh_scene_refs()
	_refresh_ui_layer()
	# ThemeDB.get_default_theme() exists from 4.2 on (ClassDB-guarded for
	# safety); the empty-Theme fallback keeps older runtimes parse-safe.
	if ClassDB.class_has_method("ThemeDB", "get_default_theme"):
		_default_theme = ThemeDB.get_default_theme()
	else:
		_default_theme = Theme.new()
	panel = GRTPanel.new()
	panel.name = "GRTPanel"
	panel.theme = _default_theme
	_ui_layer.add_child(panel, true)
	panel.setup(effects, toggles, camera, scene.sun, autoload.settings)
	panel.setup_tuner(self)
	hud = GRTHud.new()
	hud.name = "GRTHud"
	hud.theme = _default_theme
	_ui_layer.add_child(hud, true)
	hud.setup(effects, camera)
	_input_shim = GRTInputShim.new()
	_input_shim.name = "GRTInput"
	_input_shim.tuner = self
	_input_shim.camera = camera
	_input_shim.ui_layer = _ui_layer
	_ui_layer.add_child(_input_shim, true)


## Keeps the tuner UI layer's VALUE above every game CanvasLayer in the root
## viewport (re-scanned when a CanvasLayer enters the tree; the autoload owns the layer's
## root-child position).
func _refresh_ui_layer() -> void:
	if _ui_layer == null or not is_instance_valid(_ui_layer):
		return
	var top: int = 0
	# Game CanvasLayers are usually nested under the main scene, not direct
	# children of the root, so scan the whole tree but only count layers in the
	# root viewport (a layer inside a SubViewport cannot cover our UI).
	for node: Node in get_tree().root.find_children("*", "CanvasLayer", true, false):
		var layer_node := node as CanvasLayer
		if layer_node == null or layer_node == _ui_layer:
			continue
		if layer_node.get_viewport() == get_tree().root:
			top = maxi(top, layer_node.layer)
	_ui_layer.layer = maxi(UI_LAYER_MIN, top + 1)


func _wire_camera() -> void:
	if camera == null:
		return
	# The session is PROCESS_MODE_ALWAYS so the camera can fly while the game
	# is paused.
	camera.process_mode = Node.PROCESS_MODE_ALWAYS
	camera.set_physics_process(true)
	# The root input shim normally consumes mouse look and the wheel before
	# the game's UI sees it. The camera's own handler stays on as a fallback;
	# a handled event never reaches _unhandled_input, so the look is not
	# applied twice.
	camera.set_process_unhandled_input(true)
	camera.sync_orientation()
	camera.sync_from_host(_prev_camera)
	camera.save_home_pose()


## The viewport that renders the game's 3D: the fly camera's (it is spawned
## there), else the game viewport search's answer.
func _game_viewport() -> Viewport:
	if camera != null and is_instance_valid(camera) and camera.is_inside_tree():
		return camera.get_viewport()
	return GRTScene.find_game_viewport(get_tree().root)


func _build_scope_selector() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var label := Label.new()
	label.text = "Save scope"
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var select := OptionButton.new()
	select.focus_mode = Control.FOCUS_NONE
	select.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	select.add_item("Global (all scenes)")
	select.add_item("This scene")
	select.item_selected.connect(func(index: int) -> void:
		scope = Scope.GLOBAL if index == 0 else Scope.THIS_SCENE
	)
	row.add_child(label, true)
	row.add_child(select, true)
	return row


## Raw-key hotkeys, shared by the root input shim (which runs before the
## game's UI) and the fallback _unhandled_input. Returns true when consumed.
func handle_key(event: InputEvent) -> bool:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return false
	match event.physical_keycode:
		KEY_F11:
			_toggle_fullscreen()
		KEY_F9:
			if panel != null:
				panel.visible = not panel.visible
		KEY_F12:
			if hud != null:
				hud.visible = not hud.visible
		KEY_ESCAPE:
			if _mouse_captured:
				release_mouse()
			else:
				capture_mouse()
		KEY_R:
			camera.reset_pose()
		KEY_T:
			toggles.toggle_textures()
		KEY_L:
			toggles.toggle_lighting()
		KEY_K:
			toggles.toggle_sky()
		KEY_1, KEY_2, KEY_3, KEY_4:
			var ids: Array[String] = effects.available_effects("ao")
			var index: int = event.physical_keycode - KEY_1
			if index >= 0 and index < ids.size():
				effects.set_effect("ao", ids[index])
		KEY_TAB:
			var ids: Array[String] = effects.available_effects("ao")
			if ids.size() > 0:
				var index: int = ids.find(effects.get_effect("ao"))
				effects.set_effect("ao", ids[(index + 1) % ids.size()])
		_:
			return false  # Not ours: let the (paused) game's autoloads see it.
	return true


func _unhandled_input(event: InputEvent) -> void:
	# Keys are normally consumed by the root input shim; this is the fallback
	# for a session whose shim could not be created.
	if event is InputEventKey:
		if handle_key(event):
			get_viewport().set_input_as_handled()
		return
	# Mouse buttons stay out of _input so clicks on the panel reach its GUI
	# controls. Clicking the 3D view while the mouse is released recaptures it.
	if not (event is InputEventMouseButton) or not event.pressed:
		return
	if event.button_index == MOUSE_BUTTON_RIGHT and _mouse_captured:
		release_mouse()
		get_viewport().set_input_as_handled()
	elif not _mouse_captured and event.button_index in [MOUSE_BUTTON_LEFT,
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		capture_mouse()
		get_viewport().set_input_as_handled()


## Starts hotkey rebinding: the next pressed key (with whatever modifiers are
## held) becomes the overlay hotkey (Esc cancels). The input shim forwards the
## key event here.
func begin_hotkey_capture() -> void:
	hotkey_capture = true
	if panel != null:
		panel.set_hotkey_capturing(true)


func capture_hotkey_key(event: InputEventKey) -> void:
	# Modifier keys are held, not pressed as the binding: accepting one would
	# swallow every combo (Ctrl+F1, Alt+`) and store e.g. "Ctrl" as the whole
	# hotkey. The capture stays armed until a real key arrives; Esc cancels.
	if event.physical_keycode in [KEY_SHIFT, KEY_CTRL, KEY_META, KEY_ALT]:
		return
	hotkey_capture = false
	if panel != null:
		panel.set_hotkey_capturing(false)
	if event.physical_keycode == KEY_ESCAPE:
		return  # Cancel without changing the binding.
	var mods: int = (1 if event.ctrl_pressed else 0) \
			+ (2 if event.alt_pressed else 0) \
			+ (4 if event.shift_pressed else 0) \
			+ (8 if event.meta_pressed else 0)
	autoload.prefs.set_hotkey(event.physical_keycode, mods)
	if panel != null:
		panel.refresh_hotkey_label()


func capture_mouse() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	_mouse_captured = true


func release_mouse() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_mouse_captured = false


func _toggle_fullscreen() -> void:
	var win: Window = get_window()
	if win.mode == Window.MODE_FULLSCREEN or win.mode == Window.MODE_EXCLUSIVE_FULLSCREEN:
		win.mode = Window.MODE_WINDOWED
	else:
		win.mode = Window.MODE_FULLSCREEN


## Batches a burst of setting changes into one ini write per frame. (Default
## arg so it can hang on signals with and without a parameter — the effects'
## selection_changed passes the family string, others pass nothing.)
func _queue_save(_detail: Variant = null) -> void:
	if _save_queued:
		return
	_save_queued = true
	_save.call_deferred()


func _save() -> void:
	_save_queued = false
	if not persist or effects == null or toggles == null \
			or autoload.settings == null:
		return
	if autoload.store == null:
		return
	var section: String = GRTConfigStore.GLOBAL_SECTION
	if scope == Scope.THIS_SCENE:
		section = GRTConfigStore.scene_section_for(get_tree().current_scene)
	autoload.save_state(section)
