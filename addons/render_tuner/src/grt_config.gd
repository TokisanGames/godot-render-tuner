class_name GRTConfig
extends Node
## Opt-in configurator for Godot Render Tuner. Add this node to a scene to
## get the in-game settings panel, performance HUD and fly camera, and to put
## the tree into configurator mode: the game is paused, the mouse starts
## captured for flying, and hotkeys are handled here with raw keycodes — the
## host project's InputMap is neither used nor modified, and F11 always
## toggles fullscreen even if the game binds it to something else. F8 always
## quits, while takeover is on.
##
## GRTConfig spawns its own GRTFlyCamera and makes it current. Cameras already
## in the scene are never used or modified, so a game camera with a custom
## script (a physical DOF rig, for example) cannot break the tuner. A plain
## Camera3D is treated as a deliberate starting-pose marker; a scripted camera
## (player rig, cutscene, physical DOF camera) is not. If a game marks its own
## camera current after this node's _ready, GRT copies its pose once — unless
## the user has already started flying — and then re-asserts its own camera.
##
## The panel and HUD live in a root CanvasLayer above the game's UI, so a game
## that renders through a SubViewport (with its HUD in root CanvasLayers)
## cannot cover the tuner or steal its clicks. A root-level input catcher
## forwards mouse look, wheel FOV and the raw-key hotkeys before the game's
## UI sees them.
##
## With takeover off the node stands down and the game runs exactly as if the
## node were not in the scene: no pause, no mouse capture, no hotkeys, no UI,
## no camera of our own. Saved grt_config.ini settings still apply — the AO
## compositor effect attaches to the game's current camera and follows it, so
## tuning done earlier keeps showing while the game runs.
##
## Without this node nothing is ever displayed: the GRT autoload still
## applies grt_config.ini at startup, but no UI is created.
##
## Settings edited in the panel are saved to grt_config.ini in the selected
## scope ([global] or the scene's own section) as they change.

## Plugin version
@export_custom(PROPERTY_HINT_NONE, "", PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_READ_ONLY)
var version: String = "0.2.0"

enum Scope { GLOBAL, THIS_SCENE }

## Never put the tuner UI below this canvas layer. It is raised above the
## highest existing game CanvasLayer so the panel always gets input first.
const UI_LAYER_MIN := 64
## How long to wait for the game to make its own camera current before giving
## up on adopting its pose.
const POSE_CATCHUP_SECONDS := 8.0
## Re-scan CanvasLayers this often for one added above the tuner after startup.
const UI_LAYER_RECHECK := 2.0

## Pause the tree, capture the mouse for flying, bind the hotkeys, own the
## camera and show the panel/HUD. This is the configurator mode. Turn OFF to
## stand the node down: the game runs exactly as if the node were not in the
## scene (no pause, no capture, no hotkeys, no UI, no camera of ours), while
## saved grt_config.ini settings still apply to the game's own view.
@export var takeover: bool = true
## Let the spawned camera fly. Turn off to keep it still at its starting pose.
@export var fly_camera: bool = true
@export var show_panel: bool = true
@export var show_hud: bool = true
## AO mode set at startup when no saved config provides one. Disabled means
## "leave the scene's existing environment alone"; an environment that already
## has SSAO on is adopted as SSAO without changing its settings.
@export var default_ao_mode: int = GRTAOManager.Mode.DISABLED
## Save setting changes to grt_config.ini as they happen. Tools turn this
## off to keep the project's ini untouched during verification runs.
@export var persist: bool = true

## Where the panel writes: all scenes (global) or overrides for this scene.
var scope: int = Scope.GLOBAL

var ao_manager: GRTAOManager
var render_options: GRTRenderOptions
var camera: GRTFlyCamera
var sun: DirectionalLight3D
var environment: Environment
## The subtree the AO manager's textures-off visualization walks: the scene
## root this node belongs to.
var level_root: Node
var panel: GRTPanel
var hud: GRTOverlay
var _mouse_captured: bool = false
var _save_queued: bool = false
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
## The camera that was active when this node woke up. A scripted one is game
## logic (a cutscene rig, typically) and must not seed the fly camera.
var _initial_camera: Camera3D
var _pose_seeded: bool = false
var _pose_catchup: float = POSE_CATCHUP_SECONDS
var _ui_layer_recheck: float = UI_LAYER_RECHECK
## The runtime autoload, resolved on first use. Falls back to a local
## instance if the autoload is absent (e.g. the plugin was disabled): the
## configurator keeps working with persistence, just without the startup
## applier.
var _grt: GRTRuntime


## Typed accessor instead of the `GRT` global: --check-only doesn't register
## autoload identifiers, and this covers a missing autoload gracefully.
func _get_grt() -> GRTRuntime:
	if _grt == null:
		_grt = get_node_or_null("/root/GRT") as GRTRuntime
	if _grt == null:
		_grt = GRTRuntime.new()
		_grt.name = "GRT"
		add_child(_grt)
	return _grt


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	for other: Node in get_tree().get_nodes_in_group("grt_config"):
		if other != self:
			push_warning("GRTConfig: another configurator is already active (%s), removing this one." % other.get_path())
			queue_free()
			return

	if not takeover:
		# Stand down: no pause, no mouse capture, no hotkeys, no UI and no
		# camera of our own — the game runs untouched. Providers are still
		# wired so saved settings apply to the game's own view; this node does
		# not join the grt_config group, so an active configurator elsewhere
		# is not confused by it.
		_stand_down()
		return
	add_to_group("grt_config")

	var grt: GRTRuntime = _get_grt()
	level_root = _scene_root()
	environment = _resolve_environment()
	sun = _resolve_sun()
	# A plain Camera3D is a pose marker; a scripted one is game logic (player
	# rig, cutscene, physical DOF camera) whose transform can be temporary.
	var active: Camera3D = GRTRuntime.find_camera(level_root)
	_initial_camera = active
	var pose_source: Camera3D = active if _is_pose_marker(active) else null
	camera = _spawn_camera(pose_source)
	_pose_seeded = pose_source != null
	ao_manager = grt.ensure_ao_manager(environment, sun, camera, level_root)
	render_options = grt.ensure_render_options(get_viewport(), environment, sun)
	_wire_camera()

	# Set the fallback AO mode before connecting the save signal, so a
	# startup default doesn't write grt_config.ini. Disabled is the default and
	# leaves an existing environment untouched; the manager adopts SSAO when
	# the environment already has it enabled.
	if ao_manager.get_mode() == GRTAOManager.Mode.DISABLED \
			and ao_manager.available_modes.has(default_ao_mode) \
			and default_ao_mode != GRTAOManager.Mode.DISABLED:
		ao_manager.set_mode(default_ao_mode)

	_create_ui_layer()
	_build_ui.call_deferred()

	ao_manager.mode_changed.connect(_queue_save)
	ao_manager.mode_settings_changed.connect(_queue_save)
	ao_manager.feature_state_changed.connect(_queue_save)
	render_options.settings_changed.connect(_queue_save)

	# Game code may add its UI or cameras after this node's _ready; re-check
	# the layer priority and state once the tree settles.
	_reconcile.call_deferred()

	if takeover:
		get_tree().paused = true
		capture_mouse()


## Keeps the tuner in control of the view and of the pause state. Host code
## can undo both after this node's _ready: a game may spawn its own camera
## and unpause the tree once loading finishes. Without this, the game's camera
## renders and the panel/AO compositor drive a camera that is not on screen.
func _process(delta: float) -> void:
	var effective: Camera3D = _effective_camera()
	if takeover:
		if not get_tree().paused:
			get_tree().paused = true
		# A host UI may make the mouse visible on motion; keep it captured
		# while the user has not explicitly released it for panel interaction.
		if _mouse_captured and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
		_maybe_adopt_game_camera(delta)
		if effective != null and is_instance_valid(effective):
			var viewport: Viewport = get_viewport()
			if viewport != null and viewport.get_camera_3d() != effective:
				effective.make_current()
	# Both modes: re-point providers when the host swaps its scene contents or
	# something else has taken the AO manager's camera.
	if (sun != null and not is_instance_valid(sun)) \
			or (ao_manager != null and ao_manager._camera != effective):
		_refresh_scene_refs()
	_ui_layer_recheck -= delta
	if _ui_layer_recheck <= 0.0:
		_ui_layer_recheck = UI_LAYER_RECHECK
		_refresh_scene_refs()
		_refresh_ui_layer()


## The camera the AO manager should drive: our fly camera in takeover (the
## tuner owns the view), the game's current camera otherwise.
func _effective_camera() -> Camera3D:
	if takeover and camera != null and is_instance_valid(camera):
		return camera
	var viewport: Viewport = get_viewport()
	return viewport.get_camera_3d() if viewport != null else null


## Wires providers without taking anything over. Used when takeover is off:
## the game keeps running while saved settings apply to its own view.
func _stand_down() -> void:
	level_root = _scene_root()
	environment = _resolve_environment()
	sun = _resolve_sun()
	var grt: GRTRuntime = _get_grt()
	ao_manager = grt.ensure_ao_manager(environment, sun, _effective_camera(),
			level_root)
	render_options = grt.ensure_render_options(get_viewport(), environment, sun)
	if ao_manager.get_mode() == GRTAOManager.Mode.DISABLED \
			and ao_manager.available_modes.has(default_ao_mode) \
			and default_ao_mode != GRTAOManager.Mode.DISABLED:
		ao_manager.set_mode(default_ao_mode)
	_reconcile.call_deferred()


## Re-points the tuner at the scene's live environment, sun and root after a
## host swap. The AO manager and render options keep their state; only their
## providers change. Returns true when something changed.
func _refresh_scene_refs() -> bool:
	if not is_inside_tree():
		return false
	if level_root == null or not is_instance_valid(level_root):
		level_root = _scene_root()
	var attrs_changed: bool = _sync_camera_attributes()
	var new_environment: Environment = _resolve_environment()
	var new_sun: DirectionalLight3D = _resolve_sun()
	var effective: Camera3D = _effective_camera()
	# The AO manager's camera must be the one actually rendering: ours in
	# takeover, the game's current camera otherwise.
	var camera_mine: bool = ao_manager == null or ao_manager._camera == effective
	if new_environment == environment and new_sun == sun and camera_mine:
		return attrs_changed
	environment = new_environment
	sun = new_sun
	if ao_manager != null:
		ao_manager.configure(environment, [sun] if sun != null else [],
				level_root, effective)
	if render_options != null:
		render_options.configure(get_viewport(), environment, sun)
	if panel != null:
		panel.retarget_sun(sun)
	return true


## The scene's live Environment. The level root comes first; a host that owns
## its WorldEnvironment at the viewport level (outside the loaded level) is
## covered by the world fallback inside GRTRuntime.find_environment().
func _resolve_environment() -> Environment:
	var env: Environment = null
	if level_root != null and is_instance_valid(level_root):
		env = GRTRuntime.find_environment(level_root)
	if env == null and get_viewport() != null:
		env = GRTRuntime.find_environment(get_viewport())
	return env


## The scene's sun. A host may keep its Sky3D — or any WorldEnvironment —
## outside the level root; games arrange their scenes in many ways, so fall
## back to searching the whole viewport tree.
func _resolve_sun() -> DirectionalLight3D:
	if level_root != null and is_instance_valid(level_root):
		var scene_sun: DirectionalLight3D = GRTRuntime.find_sun(level_root)
		if scene_sun != null:
			return scene_sun
	var viewport: Viewport = get_viewport()
	if viewport == null:
		return null
	for node: Node in viewport.find_children("*", "DirectionalLight3D", true, false):
		return node as DirectionalLight3D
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
	if not takeover:
		return
	if takeover and not get_tree().paused:
		get_tree().paused = true
	if camera != null and is_instance_valid(camera):
		camera.make_current()


## Creates the tuner UI layer at the root window and raises it above every
## existing game CanvasLayer. A game that renders through a SubViewport keeps
## its HUD in root layers; a CanvasLayer inside the SubViewport would render
## below them.
func _create_ui_layer() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.name = "GRTUI"
	_ui_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	# The root can still be busy adding the scene's own children during _ready
	# (add_child then fails with "Parent node is busy setting up children"),
	# so queue the attachment and let _build_ui wait for it.
	get_tree().root.add_child.call_deferred(_ui_layer)
	# Hosts often add their UI to the root after startup, deferred. _input
	# propagates in reverse tree order, so whichever root child is last sees
	# input first — the catcher must stay last to take mouse look and hotkeys
	# before the game's UI consumes them.
	get_tree().root.child_order_changed.connect(_on_root_order_changed)


func _on_root_order_changed() -> void:
	if _ui_layer == null or not is_instance_valid(_ui_layer) \
			or not _ui_layer.is_inside_tree():
		return
	_refresh_ui_layer()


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
	if show_panel:
		panel = GRTPanel.new()
		panel.name = "GRTPanel"
		panel.theme = _default_theme
		_ui_layer.add_child(panel)
		panel.setup(ao_manager, camera, sun, render_options)
		panel.add_extra_control(_build_scope_selector())
	if show_hud:
		hud = GRTOverlay.new()
		hud.name = "GRTOverlay"
		hud.theme = _default_theme
		_ui_layer.add_child(hud)
		hud.setup(ao_manager, camera)
	_input_catcher = GRTInputCatcher.new()
	_input_catcher.name = "GRTInput"
	_input_catcher.config = self
	_input_catcher.camera = camera
	_input_catcher.fly_enabled = fly_camera
	_input_catcher.ui_layer = _ui_layer
	_ui_layer.add_child(_input_catcher)


func _refresh_ui_layer() -> void:
	if _ui_layer == null or not is_instance_valid(_ui_layer):
		return
	var root: Window = get_tree().root
	# Input order: be the last root child so the catcher's _input runs before
	# any game UI added after us (moving fires child_order_changed again, but
	# only when the position actually changes, so this terminates).
	if _ui_layer.get_index() != root.get_child_count() - 1:
		root.move_child(_ui_layer, root.get_child_count() - 1)
	var top: int = 0
	# Game CanvasLayers are usually nested under the main scene, not direct
	# children of the root, so scan the whole tree but only count layers in the
	# root viewport (a layer inside a SubViewport cannot cover our UI).
	for node: Node in root.find_children("*", "CanvasLayer", true, false):
		var layer_node := node as CanvasLayer
		if layer_node == null or layer_node == _ui_layer:
			continue
		if layer_node.get_viewport() == root:
			top = maxi(top, layer_node.layer)
	_ui_layer.layer = maxi(UI_LAYER_MIN, top + 1)


func _exit_tree() -> void:
	if get_tree().root.child_order_changed.is_connected(_on_root_order_changed):
		get_tree().root.child_order_changed.disconnect(_on_root_order_changed)
	if _ui_layer != null and is_instance_valid(_ui_layer):
		_ui_layer.queue_free()
	_ui_layer = null


## A plain Camera3D is a deliberate pose marker. A scripted camera is game
## logic — a player rig, a cutscene camera, a physical DOF rig — and its pose
## may be temporary (cutscene rigs move around).
func _is_pose_marker(cam: Camera3D) -> bool:
	return cam != null and cam.get_script() == null


## Adopts the pose of a camera the game makes current shortly after startup
## (typically the player camera a host spawns while loading). The camera
## active at _ready is skipped so a cutscene rig cannot seed the fly camera.
## Stops once the user flies or the catch-up window expires.
func _maybe_adopt_game_camera(delta: float) -> void:
	if _pose_seeded or _pose_catchup <= 0.0 or camera == null \
			or not is_instance_valid(camera):
		return
	_pose_catchup -= delta
	var viewport: Viewport = get_viewport()
	if viewport == null:
		return
	var active: Camera3D = viewport.get_camera_3d()
	if active == null or active == camera or active == _initial_camera \
			or not is_instance_valid(active):
		return
	if camera.has_moved_from_home():
		_pose_catchup = 0.0
		return
	_copy_camera_pose(camera, active)
	_pose_seeded = true


func _copy_camera_pose(target: GRTFlyCamera, from: Camera3D) -> void:
	target.global_transform = from.global_transform
	# A cutscene/telephoto FOV is unusable for flying; keep the fly camera
	# default unless the source FOV is already in its range.
	if from.fov >= target.min_fov and from.fov <= target.max_fov:
		target.fov = from.fov
	target.sync_orientation()
	target.save_home_pose()


## Returns the scene root to use as the AO manager's level root: the node's
## owner when instantiated from a scene file, else the current scene.
func _scene_root() -> Node:
	if owner != null:
		return owner
	return get_tree().current_scene


## Spawn the configurator's own camera. The scene's active camera is only read
## for a starting pose, never reparented or reconfigured: that keeps cameras
## with custom scripts out of GRT's type assumptions.
func _spawn_camera(from: Camera3D = null) -> GRTFlyCamera:
	var fly := GRTFlyCamera.new()
	fly.name = "GRTFlyCamera"
	# A child's _ready runs while its scene root is still setting up children,
	# so add_child(level_root) would fail here. Parent to the configurator: it
	# is already in the same scene, lives exactly as long as the tuner, and is
	# never a game camera.
	add_child(fly)
	if from != null:
		_copy_camera_pose(fly, from)
	else:
		fly.position = Vector3(0.0, 1.8, 5.0)
		fly.look_at(Vector3(0.0, 1.0, 0.0))
		fly.sync_orientation()
		fly.save_home_pose()
	fly.make_current()
	# The scene root's own _ready runs after this node's, and game code may
	# assign a camera there. Re-assert once the tree settles.
	fly.call_deferred("make_current")
	return fly


func _wire_camera() -> void:
	if camera == null:
		return
	var fly := camera as GRTFlyCamera
	if fly == null:
		return
	# GRTConfig is PROCESS_MODE_ALWAYS so the camera can fly while the game is
	# paused; this also covers the default (non-takeover) case.
	fly.process_mode = Node.PROCESS_MODE_ALWAYS
	fly.set_physics_process(fly_camera)
	# The root input catcher normally consumes mouse look and the wheel before
	# the game's UI sees it. The camera's own handler stays on as a fallback
	# for a configurator whose catcher could not be created; a handled event
	# never reaches _unhandled_input, so the look is not applied twice.
	fly.set_process_unhandled_input(fly_camera)
	fly.sync_orientation()
	fly.save_home_pose()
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
## All hotkeys — including the F8 quit — belong to takeover mode only.
func handle_key(event: InputEvent) -> bool:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return false
	if not takeover:
		return false  # Not ours: the game gets every key.
	# F8 quits while the configurator owns the game.
	if event.physical_keycode == KEY_F8:
		get_tree().quit()
		return true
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
	# fallback for a configurator whose catcher could not be created.
	if event is InputEventKey:
		if handle_key(event):
			get_viewport().set_input_as_handled()
		return
	# Mouse buttons stay out of _input so clicks on the panel reach its GUI
	# controls. Clicking the 3D view while the mouse is released recaptures it.
	if not takeover or not (event is InputEventMouseButton) or not event.pressed:
		return
	if event.button_index == MOUSE_BUTTON_RIGHT and _mouse_captured:
		release_mouse()
		get_viewport().set_input_as_handled()
	elif not _mouse_captured and event.button_index in [MOUSE_BUTTON_LEFT,
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		capture_mouse()
		get_viewport().set_input_as_handled()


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


func _notification(what: int) -> void:
	# Flush a pending deferred save immediately: on quit the deferred call
	# would never run, losing the last frame's tweaks.
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_EXIT_TREE:
		if _save_queued:
			_save()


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
	var grt: GRTRuntime = _get_grt()
	if grt.store == null:
		return
	var section := GRTConfigStore.GLOBAL_SECTION
	if scope == Scope.THIS_SCENE:
		section = GRTConfigStore.scene_section_for(get_tree().current_scene)
	grt.save_settings(section, ao_manager, render_options)
