class_name GRTConfig
extends Node
## Opt-in configurator for Godot Render Tuner. Add this node to a scene to
## get the in-game settings panel, performance HUD and fly camera, and to put
## the tree into configurator mode: the game is paused, the mouse starts
## captured for flying, and hotkeys are handled here with raw keycodes — the
## host project's InputMap is neither used nor modified, and F11 always
## toggles fullscreen even if the game binds it to something else. F8 always
## quits, in every state.
##
## Without this node nothing is ever displayed: the GRT autoload still
## applies grt_config.ini at startup, but no UI is created.
##
## Settings edited in the panel are saved to grt_config.ini in the selected
## scope ([global] or the scene's own section) as they change.

enum Scope { GLOBAL, THIS_SCENE }

## Pause the tree, release input handling to this node, and bind the hotkeys.
## Turn off to use the panel in an already-running scene without pausing.
@export var takeover := true
## Let GRT fly the scene camera (only applies if it is a GRTFlyCamera).
@export var fly_camera := true
@export var show_panel := true
@export var show_hud := true
## AO mode set at startup when no saved config provides one.
@export var default_ao_mode: int = GRTAOManager.Mode.SSAO
## Save setting changes to grt_config.ini as they happen. Tools turn this
## off to keep the project's ini untouched during verification runs.
@export var persist := true

## Where the panel writes: all scenes (global) or overrides for this scene.
var scope: int = Scope.GLOBAL

var ao_manager: GRTAOManager
var render_options: GRTRenderOptions
var camera: Camera3D
var sun: DirectionalLight3D
var environment: Environment
## The subtree the AO manager's textures-off visualization walks: the scene
## root this node belongs to.
var level_root: Node
var panel: GRTPanel
var hud: GRTOverlay
var _mouse_captured := false
var _save_queued := false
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
	add_to_group("grt_config")

	var grt := _get_grt()
	level_root = _scene_root()
	environment = GRTRuntime.find_environment(level_root)
	sun = GRTRuntime.find_sun(level_root)
	camera = GRTRuntime.find_camera(level_root)
	if camera == null:
		camera = _spawn_camera()
	ao_manager = grt.ensure_ao_manager(environment, sun, camera, level_root)
	render_options = grt.ensure_render_options(get_viewport(), environment, sun)
	_wire_camera()

	# Set the fallback AO mode before connecting the save signal, so a
	# startup default doesn't write grt_config.ini.
	if ao_manager.get_mode() == GRTAOManager.Mode.DISABLED \
			and ao_manager.available_modes.has(default_ao_mode) \
			and default_ao_mode != GRTAOManager.Mode.DISABLED:
		ao_manager.set_mode(default_ao_mode)

	if show_panel:
		panel = GRTPanel.new()
		panel.name = "GRTPanel"
		add_child(panel)
		panel.setup(ao_manager, camera, sun, render_options)
		panel.add_extra_control(_build_scope_selector())
	if show_hud:
		hud = GRTOverlay.new()
		hud.name = "GRTOverlay"
		add_child(hud)
		hud.setup(ao_manager, camera)

	ao_manager.mode_changed.connect(_queue_save)
	ao_manager.mode_settings_changed.connect(_queue_save)
	ao_manager.feature_state_changed.connect(_queue_save)
	render_options.settings_changed.connect(_queue_save)

	if takeover:
		get_tree().paused = true
		capture_mouse()


## Returns the scene root to use as the AO manager's level root: the node's
## owner when instantiated from a scene file, else the current scene.
func _scene_root() -> Node:
	if owner != null:
		return owner
	return get_tree().current_scene


## Scenes dropped into a project often have no camera; the configurator needs
## one to host the compositor effects and to fly. Spawn a GRTFlyCamera with a
## sensible pose instead of silently doing nothing.
func _spawn_camera() -> Camera3D:
	var fly := GRTFlyCamera.new()
	fly.name = "GRTFlyCamera"
	level_root.add_child(fly)
	fly.position = Vector3(0.0, 1.8, 5.0)
	fly.look_at(Vector3(0.0, 1.0, 0.0))
	fly.make_current()
	return fly


func _wire_camera() -> void:
	if camera == null or not fly_camera:
		return
	var fly := camera as GRTFlyCamera
	if fly == null:
		return
	fly.process_mode = Node.PROCESS_MODE_ALWAYS
	fly.sync_orientation()
	fly.save_home_pose()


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


func _unhandled_input(event: InputEvent) -> void:
	# F8 quits the demo in every state — paused takeover or not. Handled
	# before the takeover gate so it always reaches here.
	if event is InputEventKey and event.pressed and not event.echo \
			and event.physical_keycode == KEY_F8:
		get_viewport().set_input_as_handled()
		get_tree().quit()
		return
	if not takeover:
		return
	# Pausing already stops the game's own nodes from receiving input; these
	# raw-key hotkeys are consumed so game autoloads don't see them either.
	if event is InputEventKey and event.pressed and not event.echo:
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
				if camera is GRTFlyCamera:
					(camera as GRTFlyCamera).reset_pose()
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
					var index := modes.find(ao_manager.get_mode())
					ao_manager.set_mode(modes[(index + 1) % modes.size()])
			_:
				return  # Not ours: let the (paused) game's autoloads see it.
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.pressed:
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
	var win := get_window()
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
	var grt := _get_grt()
	if grt.store == null:
		return
	var section := GRTConfigStore.GLOBAL_SECTION
	if scope == Scope.THIS_SCENE:
		section = GRTConfigStore.scene_section_for(get_tree().current_scene)
	grt.save_settings(section, ao_manager, render_options)
