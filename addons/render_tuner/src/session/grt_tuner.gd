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
## The fly camera does not show the host's depth of field (it carries its own
## copy of the camera attributes with both DOF directions forced off, until
## the operator turns DoF on in the Camera section), and the
## panel/HUD use Godot's built-in default theme so a host project theme cannot
## restyle them. Hotkeys are raw physical keycodes — the host InputMap is
## neither used nor modified, and quitting the game stays the host's job.

## Where the panel writes: all scenes (global) or overrides for this scene.
enum Scope { GLOBAL, THIS_SCENE }

## Never put the tuner UI below this canvas layer. It is raised above the
## highest existing game CanvasLayer so the panel always gets input first.
const UI_LAYER_MIN: int = 64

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
## What the session shows; F12 cycles through them.
enum View { PANEL, HUD, HIDDEN }
var view: View = View.PANEL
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
## True while Clear All runs: its resets and re-applies must not be saved
## back into the section that was just cleared.
var _clearing: bool = false
## The selected profile (its number key), or -1.
var active_profile: int = -1
## The lower-third message line (show_message()).
var _message: Label
var _message_tween: Tween
## Undo / redo of the operator's changes this session (Ctrl+Z, Ctrl+Shift+Z).
var history := GRTHistory.new()
## True while an undo or redo writes, so the write is not recorded again.
var _applying_history: bool = false
## The effect selection as last seen, so a selection change knows what it
## replaced.
var _effect_selection: Dictionary = {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	# Host state snapshot: closing restores exactly these, so a game that was
	# already paused stays paused after the tuner goes away.
	_was_paused = get_tree().paused
	_prev_mouse_mode = Input.mouse_mode
	# The session always opens in mouse-free mode (the host may have captured
	# it before the overlay came up): the snapshot above restores whatever the
	# host had at close.
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	# Core owns the resolved view; refresh it so the game's camera and
	# viewport are current (the game's camera may live in a SubViewport).
	scene = autoload.scene
	autoload.retarget()
	_prev_camera = scene.host_camera
	persist = bool(autoload.prefs.get_value("persist", true))
	# The fly camera starts where the game's view is right now: transform, FOV
	# and render setup copied from whatever camera is current at open, and it
	# lives in the viewport that actually shows the game's 3D. Core then
	# renders through it until the session closes.
	camera = GRTFlyCamera.spawn(_prev_camera, scene.viewport)
	scene.camera_override = camera
	_wire_camera()
	autoload.retarget()
	effects = autoload.effects
	toggles = autoload.toggles

	_create_ui_layer()
	_build_ui.call_deferred()

	effects.selection_changed.connect(_queue_save)
	toggles.feature_state_changed.connect(_on_feature_state_changed)
	autoload.settings.settings_changed.connect(_queue_save)
	autoload.settings.value_changed.connect(_on_value_changed)
	_effect_selection = effects.serialize()
	effects.selection_changed.connect(_on_selection_changed)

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
			or (effects != null and effects.get_camera() != camera)
	if camera != null and is_instance_valid(camera):
		# The host swapping its camera environment/attributes (day/night,
		# interiors) or its world's environment.
		camera.sync_from_host(scene.host_camera)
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
	if camera != null and is_instance_valid(camera):
		camera.free()  # free() detaches; the parent may already be gone at quit
	camera = null
	# Give the view back to the game's camera, then let Core re-resolve: the
	# effects follow the camera that renders now (the game's, or whichever
	# camera its viewport made current when the game's own was freed).
	if _prev_camera != null and is_instance_valid(_prev_camera):
		_prev_camera.make_current()
	if scene != null:
		scene.camera_override = null
		autoload.retarget()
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
## host swap (through Core's retarget, which re-points the providers, effects
## and toggles; they keep their state). Returns true when something changed.
func _refresh_scene_refs() -> bool:
	if not is_inside_tree() or scene == null:
		return false
	var attrs_changed: bool = false
	if camera != null and is_instance_valid(camera):
		attrs_changed = camera.sync_from_host(scene.host_camera)
		scene.camera_override = camera
	var changed: bool = autoload.retarget()
	if changed and panel != null:
		panel.retarget_sun(scene.sun)
	return changed or attrs_changed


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
	get_tree().root.add_child.call_deferred(_ui_layer, true)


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
		# A copy: the tuner's tweaks must not restyle the game's own controls.
		_default_theme = ThemeDB.get_default_theme().duplicate()
	else:
		_default_theme = Theme.new()
	_style_tooltips(_default_theme)
	_style_popups(_default_theme)
	_style_toggles(_default_theme)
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
	set_view(View.PANEL)
	_message = GRTPanel.named(Label.new(), "Message")
	_message.theme = _default_theme
	_message.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_message.anchor_left = 0.0
	_message.anchor_right = 1.0
	_message.anchor_top = 0.66
	_message.anchor_bottom = 0.66
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_message.add_theme_font_size_override("font_size", 20)
	_message.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.85))
	_message.add_theme_constant_override("shadow_outline_size", 4)
	_message.modulate.a = 0.0
	_ui_layer.add_child(_message, true)
	_input_shim = GRTInputShim.new()
	_input_shim.name = "GRTInput"
	_input_shim.tuner = self
	_input_shim.camera = camera
	_input_shim.ui_layer = _ui_layer
	_ui_layer.add_child(_input_shim, true)


## Shows the panel (with the monitors under its title), the monitors alone
## in the top right corner, or nothing.
func set_view(next: View) -> void:
	view = next
	if panel == null or hud == null:
		return
	if panel.monitor_slot == null:  # The panel builds it in _ready().
		panel.ready.connect(func() -> void: set_view(view), CONNECT_ONE_SHOT)
		return
	panel.visible = view == View.PANEL
	hud.visible = view != View.HIDDEN
	if view == View.PANEL:
		hud.dock(panel.monitor_slot)
	else:
		hud.float_corner(_ui_layer)


## Smaller, tighter tooltip text than the engine default.
static func _style_tooltips(theme: Theme) -> void:
	var font := FontVariation.new()
	font.base_font = theme.default_font if theme.default_font != null else ThemeDB.fallback_font
	font.spacing_glyph = -1
	theme.set_font("font", "TooltipLabel", font)
	theme.set_font_size("font_size", "TooltipLabel", 13)


## The tuner's accent (the active mode, the dialog's main button, the
## highlighted dropdown item).
const ACCENT := Color(0.26, 0.48, 0.85, 0.9)


## Dark rounded dropdowns, dropdown menus and dialogs with smaller text, in
## the same look as the panel's mode strips.
static func _style_popups(theme: Theme) -> void:
	# Dropdown buttons.
	var field: StyleBoxFlat = _box_style(Color(0.0, 0.0, 0.0, 0.35), 4, Color(1.0, 1.0, 1.0, 0.18))
	field.content_margin_left = 8.0
	field.content_margin_right = 6.0
	field.content_margin_top = 2.0
	field.content_margin_bottom = 2.0
	var field_hover: StyleBoxFlat = field.duplicate()
	field_hover.bg_color = Color(1.0, 1.0, 1.0, 0.08)
	for state: String in ["normal", "disabled"]:
		theme.set_stylebox(state, "OptionButton", field)
	for state: String in ["hover", "pressed", "hover_pressed"]:
		theme.set_stylebox(state, "OptionButton", field_hover)
	theme.set_stylebox("focus", "OptionButton", StyleBoxEmpty.new())
	# Their menus: a dark rounded list, the hovered item in the accent, no
	# radio circles on the unselected items.
	var menu: StyleBoxFlat = _box_style(Color(0.1, 0.11, 0.14, 0.98), 6, Color(1.0, 1.0, 1.0, 0.18))
	menu.set_content_margin_all(4.0)
	theme.set_stylebox("panel", "PopupMenu", menu)
	theme.set_stylebox("hover", "PopupMenu", _box_style(ACCENT, 4))
	theme.set_font_size("font_size", "PopupMenu", 13)
	theme.set_color("font_hover_color", "PopupMenu", Color.WHITE)
	theme.set_constant("v_separation", "PopupMenu", 6)
	var checked: Texture2D = theme.get_icon("radio_checked", "PopupMenu")
	if checked != null:
		var blank := Image.create(checked.get_width(), checked.get_height(), false, Image.FORMAT_RGBA8)
		theme.set_icon("radio_unchecked", "PopupMenu", ImageTexture.create_from_image(blank))
	# Dialogs: the same dark rounded panel, a quieter title, smaller text.
	var frame: StyleBox = theme.get_stylebox("embedded_border", "Window")
	if frame is StyleBoxFlat:
		var border: StyleBoxFlat = frame.duplicate()
		border.bg_color = Color(0.1, 0.11, 0.14, 0.98)
		border.border_color = Color(1.0, 1.0, 1.0, 0.18)
		border.set_border_width_all(1)
		border.set_corner_radius_all(8)
		border.shadow_color = Color(0.0, 0.0, 0.0, 0.45)
		border.shadow_size = 10
		theme.set_stylebox("embedded_border", "Window", border)
		theme.set_stylebox("embedded_unfocused_border", "Window", border)
	theme.set_font_size("title_font_size", "Window", 14)
	theme.set_color("title_color", "Window", Color(1.0, 1.0, 1.0, 0.85))
	var body := StyleBoxFlat.new()
	body.bg_color = Color(0.1, 0.11, 0.14, 0.0)
	body.content_margin_left = 16.0
	body.content_margin_right = 16.0
	body.content_margin_top = 10.0
	body.content_margin_bottom = 12.0
	theme.set_stylebox("panel", "AcceptDialog", body)
	theme.set_constant("buttons_separation", "AcceptDialog", 12)
	theme.set_constant("buttons_min_width", "AcceptDialog", 90)


## Off switches, empty checkboxes and slider tracks that stand out from the
## dark panel (the default theme draws them almost in the panel's color).
static func _style_toggles(theme: Theme) -> void:
	var switch_off: Texture2D = theme.get_icon("unchecked", "CheckButton")
	if switch_off != null:
		var size: Vector2i = Vector2i(switch_off.get_size())
		var image: Image = Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
		var half: Vector2 = Vector2(size) * 0.5
		var knob_radius: float = half.y - 3.0
		var knob: Vector2 = Vector2(half.y, half.y)
		for y: int in size.y:
			for x: int in size.x:
				var p: Vector2 = Vector2(x, y) + Vector2(0.5, 0.5)
				var track: float = _rounded_rect_distance(p, half, half - Vector2(1.0, 1.0), half.y - 1.0)
				var color: Color = Color(1.0, 1.0, 1.0, 0.22 * clampf(0.5 - track, 0.0, 1.0))
				var dot: float = clampf(0.5 - (p.distance_to(knob) - knob_radius), 0.0, 1.0)
				color = color.blend(Color(1.0, 1.0, 1.0, 0.9 * dot))
				image.set_pixel(x, y, color)
		theme.set_icon("unchecked", "CheckButton", ImageTexture.create_from_image(image))
	var box_off: Texture2D = theme.get_icon("unchecked", "CheckBox")
	if box_off != null:
		var size: Vector2i = Vector2i(box_off.get_size())
		var image: Image = Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
		var half: Vector2 = Vector2(size) * 0.5
		for y: int in size.y:
			for x: int in size.x:
				var p: Vector2 = Vector2(x, y) + Vector2(0.5, 0.5)
				var d: float = _rounded_rect_distance(p, half, half - Vector2(2.5, 2.5), 3.0)
				var fill: float = clampf(0.5 - d, 0.0, 1.0)
				var edge: float = clampf(0.75 - absf(d + 0.75), 0.0, 1.0)
				var color: Color = Color(1.0, 1.0, 1.0, 0.08 * fill)
				color = color.blend(Color(1.0, 1.0, 1.0, 0.6 * edge))
				image.set_pixel(x, y, color)
		theme.set_icon("unchecked", "CheckBox", ImageTexture.create_from_image(image))
	var track: StyleBox = theme.get_stylebox("slider", "HSlider")
	if track is StyleBoxFlat:
		var lighter: StyleBoxFlat = track.duplicate()
		lighter.bg_color = Color(1.0, 1.0, 1.0, 0.16)
		theme.set_stylebox("slider", "HSlider", lighter)


## Signed distance from `p` to a rounded rectangle (negative inside).
static func _rounded_rect_distance(p: Vector2, center: Vector2, half: Vector2, radius: float) -> float:
	var q: Vector2 = (p - center).abs() - half + Vector2(radius, radius)
	return q.max(Vector2.ZERO).length() + minf(maxf(q.x, q.y), 0.0) - radius


static func _box_style(color: Color, radius: int, border: Color = Color.TRANSPARENT) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(radius)
	if border.a > 0.0:
		style.border_color = border
		style.set_border_width_all(1)
	return style


## Keeps the tuner UI layer's VALUE above every game CanvasLayer in the root
## viewport (re-scanned when a CanvasLayer enters the tree; the autoload owns the layer's
## root-child position).
func _refresh_ui_layer() -> void:
	if _ui_layer == null or not is_instance_valid(_ui_layer):
		return
	var top: int = 0
	# Game CanvasLayers are usually nested under the main scene; Core's index
	# has them all. Only layers in the root viewport count (a layer inside a
	# SubViewport cannot cover our UI).
	for layer_node: CanvasLayer in scene.canvas_layers_in(get_tree().root):
		if layer_node != _ui_layer:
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


## Raw-key hotkeys, shared by the root input shim (which runs before the
## game's UI) and the fallback _unhandled_input. Returns true when consumed.
func handle_key(event: InputEvent) -> bool:
	if not (event is InputEventKey) or not event.pressed:
		return false
	# Undo / redo repeat while held; nothing else does.
	if event.physical_keycode == KEY_Z and (event.ctrl_pressed or event.meta_pressed):
		if event.shift_pressed:
			redo()
		else:
			undo()
		return true
	if event.echo:
		return false
	match event.physical_keycode:
		KEY_F11:
			_toggle_fullscreen()
		KEY_F12:
			set_view(((view + 1) % View.size()) as View)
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
		KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9:
			var slot: int = event.physical_keycode - KEY_0
			if event.ctrl_pressed or event.meta_pressed:
				save_profile(slot)
			else:
				apply_profile(slot)
		KEY_TAB:
			var slots: Array[int] = autoload.profile_slots()
			if not slots.is_empty():
				# Tab: next saved profile, Shift+Tab: previous.
				var index: int = slots.find(active_profile)
				var next: int
				if index < 0:
					next = slots[-1] if event.shift_pressed else slots[0]
				else:
					next = slots[posmod(index + (-1 if event.shift_pressed else 1), slots.size())]
				if next != active_profile:  # Tab never deselects.
					apply_profile(next)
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


## Records an operator change for undo (not undo/redo's own writes, nor
## Clear All's resets).
func _on_value_changed(section: String, key: String, old: Variant, new: Variant) -> void:
	if _applying_history or _clearing or old == null or old == new:
		return
	_leave_profile_if_unsaved()
	history.record({"kind": "setting", "section": section, "key": key,
		"old": old, "new": new})


func _on_selection_changed(family: String) -> void:
	var now: Dictionary = effects.serialize()
	var old: Variant = _effect_selection.get(family)
	_effect_selection = now
	if _applying_history or _clearing or old == null or old == now.get(family):
		return
	_leave_profile_if_unsaved()
	history.record({"kind": "effect", "family": family, "old": old, "new": now[family]})


func _on_feature_state_changed() -> void:
	_leave_profile_if_unsaved()
	_queue_save()


## A change the selected profile won't get (Profile Autosave is off) means the
## settings no longer match it, so it is deselected.
func _leave_profile_if_unsaved() -> void:
	if active_profile >= 0 and not profile_autosave():
		_set_active_profile(-1)


## Copies everything as it is now into profile `slot` and selects it
## (Ctrl+number, Ctrl+click).
func save_profile(slot: int) -> void:
	autoload.save_profile(slot)
	_set_active_profile(slot)
	show_message("Saved to profile %d" % slot)


## Switches to profile `slot` (number key, click). An empty slot becomes a new
## profile holding the game's own settings. Like Clear All, this starts a
## fresh undo history. The selected profile deselects instead, leaving the
## settings as they are.
func apply_profile(slot: int) -> void:
	if slot == active_profile:
		_set_active_profile(-1)
		return
	if not autoload.apply_profile(slot):
		autoload.new_profile(slot)
	history.clear()
	_effect_selection = effects.serialize()
	_set_active_profile(slot)
	if panel != null:
		panel.refresh_values()
	_queue_save()


## True when changes are also written to the selected profile.
func profile_autosave() -> bool:
	return bool(autoload.prefs.get_value("profile_autosave", true))


func _set_active_profile(slot: int) -> void:
	active_profile = slot
	if panel != null:
		panel.refresh_profiles()


## Shows `text` for a moment in the lower third of the screen.
func show_message(text: String) -> void:
	if _message == null:
		return
	_message.text = text
	_message.modulate.a = 1.0
	if _message_tween != null:
		_message_tween.kill()
	_message_tween = _message.create_tween()
	_message_tween.tween_interval(1.5)
	_message_tween.tween_property(_message, "modulate:a", 0.0, 0.5)


## Takes back the last change (Ctrl+Z).
func undo() -> void:
	var entry: Dictionary = history.undo()
	if not entry.is_empty():
		_apply_history(entry, entry["old"])


## Re-applies the last undone change (Ctrl+Shift+Z).
func redo() -> void:
	var entry: Dictionary = history.redo()
	if not entry.is_empty():
		_apply_history(entry, entry["new"])


func _apply_history(entry: Dictionary, value: Variant) -> void:
	_applying_history = true
	if entry["kind"] == "effect":
		effects.set_effect(entry["family"], value)
	else:
		autoload.settings.set_value(entry["section"], entry["key"], value)
	_applying_history = false
	if panel != null:
		panel.refresh_values()


## Batches a burst of setting changes into one ini write per frame. (Default
## arg so it can hang on signals with and without a parameter — the effects'
## selection_changed passes the family string, others pass nothing.)
func _queue_save(_detail: Variant = null) -> void:
	if _save_queued or _clearing:
		return
	_save_queued = true
	_save.call_deferred()


func _save() -> void:
	_save_queued = false
	if effects == null or toggles == null or autoload.settings == null \
			or autoload.store == null:
		return
	if persist:
		autoload.save_state(scope_section())
	if active_profile >= 0 and profile_autosave():
		autoload.save_profile(active_profile)


## The config section the save scope writes to: [global] or this scene's.
func scope_section() -> String:
	if scope == Scope.THIS_SCENE:
		return autoload.scene_section()
	return GRTConfigStore.GLOBAL_SECTION


## This scene's id for display: the scene file's name, or the id given to
## apply_scene().
func scene_label() -> String:
	var section: String = autoload.scene_section()
	return section.get_file() if section.begins_with("res://") else section


## True when this scene has its own config section (a scene with no file and
## no apply_scene() id saves into [global]).
func has_scene_section() -> bool:
	return autoload.scene_section() != GRTConfigStore.GLOBAL_SECTION


## Clear: erases one config section ([global] or this scene's) and puts the
## game back to its own state plus whatever is still saved. With autosave
## off, only the live state is reset. Not undoable: starts a fresh history.
func clear_section(section: String) -> void:
	if _save_queued:
		_save()
	_clearing = true
	autoload.clear_saved(section, persist)
	_clearing = false
	_after_clear()


## Clear: erases profile `slot`; when it was selected, the game goes back to
## what is saved for this scene.
func clear_profile(slot: int) -> void:
	if _save_queued:
		_save()
	_clearing = true
	autoload.clear_profile(slot)
	if slot == active_profile:
		autoload.reload_saved()
	_clearing = false
	_after_clear()


func _after_clear() -> void:
	history.clear()
	_effect_selection = effects.serialize()
	# The live state no longer matches a profile.
	_set_active_profile(-1)
	if panel != null:
		panel.refresh_values()
