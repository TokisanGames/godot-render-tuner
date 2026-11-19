class_name GRTTuner
extends Node
## The in-game tuner session, created on demand by the GRT autoload when the
## operator presses the overlay hotkey. There is no scene node to add: a host installs the plugin and
## the autoload, and GRT consumes nothing until the session opens.
##
## Opening: pauses the tree, captures the mouse, spawns a GRTFlyCamera that
## copies the currently active camera's transform and FOV, and builds the
## settings panel, HUD and root-level input catcher in a CanvasLayer raised
## above the game's UI. Closing (X button or the hotkey again) frees all of
## that, restores the pre-open pause state and mouse mode, and hands the AO
## manager's camera back to the game's current camera.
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
## Re-scan CanvasLayers this often for one added above the tuner after startup.
const UI_LAYER_RECHECK := 2.0

## The GRT autoload that owns this session. Set before the node enters the
## tree; provides the shared providers and the ini store.
var runtime: GRTRuntime
## When false, panel changes stay session-only (testing): nothing is written
## to grt_config.ini. Seeded from the overlay's meta setting at open; tools
## may also set it directly without touching the stored meta.
var persist: bool = true
## When true, the next pressed key is captured as the new overlay hotkey
## (Esc cancels). Driven by the panel's hotkey button, forwarded by the
## input catcher.
var hotkey_capture: bool = false

## Where the panel writes: all scenes (global) or overrides for this scene.
var scope: int = Scope.GLOBAL

var ao_manager: GRTAOManager
var render_options: GRTRenderOptions
var camera: GRTFlyCamera
var sun: DirectionalLight3D
var environment: Environment
## The subtree the AO manager's textures-off visualization walks: the scene
## the session was opened over.
var level_root: Node
var panel: GRTPanel
var hud: GRTOverlay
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
var _input_catcher: GRTInputCatcher
## The camera attributes the fly camera's copy was made from, so a host that
## swaps its WorldEnvironment (and its attributes) gets re-synced.
var _attrs_source: CameraAttributes
var _ui_layer_recheck: float = UI_LAYER_RECHECK


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	# Host state snapshot: closing restores exactly these, so a game that was
	# already paused stays paused after the tuner goes away.
	_was_paused = get_tree().paused
	_prev_mouse_mode = Input.mouse_mode
	_prev_camera = get_viewport().get_camera_3d()
	# The session always opens in mouse-free mode (the host may have captured
	# it before the overlay came up): the snapshot above restores whatever the
	# host had at close.
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	level_root = get_tree().current_scene
	environment = _resolve_environment()
	sun = _resolve_sun()
	persist = runtime.meta_get("persist", true)
	# The fly camera starts where the game's view is right now: transform and
	# FOV copied from whatever camera is current at open.
	camera = _spawn_camera(_prev_camera)
	_wire_camera()
	ao_manager = runtime.ensure_ao_manager(environment,
			GRTRuntime.find_lights(get_tree().root), camera, level_root)
	render_options = runtime.ensure_render_options(get_viewport(), environment,
			sun)

	_create_ui_layer()
	_build_ui.call_deferred()

	ao_manager.mode_changed.connect(_queue_save)
	ao_manager.mode_settings_changed.connect(_queue_save)
	ao_manager.feature_state_changed.connect(_queue_save)
	render_options.settings_changed.connect(_queue_save)

	# Re-check the layer priority and state once the tree settles.
	_reconcile.call_deferred()

	# The session opens in mouse-free mode so the operator can use the panel
	# right away; clicking the game view recaptures it for flying.
	get_tree().paused = true


## Keeps the tuner in control of the view and of the pause state. Host code
## can undo both while the session is open: a game may spawn its own camera
## and unpause the tree once loading finishes. Without this, the game's camera
## renders and the panel/AO compositor drive a camera that is not on screen.
func _process(delta: float) -> void:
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
	# Re-point providers when the host swaps its scene contents or something
	# else has taken the AO manager's camera.
	if (sun != null and not is_instance_valid(sun)) \
			or (ao_manager != null and ao_manager._camera != camera):
		_refresh_scene_refs()
	_ui_layer_recheck -= delta
	if _ui_layer_recheck <= 0.0:
		_ui_layer_recheck = UI_LAYER_RECHECK
		_refresh_scene_refs()
		_refresh_ui_layer()


## The camera the AO manager should drive: the session's fly camera.
func _effective_camera() -> Camera3D:
	return camera if camera != null and is_instance_valid(camera) else null


## Tears the session down and restores the host state captured at open. Runs
## from _exit_tree, so every removal path (hotkey close, X button, quit)
## restores the game exactly once.
## True while this session is being closed by the runtime: only then does
## `_exit_tree` restore the host state (a quit tears the whole tree down and
## the parents are busy mid-removal — nothing to restore, writes to flush).
var _closing: bool = false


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
	_input_catcher = null
	# Free the fly camera BEFORE resolving the hand-back: a queue_free would
	# leave it current for one more frame and the manager would keep a camera
	# that is about to die (its attached effect dying with it).
	var cam_viewport: Viewport = null
	if camera != null and is_instance_valid(camera):
		cam_viewport = camera.get_viewport()
		camera.free()  # free() detaches; the parent may already be gone at quit
	camera = null
	# Give the view back to the game's camera, then hand the AO manager over
	# to it (the manager re-attaches its active effect to that camera).
	if _prev_camera != null and is_instance_valid(_prev_camera):
		_prev_camera.make_current()
	var hand_back: Camera3D = _prev_camera if _prev_camera != null \
			and is_instance_valid(_prev_camera) else null
	if hand_back == null and cam_viewport != null:
		hand_back = cam_viewport.get_camera_3d()
	if ao_manager != null:
		ao_manager.configure(environment,
				GRTRuntime.find_lights(get_tree().root), level_root, hand_back)
	get_tree().paused = _was_paused
	Input.set_mouse_mode(_prev_mouse_mode)
	_mouse_captured = false
	# Flush a pending deferred save immediately, and retry any write that
	# failed earlier (a locked file on close would otherwise lose the change:
	# the store keeps its dirty state until a save succeeds).
	if _save_queued:
		_save()
	elif runtime.store != null:
		runtime.store.save()


## The operator asked to close (X button). The runtime owns the lifecycle.
func request_close() -> void:
	runtime.close_tuner()


## Re-points the tuner at the scene's live environment, sun and root after a
## host swap. The AO manager and render options keep their state; only their
## providers change. Returns true when something changed.
func _refresh_scene_refs() -> bool:
	if not is_inside_tree():
		return false
	if level_root == null or not is_instance_valid(level_root):
		level_root = get_tree().current_scene
	var attrs_changed: bool = _sync_camera_attributes()
	var new_environment: Environment = _resolve_environment()
	var new_sun: DirectionalLight3D = _resolve_sun()
	# The AO manager's camera must be ours while the session owns the view.
	var camera_mine: bool = ao_manager == null or ao_manager._camera == camera
	if new_environment == environment and new_sun == sun and camera_mine:
		return attrs_changed
	environment = new_environment
	sun = new_sun
	if ao_manager != null:
		ao_manager.configure(environment,
				GRTRuntime.find_lights(get_tree().root), level_root, camera)
	if render_options != null:
		render_options.configure(get_viewport(), environment, sun)
	if panel != null:
		panel.retarget_sun(sun)
	return true


## The scene's live Environment, resolved in tiers: the level root's own
## WorldEnvironment first; then anywhere in the tree (a host may keep its
## Sky3D outside the scene — at the viewport level, in a SubViewport…); and
## finally the level's own world as a fallback. The tuner's viewport is used
## only as a last resort, because a SubViewport-hosted game renders a
## different world than the root one.
func _resolve_environment() -> Environment:
	var env: Environment = null
	if level_root != null and is_instance_valid(level_root):
		env = GRTRuntime.find_environment(level_root)
	if env == null:
		env = GRTRuntime.find_environment(get_tree().root)
	if env == null and level_root != null and is_instance_valid(level_root):
		env = GRTRuntime.find_environment(level_root.get_viewport())
	return env


## The scene's sun, resolved in the same tiers as the environment: the level
## root first, then anywhere in the tree (the host may rebuild its lighting
## outside the level root).
func _resolve_sun() -> DirectionalLight3D:
	if level_root != null and is_instance_valid(level_root):
		var scene_sun: DirectionalLight3D = GRTRuntime.find_sun(level_root)
		if scene_sun != null:
			return scene_sun
	for node: Node in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		var light := node as DirectionalLight3D
		if light != null:
			return light
	return null


## The fly camera must never show the host's depth of field. A camera without
## its own attributes inherits the World3D's camera_attributes (set by
## WorldEnvironment), and a host camera rig that drives DOF at runtime (an
## autofocus rig racks focus through that shared resource) would blur the
## tuner's view. Give the camera a copy of the host attributes with both DOF
## directions forced off, keeping exposure/auto-exposure. Re-synced when the
## host swaps its WorldEnvironment.
func _sync_camera_attributes() -> bool:
	if camera == null or not is_instance_valid(camera):
		return false
	var source: CameraAttributes = _find_world_attributes()
	if source == _attrs_source and (source == null) == (camera.attributes == null):
		return false
	_attrs_source = source
	if source == null:
		camera.attributes = null
		return true
	var copy: CameraAttributes = source.duplicate()
	copy.set("dof_blur_far_enabled", false)
	copy.set("dof_blur_near_enabled", false)
	camera.attributes = copy
	return true


## The attributes a camera without its own would inherit: the first
## WorldEnvironment's, scanning the level root first, then the whole viewport.
func _find_world_attributes() -> CameraAttributes:
	if level_root != null and is_instance_valid(level_root):
		for node: Node in level_root.find_children("*", "WorldEnvironment", true, false):
			var attrs: CameraAttributes = (node as WorldEnvironment).camera_attributes
			if attrs != null:
				return attrs
	var viewport: Viewport = get_viewport()
	if viewport == null:
		return null
	for node: Node in viewport.find_children("*", "WorldEnvironment", true, false):
		var attrs: CameraAttributes = (node as WorldEnvironment).camera_attributes
		if attrs != null:
			return attrs
	return null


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
## below them. The runtime owns the root-child ORDER (this layer ends up
## second-to-last, right before the autoload, so the catcher's `_input` runs
## before the host's UI); this function only manages the layer VALUE.
func _create_ui_layer() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.name = "GRTUI"
	_ui_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	# The root can still be busy adding the scene's own children (add_child
	# then fails with "Parent node is busy setting up children"), so queue the
	# attachment and let _build_ui wait for it.
	get_tree().root.add_child.call_deferred(_ui_layer)


## Builds the panel, HUD and input catcher into the root UI layer. Deferred
## from _ready, and re-deferred until the layer has actually entered the tree.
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
	_ui_layer.add_child(panel)
	panel.setup(ao_manager, camera, sun, render_options)
	panel.setup_tuner(self)
	hud = GRTOverlay.new()
	hud.name = "GRTOverlay"
	hud.theme = _default_theme
	_ui_layer.add_child(hud)
	hud.setup(ao_manager, camera)
	_input_catcher = GRTInputCatcher.new()
	_input_catcher.name = "GRTInput"
	_input_catcher.tuner = self
	_input_catcher.camera = camera
	_input_catcher.ui_layer = _ui_layer
	_ui_layer.add_child(_input_catcher)


## Keeps the tuner UI layer's VALUE above every game CanvasLayer in the root
## viewport (re-scanned on the periodic tick; the runtime owns the layer's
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


## Spawns the session's fly camera. The scene's active camera is only read for
## a starting pose, never reparented or reconfigured: that keeps cameras with
## custom scripts out of GRT's type assumptions. The camera is parented into
## the source camera's viewport when there is one — a SubViewport-hosted game
## renders through its own viewport, so the fly camera (and the AO compositor
## effect on it) must live there to be visible.
func _spawn_camera(from: Camera3D = null) -> GRTFlyCamera:
	var fly := GRTFlyCamera.new()
	fly.name = "GRTFlyCamera"
	# Parent next to the source camera's viewport so the fly view renders in
	# the same world the game renders; the session itself is the fallback for
	# a game with no camera at all.
	var parent: Node = self
	if from != null and is_instance_valid(from) and from.get_viewport() != null:
		parent = from.get_viewport()
	parent.add_child(fly)
	if from != null:
		_copy_camera_pose(fly, from)
	else:
		fly.position = Vector3(0.0, 1.8, 5.0)
		fly.look_at(Vector3(0.0, 1.0, 0.0))
		fly.sync_orientation()
		fly.save_home_pose()
	fly.make_current()
	# Host code may reassign the current camera right after; re-assert once
	# the tree settles.
	fly.call_deferred("make_current")
	return fly


func _copy_camera_pose(target: GRTFlyCamera, from: Camera3D) -> void:
	target.global_transform = from.global_transform
	# A cutscene/telephoto FOV is unusable for flying; keep the fly camera
	# default unless the source FOV is already in its range.
	if from.fov >= target.min_fov and from.fov <= target.max_fov:
		target.fov = from.fov
	target.sync_orientation()
	target.save_home_pose()


func _wire_camera() -> void:
	if camera == null:
		return
	# The session is PROCESS_MODE_ALWAYS so the camera can fly while the game
	# is paused.
	camera.process_mode = Node.PROCESS_MODE_ALWAYS
	camera.set_physics_process(true)
	# The root input catcher normally consumes mouse look and the wheel before
	# the game's UI sees it. The camera's own handler stays on as a fallback;
	# a handled event never reaches _unhandled_input, so the look is not
	# applied twice.
	camera.set_process_unhandled_input(true)
	camera.sync_orientation()
	camera.save_home_pose()
	_sync_camera_attributes()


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
	row.add_child(label)
	row.add_child(select)
	return row


## Raw-key hotkeys, shared by the root input catcher (which runs before the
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
			ao_manager.toggle_textures()
		KEY_L:
			ao_manager.toggle_lighting()
		KEY_K:
			ao_manager.toggle_sky()
		KEY_1, KEY_2, KEY_3, KEY_4:
			var modes: Array[int] = ao_manager.available_modes
			var index: int = event.physical_keycode - KEY_1
			if index >= 0 and index < modes.size():
				ao_manager.set_mode(modes[index])
		KEY_TAB:
			var modes: Array[int] = ao_manager.available_modes
			if modes.size() > 0:
				var index: int = modes.find(ao_manager.get_mode())
				ao_manager.set_mode(modes[(index + 1) % modes.size()])
		_:
			return false  # Not ours: let the (paused) game's autoloads see it.
	return true


func _unhandled_input(event: InputEvent) -> void:
	# Keys are normally consumed by the root input catcher; this is the
	# fallback for a session whose catcher could not be created.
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
## held) becomes the overlay hotkey (Esc cancels). The input catcher forwards
## the key event here.
func begin_hotkey_capture() -> void:
	hotkey_capture = true
	if panel != null:
		panel.set_hotkey_capturing(true)


func capture_hotkey_key(event: InputEventKey) -> void:
	hotkey_capture = false
	if panel != null:
		panel.set_hotkey_capturing(false)
	if event.physical_keycode == KEY_ESCAPE:
		return  # Cancel without changing the binding.
	var mods: int = (1 if event.ctrl_pressed else 0) \
			+ (2 if event.alt_pressed else 0) \
			+ (4 if event.shift_pressed else 0) \
			+ (8 if event.meta_pressed else 0)
	runtime.set_tuner_meta("hotkey_key", event.physical_keycode)
	runtime.set_tuner_meta("hotkey_mods", mods)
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
## arg so it can hang on signals with and without a mode parameter.)
func _queue_save(_mode: int = 0) -> void:
	if _save_queued:
		return
	_save_queued = true
	_save.call_deferred()


func _save() -> void:
	_save_queued = false
	if not persist or ao_manager == null or render_options == null:
		return
	if runtime.store == null:
		return
	var section: String = GRTConfigStore.GLOBAL_SECTION
	if scope == Scope.THIS_SCENE:
		section = GRTConfigStore.scene_section_for(get_tree().current_scene)
	runtime.save_settings(section, ao_manager, render_options)
