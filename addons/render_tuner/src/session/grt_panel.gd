class_name GRTPanel
extends PanelContainer
## Right-hand settings panel. Generic by design: it renders whatever the
## settings schema exposes — sections in priority order, each optionally with
## sub-scopes (a selector switching which scope's rows are visible) and
## optional gate rows (a section's enable toggle collapsing its settings while
## disabled). It knows no parameter names and no section names; all of that
## lives in the engine interfaces and the section registry. Family sections
## (Ambient Occlusion) bind their selector to the effects model, so selecting
## a member also activates it. Clicking a value row's label resets it to the
## default; a row whose value differs from that default shows its label in
## italics.

var _effects: GRTEffects
var _toggles: GRTSceneToggles
var _settings: GRTSettings
var _prefs: GRTPrefs
var _camera: Camera3D
var _sun: DirectionalLight3D
## The sun's rotation at setup time doubles as each slider's reset default.
var _sun_home_azimuth: float = -32.0
var _sun_home_elevation: float = 75.0
var _box: VBoxContainer
## Family section renderers, keyed by section id — there can be more than one
## family section (Ambient Occlusion, Global Illumination), each with its own
## selector and rows container: {meta, rows_box, buttons, hint}. A family's
## selection change rebuilds every section rendering that family.
var _family_sections: Dictionary = {}
## Scoped (non-family) section renderers: section id -> {rows_box: VBoxContainer}.
## Rebuilt when the section's selected scope changes.
var _scoped_rows: Dictionary = {}
var _scene_box: VBoxContainer
## Holds the sun sliders so they can be created later if the host replaces its
## light after the panel was built.
var _light_box: VBoxContainer
var _sun_azimuth: HSlider
var _sun_elevation: HSlider
## Branding row: title + the X close button.
var _title_row: HBoxContainer
var _title_label: RichTextLabel
var _close_button: Button
## Holds the HUD (GRTHud.dock()) under the title, outside the scroll view.
var monitor_slot: HBoxContainer
## Under the monitors: the save scope and the profiles.
var _session_bar: HBoxContainer
## Profile number key -> its button in the session bar.
var _profile_buttons: Dictionary = {}
var _clear_profile_button: Button
var _clear_scene_button: Button
var _clear_global_button: Button
## "!" Clear All GRT Settings button and its confirmation.
var _clear_all_button: Button
var _clear_all_dialog: ConfirmationDialog
## The tuner session this panel belongs to (set via setup_tuner()).
var _tuner: GRTTuner
var _hotkey_button: Button
## Container the tuning sections are built into: `_box` itself, or the
## content of the top-level "Settings" collapsible while it is being filled.
var _sections_parent: VBoxContainer
var _toggle_checks: Dictionary = {}  # "textures"/"lighting"/"sky" -> CheckButton
## Refresh closures for the schema rows: {widget: Control, refresh: Callable}.
## Called (with stale entries pruned) whenever restored state arrives, so
## rows built before the autoload's startup restore show the real values.
var _row_refreshers: Array[Dictionary] = []
## While building a persistent section its rows register refreshers; family
## and scope row groups are rebuilt wholesale instead.
var _persistent_rows: bool = false
## Every rendered setting row: {source, key, label: RichTextLabel}. Drives the
## italic "not at its default" label.
var _row_states: Array[Dictionary] = []
## Schema section headers: section id -> {header: Button, meta}. A header is
## italic while any of its section's rows is off its default.
var _section_headers: Dictionary = {}

## Modules referenced by the note when their directory is not installed.
const KNOWN_MODULES: Array[String] = ["xegtao", "cortao"]

## Node name suffix per control class: every node GRT builds is named
## "<What><Type>" (SaveScopeHBox, GlowExpandButton) so the live tree is
## readable in the remote inspector.
const _TYPE_SUFFIX: Dictionary = {
	"HBoxContainer": "HBox", "VBoxContainer": "VBox", "GridContainer": "Grid",
	"MarginContainer": "Margin", "ScrollContainer": "Scroll",
	"Label": "Label", "RichTextLabel": "Label", "Button": "Button",
	"CheckButton": "Check", "OptionButton": "Option", "HSlider": "Slider",
	"ColorPickerButton": "ColorPicker", "HSeparator": "Separator",
	"ConfirmationDialog": "Dialog", "PanelContainer": "Panel",
	"VSeparator": "Separator",
}

## Font size of the selector buttons (mode strips and tabs).
const SELECTOR_FONT_SIZE: int = 13


func _ready() -> void:
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 1.0
	# Full height; the extra right offset keeps breathing room between the
	# content and the screen edge.
	offset_left = -400.0
	offset_right = 0.0
	offset_top = 0.0
	offset_bottom = 0.0
	# A row wider than the panel must push it left, never off the screen edge.
	grow_horizontal = Control.GROW_DIRECTION_BEGIN

	var margin: MarginContainer = named(MarginContainer.new(), "Panel")
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin, true)

	# The title bar sits above the scroll view, so it never scrolls away.
	var frame: VBoxContainer = named(VBoxContainer.new(), "Panel Frame")
	frame.add_theme_constant_override("separation", 6)
	margin.add_child(frame, true)

	# Title row: branding + close button (the button only works once
	# setup_tuner() hands the panel its session).
	_title_row = named(HBoxContainer.new(), "Title")
	_title_row.add_theme_constant_override("separation", 8)
	frame.add_child(_title_row, true)
	# The performance monitors dock here while the panel is shown.
	monitor_slot = named(HBoxContainer.new(), "Monitors")
	frame.add_child(monitor_slot, true)
	# Save scope and profiles, filled in by setup_tuner().
	_session_bar = named(HBoxContainer.new(), "Session")
	_session_bar.add_theme_constant_override("separation", 4)
	frame.add_child(_session_bar, true)
	var title_rule: HSeparator = named(HSeparator.new(), "Title")
	title_rule.modulate = Color(1.0, 1.0, 1.0, 0.35)
	frame.add_child(title_rule, true)

	var scroll: ScrollContainer = named(ScrollContainer.new(), "Panel")
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.add_child(scroll, true)

	_box = named(VBoxContainer.new(), "Panel")
	_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_box.add_theme_constant_override("separation", 6)
	scroll.add_child(_box, true)
	_title_label = named(RichTextLabel.new(), "Title")
	_title_label.bbcode_enabled = true
	_title_label.text = "[b]Godot Render Tuner[/b]"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title_label.add_theme_font_size_override("normal_font_size", 16)
	_title_label.add_theme_font_size_override("bold_font_size", 22)
	_title_row.add_child(_title_label, true)
	_close_button = named(Button.new(), "Close")
	_close_button.text = "X"
	_close_button.focus_mode = Control.FOCUS_NONE
	_close_button.tooltip_text = "Close GRT"
	_close_button.pressed.connect(func() -> void:
		if _tuner != null:
			_tuner.request_close()
	)
	_title_row.add_child(_close_button, true)
	_sections_parent = _box


func setup(effects: GRTEffects, toggles: GRTSceneToggles, camera: Camera3D,
		sun: DirectionalLight3D, settings: GRTSettings) -> void:
	_effects = effects
	_toggles = toggles
	_settings = settings
	_camera = camera
	_sun = sun if is_instance_valid(sun) else null
	if _sun != null:
		_sun_home_azimuth = _sun.rotation_degrees.y
		_sun_home_elevation = -_sun.rotation_degrees.x
	effects.selection_changed.connect(_on_family_selection_changed)
	toggles.feature_state_changed.connect(_refresh_toggles)
	effects.state_restored.connect(_on_effects_restored)
	_settings.state_restored.connect(_refresh_rows)
	_settings.settings_changed.connect(_update_row_states)

	_add_separator()
	var scene_content: VBoxContainer = _collapsible("Scene", true)
	_scene_box = named(VBoxContainer.new(), "SceneToggles")
	_scene_box.add_theme_constant_override("separation", 4)
	_build_scene_toggles()
	scene_content.add_child(_scene_box, true)
	_build_camera_controls(scene_content)
	_light_box = named(VBoxContainer.new(), "Sun")
	_light_box.add_theme_constant_override("separation", 4)
	scene_content.add_child(_light_box, true)
	_build_light_controls(_light_box)
	# The schema sections, in registry priority order — all collapsed at
	# startup; the operator opens what they need. This panel has no idea what
	# any section contains.
	_persistent_rows = true
	for meta: Dictionary in _settings.sections():
		if not _settings.section_available(meta["id"]):
			continue
		_add_separator()
		var box: VBoxContainer = _collapsible(meta["name"], true)
		_section_headers[meta["id"]] = {"header": box.get_parent().get_child(0), "meta": meta}
		if not meta["family"].is_empty():
			_build_family_section(box, meta)
		else:
			_build_section(box, meta)
	_persistent_rows = false
	_build_module_note()
	_update_section_headers()


## Hands the panel its session: brands the title with the autoload version,
## adds the X close target, the Tuner settings section (top of the panel) and
## the keyboard-command footer. Called by GRTTuner right after setup().
func setup_tuner(tuner: GRTTuner) -> void:
	_tuner = tuner
	_settings = tuner.autoload.settings
	_prefs = tuner.autoload.prefs
	_title_label.text += "   v" + _tuner.autoload.version
	_close_button.visible = true
	_build_clear_all()
	_build_session_bar()
	# The hotkey button follows preference changes (e.g. a programmatic
	# rebind); the key and its modifiers arrive as separate writes.
	_prefs.prefs_changed.connect(func(key: String) -> void:
		if key == "hotkey_key" or key == "hotkey_mods":
			refresh_hotkey_label()
	)

	var tuner_box: VBoxContainer = named(VBoxContainer.new(), "Tuner")
	# The session options live in their own collapsible "Settings" group at
	# the top of the panel (collapsed by default).
	_sections_parent = tuner_box
	var settings_content: VBoxContainer = _collapsible("Settings", true)
	_sections_parent = settings_content
	var apply_check: CheckButton = _toggle_row(settings_content, "Load environment settings at start",
		func() -> bool: return bool(_prefs.get_value("apply_at_start", true)),
		func(on: bool) -> void: _prefs.set_value("apply_at_start", on))
	apply_check.tooltip_text = "Off: grt_config.ini is not applied on boot or " \
			+ "scene change. The scene's own state is still read so the " \
			+ "panel mirrors it."
	var export_check: CheckButton = _toggle_row(settings_content, "Export GRT",
		func() -> bool: return bool(_prefs.get_value("overlay_in_export", false)),
		func(on: bool) -> void: _prefs.set_value("overlay_in_export", on))
	export_check.tooltip_text = "Allows the overlay hotkey to work in exported " \
			+ "builds. Off by default for shipping."
	_hotkey_button = named(Button.new(), "OverlayHotkey")
	_hotkey_button.focus_mode = Control.FOCUS_NONE
	_hotkey_button.tooltip_text = "Click, then press a key combo (e.g. Alt+`): " \
			+ "it becomes the overlay hotkey. Esc cancels."
	_hotkey_button.pressed.connect(func() -> void: _tuner.begin_hotkey_capture())
	var hotkey_row: HBoxContainer = named(HBoxContainer.new(), "OverlayHotkey")
	hotkey_row.add_theme_constant_override("separation", 8)
	var hotkey_label: Label = named(Label.new(), "OverlayHotkey")
	hotkey_label.text = "Overlay hotkey"
	hotkey_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hotkey_row.add_child(hotkey_label, true)
	_hotkey_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hotkey_row.add_child(_hotkey_button, true)
	settings_content.add_child(hotkey_row, true)
	refresh_hotkey_label()
	_sections_parent = _box
	add_extra_control(tuner_box)

	# Keyboard commands, at the bottom of the panel.
	var keys: Label = named(Label.new(), "KeyCommands")
	keys.text = ("(%s) close · (F12) panel / HUD / hidden · (R)eset pose · "
			+ "(1-0) profile · Ctrl+(1-0) save to profile · (Tab/Shift+Tab) next/previous profile · Ctrl+Z undo · Ctrl+Shift+Z redo · Esc mouse") % _prefs.hotkey_label()
	keys.add_theme_font_size_override("font_size", 11)
	keys.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	keys.modulate = Color(1.0, 1.0, 1.0, 0.65)
	_box.add_child(keys, true)


## The "!" button left of the close X: asks for confirmation, then clears the
## saved settings of the selected save scope (global or this scene).
func _build_clear_all() -> void:
	_clear_all_button = named(Button.new(), "Clear All")
	_clear_all_button.text = "!"
	_clear_all_button.focus_mode = Control.FOCUS_NONE
	_clear_all_button.tooltip_text = "Clear All GRT Settings"
	_title_row.add_child(_clear_all_button, true)
	_title_row.move_child(_clear_all_button, _close_button.get_index())
	_clear_all_dialog = named(ConfirmationDialog.new(), "Clear All")
	_clear_all_dialog.title = "Clear All GRT Settings"
	_clear_all_dialog.theme = theme
	# Let the theme's dark rounded frame show instead of the window's own
	# grey clear color.
	_clear_all_dialog.transparent_bg = true
	_clear_all_dialog.get_label().add_theme_font_size_override("font_size", 13)
	_clear_all_dialog.dialog_text = ("Choose what to reset. Its saved GRT settings are\n"
			+ "removed and the game goes back to its own values.\n"
			+ "This cannot be undone.")
	# One button per thing to clear (shown when there is one); OK is unused.
	_clear_all_dialog.get_ok_button().visible = false
	# Each button is added left of the last: Profile, Scene, Global, Cancel.
	_clear_global_button = _clear_all_dialog.add_button("Clear Global", false, "global")
	_clear_scene_button = _clear_all_dialog.add_button("", false, "scene")
	_clear_profile_button = _clear_all_dialog.add_button("", false, "profile")
	var accent: StyleBoxFlat = _pill(GRTTuner.ACCENT)
	accent.content_margin_top = 4.0
	accent.content_margin_bottom = 4.0
	var accent_hover: StyleBoxFlat = accent.duplicate()
	accent_hover.bg_color = GRTTuner.ACCENT.lightened(0.15)
	for button: Button in [_clear_profile_button, _clear_scene_button,
			_clear_global_button, _clear_all_dialog.get_cancel_button()]:
		button.add_theme_font_size_override("font_size", 13)
		button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
		if button != _clear_all_dialog.get_cancel_button():
			button.add_theme_stylebox_override("normal", accent)
			button.add_theme_stylebox_override("hover", accent_hover)
			button.add_theme_stylebox_override("pressed", accent_hover)
	_clear_all_dialog.custom_action.connect(_on_clear_action)
	add_child(_clear_all_dialog, true)
	_clear_all_button.pressed.connect(func() -> void:
		_clear_profile_button.visible = _tuner.active_profile >= 0
		_clear_profile_button.text = "Clear Profile %d" % _tuner.active_profile
		_clear_scene_button.visible = _tuner.has_scene_section()
		_clear_scene_button.text = "Clear Scene %s" % _tuner.scene_label()
		_clear_all_dialog.reset_size()
		_clear_all_dialog.popup_centered())


func _on_clear_action(action: StringName) -> void:
	_clear_all_dialog.hide()
	if _tuner == null:
		return
	match String(action):
		"profile":
			_tuner.clear_profile(_tuner.active_profile)
		"scene":
			_tuner.clear_section(_tuner.autoload.scene_section())
		"global":
			_tuner.clear_section(GRTConfigStore.GLOBAL_SECTION)


## The session bar: where changes are saved (Global | Scene) and its autosave
## switch, then the profiles 1-0 and theirs. A profile button shows three
## states: selected (filled), saved, and empty (dim).
func _build_session_bar() -> void:
	var scope_strip: PanelContainer = named(PanelContainer.new(), "Scope Modes")
	scope_strip.add_theme_stylebox_override("panel", _strip_style())
	var scope_row: HBoxContainer = named(HBoxContainer.new(), "Scope Modes")
	scope_row.add_theme_constant_override("separation", 0)
	scope_strip.add_child(scope_row, true)
	var group := ButtonGroup.new()
	var titles: Array[String] = ["Global", "Scene"]
	var tips: Array[String] = ["Changes are saved for all scenes.",
		"Changes are saved for this scene only, over the global ones."]
	for i: int in 2:
		var button: Button = named(Button.new(), titles[i] + " Scope")
		button.text = titles[i]
		button.tooltip_text = tips[i]
		button.toggle_mode = true
		button.button_group = group
		button.focus_mode = Control.FOCUS_NONE
		_style_mode_button(button, 5.0)
		button.button_pressed = _tuner.scope == i
		button.toggled.connect(func(on: bool) -> void:
			if on:
				_tuner.scope = i)
		scope_row.add_child(button, true)
	_session_bar.add_child(scope_strip, true)
	var scope_save: CheckButton = named(CheckButton.new(), "Scope Autosave")
	scope_save.focus_mode = Control.FOCUS_NONE
	scope_save.button_pressed = _tuner.persist
	scope_save.tooltip_text = "Autosave: changes are written to the Global or " \
			+ "Scene settings as you make them.\nOff: changes last only for this session."
	scope_save.toggled.connect(func(on: bool) -> void:
		_tuner.persist = on
		_prefs.set_value("persist", on))
	_session_bar.add_child(scope_save, true)
	var spacer: Control = named(Control.new(), "Session Spacer")
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_session_bar.add_child(spacer, true)

	var strip: PanelContainer = named(PanelContainer.new(), "Profile Modes")
	strip.add_theme_stylebox_override("panel", _strip_style())
	var row: HBoxContainer = named(HBoxContainer.new(), "Profile Modes")
	row.add_theme_constant_override("separation", 0)
	strip.add_child(row, true)
	for slot: int in [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]:
		var button: Button = named(Button.new(), "Profile %d" % slot)
		button.text = str(slot)
		button.tooltip_text = ("Profile %d: press %d or click to switch (a new profile "
				+ "starts from the game's own settings).\nCtrl+%d or Ctrl+click saves "
				+ "the current settings here.") % [slot, slot, slot]
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		_style_mode_button(button, 4.0)
		button.pressed.connect(func() -> void:
			if Input.is_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_META):
				_tuner.save_profile(slot)
			else:
				_tuner.apply_profile(slot)
			refresh_profiles())
		row.add_child(button, true)
		_profile_buttons[slot] = button
	_session_bar.add_child(strip, true)
	var profile_save: CheckButton = named(CheckButton.new(), "Profile Autosave")
	profile_save.focus_mode = Control.FOCUS_NONE
	profile_save.button_pressed = _tuner.profile_autosave()
	profile_save.tooltip_text = "Autosave to profile: changes are also written " \
			+ "to the selected profile."
	profile_save.toggled.connect(func(on: bool) -> void:
		_prefs.set_value("profile_autosave", on))
	_session_bar.add_child(profile_save, true)
	refresh_profiles()


## Shows which profile is selected, which slots hold a profile and which are
## empty.
func refresh_profiles() -> void:
	if _tuner == null:
		return
	var saved: Array[int] = _tuner.autoload.profile_slots()
	for slot: int in _profile_buttons:
		var button: Button = _profile_buttons[slot]
		button.set_pressed_no_signal(slot == _tuner.active_profile)
		var alpha: float = 0.85 if saved.has(slot) else 0.3
		button.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, alpha))


## Updates the hotkey button's label from the stored binding.
func refresh_hotkey_label() -> void:
	if _hotkey_button != null and _prefs != null:
		_hotkey_button.text = _prefs.hotkey_label()


## While capturing, the button asks for the new key instead of re-triggering.
func set_hotkey_capturing(on: bool) -> void:
	if _hotkey_button == null:
		return
	_hotkey_button.disabled = on
	var label: String = _prefs.hotkey_label() if _prefs != null else ""
	_hotkey_button.text = "Press a key… (Esc cancels)" if on else label


## Inserts an arbitrary control at the top of the scrolling content, under
## the fixed title bar (public hook for host integrations; the tuner builds
## its own sections directly).
func add_extra_control(control: Control) -> void:
	_box.add_child(control, true)
	_box.move_child(control, 0)  # above all sections


## Adds a collapsible accordion section: "<Title>SectionVBox" holding a flat
## header button that toggles the content's visibility and the content box.
## Returns the content box to fill.
func _collapsible(title: String, collapsed: bool = false) -> VBoxContainer:
	var section: VBoxContainer = named(VBoxContainer.new(), title + " Section")
	section.add_theme_constant_override("separation", 4)
	var header: Button = named(Button.new(), title + " Expand")
	header.focus_mode = Control.FOCUS_NONE
	header.flat = true
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.text = ("▸ " if collapsed else "▾ ") + title
	var content: VBoxContainer = named(VBoxContainer.new(), title)
	content.visible = not collapsed
	content.add_theme_constant_override("separation", 4)
	header.pressed.connect(func() -> void:
		content.visible = not content.visible
		header.text = ("▾ " if content.visible else "▸ ") + title
	)
	section.add_child(header, true)
	section.add_child(content, true)
	_sections_parent.add_child(section, true)
	return content


## Names `node` "<Base><Type>" from free text or a key ("Save scope" ->
## "SaveScopeHBox", "light_energy" -> "LightEnergySlider"). Returns the node.
static func named(node: Node, base: String) -> Node:
	var words: PackedStringArray = base.replace("_", " ").replace("/", " ").split(" ", false)
	var pascal: String = ""
	for word: String in words:
		var clean: String = ""
		for c: String in word:
			if (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or (c >= "0" and c <= "9"):
				clean += c
		if not clean.is_empty():
			pascal += clean[0].to_upper() + clean.substr(1)
	node.name = pascal + _TYPE_SUFFIX.get(node.get_class(), node.get_class())
	return node


# --- Build helpers ---------------------------------------------------------


func _add_separator() -> HSeparator:
	var sep: HSeparator = named(HSeparator.new(), "Section")
	sep.modulate = Color(1.0, 1.0, 1.0, 0.35)
	_sections_parent.add_child(sep, true)
	return sep


func _add_row(parent: Container, label_text: String, control: Control,
		trailing: Control = null, name_base: String = "") -> HBoxContainer:
	var base: String = name_base if not name_base.is_empty() else label_text
	var row: HBoxContainer = named(HBoxContainer.new(), base)
	named(control, base)
	row.add_theme_constant_override("separation", 8)
	# A RichTextLabel so the row can switch to italics (BBCode [i]) while its
	# value is off its default; it wraps long labels at its minimum width.
	var label: RichTextLabel = named(RichTextLabel.new(), base)
	label.bbcode_enabled = true
	label.fit_content = true
	label.scroll_active = false
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("normal_font_size", 12)
	label.add_theme_font_size_override("italics_font_size", 12)
	label.custom_minimum_size = Vector2(140.0, 0.0)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.set_meta("plain_text", label_text)
	_set_label_italic(label, false)
	row.add_child(label, true)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	control.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(control, true)
	# Check rows: clicking the label toggles the button too (the label is
	# otherwise dead space next to a small checkbox).
	if control is BaseButton and (control as BaseButton).toggle_mode:
		label.mouse_filter = Control.MOUSE_FILTER_STOP
		label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		label.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed \
					and event.button_index == MOUSE_BUTTON_LEFT:
				var button: BaseButton = control as BaseButton
				button.button_pressed = not button.button_pressed
		)
	if trailing != null:
		named(trailing, base + " Value")
		trailing.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(trailing, true)
	parent.add_child(row, true)
	return row


## Makes the row's label clickable: clicking it runs the reset callable.
## Only for value rows — toggle rows must not get this, or the reset would
## undo the toggle on the same click.
func _make_resettable(row: HBoxContainer, reset: Callable) -> void:
	var label: RichTextLabel = row.get_child(0) as RichTextLabel
	label.mouse_filter = Control.MOUSE_FILTER_STOP
	label.tooltip_text = "Click to reset to default"
	label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	label.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed \
				and event.button_index == MOUSE_BUTTON_LEFT:
			reset.call()
	)


## Standard slider row: value readout on the right, label click resets.
## With `apply_on_release`, a drag only moves the readout and the value is
## applied once when the drag ends — for settings whose every write costs
## engine work (buffer reallocation, cascade or pipeline rebuilds). Clicks on
## the track and wheel steps still apply immediately: they are single writes.
func _slider_row(parent: Container, label_text: String, slider: HSlider,
		on_change: Callable, reset: Callable, apply_on_release: bool = false,
		name_base: String = "") -> HBoxContainer:
	var value_label := Label.new()
	value_label.add_theme_font_size_override("font_size", 12)
	value_label.custom_minimum_size = Vector2(44.0, 0.0)
	value_label.text = String.num(slider.value, 4)
	# Lambdas capture locals by value: a one-element array is shared state.
	var dragging: Array[bool] = [false]
	if apply_on_release:
		slider.drag_started.connect(func() -> void: dragging[0] = true)
		slider.drag_ended.connect(func(value_changed: bool) -> void:
			dragging[0] = false
			if value_changed:
				on_change.call(slider.value)
		)
	slider.value_changed.connect(func(value: float) -> void:
		value_label.text = String.num(value, 4)
		if not dragging[0]:
			on_change.call(value)
	)
	# The readout is updated together with the slider by row refreshers.
	slider.set_meta("value_label", value_label)
	var row: HBoxContainer = _add_row(parent, label_text, slider, value_label, name_base)
	_make_resettable(row, reset)
	# While the mouse hovers a slider, the wheel adjusts it (and is consumed,
	# so the panel doesn't scroll instead).
	slider.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed:
			var direction: float = 0.0
			if event.button_index == MOUSE_BUTTON_WHEEL_UP:
				direction = 1.0
			elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				direction = -1.0
			if direction != 0.0:
				var wheel_step: float = maxf(slider.step, (slider.max_value - slider.min_value) * 0.01)
				slider.value = clampf(slider.value + direction * wheel_step,
						slider.min_value, slider.max_value)
				get_viewport().set_input_as_handled()
	)
	return row


func _toggle_row(parent: Container, label: String, getter: Callable, setter: Callable) -> CheckButton:
	var check := CheckButton.new()
	check.focus_mode = Control.FOCUS_NONE
	check.button_pressed = bool(getter.call())
	check.toggled.connect(func(on: bool) -> void: setter.call(on))
	_add_row(parent, label, check)
	return check


func _clear_children(node: Node) -> void:
	for child: Node in node.get_children():
		node.remove_child(child)
		child.queue_free()


func _number(value: Variant, fallback: float) -> float:
	return float(value) if value != null else fallback


# --- Section rendering (generic) --------------------------------------------


## A family section: the member selector (bound to the effects model —
## selecting also activates) plus the selected member's rows.
func _build_family_section(box: VBoxContainer, meta: Dictionary) -> void:
	_sections_parent = box
	var family: String = meta["family"]
	# A mode strip, not tabs: exactly one member is active, so the members sit
	# in one rounded bar with the active one filled in
	# ( None | SSAO (built-in) | CORTAO | [XeGTAO] ).
	var strip: PanelContainer = named(PanelContainer.new(), meta["id"] + " Modes")
	strip.add_theme_stylebox_override("panel", _strip_style())
	var row: HBoxContainer = named(HBoxContainer.new(), meta["id"] + " Modes")
	row.add_theme_constant_override("separation", 0)
	strip.add_child(row, true)
	# One group per selector: sharing one across sections would let a scope
	# switch in one section deactivate another section's selection.
	var group := ButtonGroup.new()
	var buttons: Dictionary = {}
	var ids: Array[String] = _effects.available_effects(family)
	for i: int in ids.size():
		var id: String = ids[i]
		if i > 0:
			var divider: VSeparator = named(VSeparator.new(), id + " Mode")
			divider.modulate = Color(1.0, 1.0, 1.0, 0.25)
			row.add_child(divider, true)
		var button: Button = named(Button.new(), id)
		button.text = "None" if id == "disabled" else _effects.get_title(family, id)
		button.toggle_mode = true
		button.button_group = group
		button.focus_mode = Control.FOCUS_NONE
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_style_mode_button(button)
		# toggled (not pressed) so programmatic selection also routes here;
		# the ButtonGroup's deactivation of the old member passes on: false.
		button.toggled.connect(func(on: bool) -> void:
			if on:
				_effects.set_effect(family, id))
		row.add_child(button, true)
		buttons[id] = button
	box.add_child(strip, true)
	var rows_box: VBoxContainer = named(VBoxContainer.new(), meta["id"] + " Rows")
	rows_box.add_theme_constant_override("separation", 4)
	box.add_child(rows_box, true)
	var hint: Label = named(Label.new(), meta["id"] + " Hint")
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 11)
	hint.modulate = Color(1.0, 1.0, 1.0, 0.65)
	box.add_child(hint, true)
	_family_sections[meta["id"]] = {"meta": meta, "rows_box": rows_box,
		"buttons": buttons, "hint": hint}
	_sections_parent = _box
	_on_family_selection_changed(family)


## The mode strip's rounded frame.
static func _strip_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.0, 0.0, 0.0, 0.35)
	style.border_color = Color(1.0, 1.0, 1.0, 0.25)
	style.set_border_width_all(1)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(2.0)
	return style


## Mode strip buttons: flat text, the active member a filled pill.
static func _style_mode_button(button: Button, pad: float = 6.0) -> void:
	var empty := StyleBoxEmpty.new()
	empty.content_margin_left = pad
	empty.content_margin_right = pad
	empty.content_margin_top = 3.0
	empty.content_margin_bottom = 3.0
	var hover: StyleBoxFlat = _pill(Color(1.0, 1.0, 1.0, 0.08), pad)
	var active: StyleBoxFlat = _pill(Color(0.26, 0.48, 0.85, 0.9), pad)
	button.add_theme_stylebox_override("normal", empty)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("pressed", active)
	button.add_theme_stylebox_override("hover_pressed", active)
	button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	button.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 0.7))
	button.add_theme_color_override("font_hover_color", Color.WHITE)
	button.add_theme_color_override("font_pressed_color", Color.WHITE)
	button.add_theme_color_override("font_hover_pressed_color", Color.WHITE)
	button.add_theme_font_size_override("font_size", SELECTOR_FONT_SIZE)


static func _pill(color: Color, pad: float = 6.0) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(4)
	style.content_margin_left = pad
	style.content_margin_right = pad
	style.content_margin_top = 3.0
	style.content_margin_bottom = 3.0
	return style


## A plain section: sub-scopes (when the interface declared more than one)
## get a selector bound to the persisted scope preference; rows render with
## their gate handling.
func _build_section(box: VBoxContainer, meta: Dictionary) -> void:
	var section_id: String = meta["id"]
	var scopes: Array = meta["scopes"]
	if scopes.size() > 1:
		_sections_parent = box
		var grid: GridContainer = named(GridContainer.new(), section_id + " Scopes")
		grid.columns = 2
		# One group per selector: sharing one across sections would let a
		# selection here deactivate another section's selector.
		var group := ButtonGroup.new()
		for scope: Dictionary in scopes:
			var scope_id: String = scope["id"]
			var button: Button = named(Button.new(), scope_id)
			button.add_theme_font_size_override("font_size", SELECTOR_FONT_SIZE)
			button.text = scope["title"]
			button.toggle_mode = true
			button.button_group = group
			button.focus_mode = Control.FOCUS_NONE
			button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			button.button_pressed = _settings.get_scope(section_id) == scope_id
			button.toggled.connect(func(on: bool) -> void:
				if on:
					_settings.set_scope(section_id, scope_id)
					_rebuild_scope_rows(section_id))
			grid.add_child(button, true)
		box.add_child(grid, true)
		var rows_box: VBoxContainer = named(VBoxContainer.new(), section_id + " Rows")
		rows_box.add_theme_constant_override("separation", 4)
		box.add_child(rows_box, true)
		_scoped_rows[section_id] = {"rows_box": rows_box, "meta": meta}
		_rebuild_scope_rows(section_id)
		_sections_parent = _box
		return
	var rows_box: VBoxContainer = named(VBoxContainer.new(), section_id + " Rows")
	rows_box.add_theme_constant_override("separation", 4)
	box.add_child(rows_box, true)
	_render_scope_rows(rows_box, _visible_rows(meta, _settings.get_scope(section_id)))
	_sections_parent = _box


## Re-renders a scoped section's rows after a scope switch.
func _rebuild_scope_rows(section_id: String) -> void:
	var state: Dictionary = _scoped_rows.get(section_id)
	if state.is_empty():
		return
	var rows_box: VBoxContainer = state["rows_box"]
	_clear_children(rows_box)
	_render_scope_rows(rows_box, _visible_rows(state["meta"],
			_settings.get_scope(section_id)))


## Rows of a section visible under `scope`: hidden rows dropped, family-less
## sections match on the row's scope id.
func _visible_rows(meta: Dictionary, scope: String) -> Array:
	var out: Array = []
	for row: Dictionary in _settings.get_rows(meta["id"]):
		if _settings.row_hidden(row):
			continue
		if row.get("scope", "") != scope:
			continue
		out.append(row)
	return out


## Renders one scope's rows in enumeration order: gate-exempt rows render
## directly; the gate row starts a gated block that collects every following
## non-exempt row (collapsing while disabled). So the light section reads
## "Energy … Specular, [Shadows], Bias …" while SSIL reads "[Enabled], Radius …".
func _render_scope_rows(parent: Container, rows: Array) -> void:
	var gated: VBoxContainer = null
	for row: Dictionary in rows:
		var exempt: bool = bool(row.get("gate_exempt", false))
		if gated == null and bool(row.get("gate", false)):
			# The gate row opens the gated block that follows it.
			gated = named(VBoxContainer.new(), row["key"] + " Gated")
			gated.add_theme_constant_override("separation", 4)
			_render_gate(parent, gated, row)
			parent.add_child(gated, true)
			gated.visible = bool(_settings.get_value(row["source"], row["key"]))
			continue
		var target: Container = parent if (exempt or gated == null) else gated
		if not _add_row_entry(target, row):
			continue
		if row.get("note", "") == "restart":
			_add_restart_note(target)


## The gate toggle: writes the gate property through the facade; the gated
## content below follows the state live.
func _render_gate(parent: Container, gated: VBoxContainer, gate: Dictionary) -> void:
	var source: String = gate["source"]
	var key: String = gate["key"]
	var check := CheckButton.new()
	check.focus_mode = Control.FOCUS_NONE
	check.button_pressed = bool(_settings.get_value(source, key))
	check.toggled.connect(func(on: bool) -> void:
		_settings.set_value(source, key, on)
		gated.visible = on)
	_add_row(parent, gate["label"], check, null, key)
	_register_refresher(check, func() -> void:
		var on: bool = bool(_settings.get_value(source, key))
		check.set_pressed_no_signal(on)
		gated.visible = on)


## Renders one schema row of any type through the facade. Returns false when
## the row is not renderable (hidden, unknown type).
func _add_row_entry(parent: Container, row: Dictionary) -> bool:
	if _settings.row_hidden(row):
		return false
	match row["type"]:
		"float":
			_add_float_row(parent, row)
		"int":
			_add_int_row(parent, row)
		"bool":
			_add_bool_row(parent, row)
		"enum":
			_add_enum_row(parent, row)
		"color":
			_add_color_row(parent, row)
		_:
			return false
	return true


## Registers a row's refresh closure so restored state can update the widget
## (signal-free, so refreshing never re-triggers saves). Stale entries (rows
## rebuilt since) are pruned here.
func _register_refresher(widget: Control, refresh: Callable) -> void:
	if not _persistent_rows:
		return
	_row_refreshers = _row_refreshers.filter(func(entry: Dictionary) -> bool:
		return is_instance_valid(entry["widget"]))
	_row_refreshers.append({"widget": widget, "refresh": refresh})


## Shows the current values everywhere after a change the widgets did not
## make (undo / redo): persistent rows refresh, tab and mode rows rebuild.
func refresh_values() -> void:
	_refresh_rows()
	for section_id: String in _scoped_rows:
		_rebuild_scope_rows(section_id)
	for section_id: String in _family_sections:
		_rebuild_family_rows(_family_sections[section_id])
	_update_row_states()


## Re-reads every persistent row's value from its getter into the widget.
func _refresh_rows() -> void:
	_row_refreshers = _row_refreshers.filter(func(entry: Dictionary) -> bool:
		return is_instance_valid(entry["widget"]))
	for entry: Dictionary in _row_refreshers:
		entry["refresh"].call()
	_update_row_states()


## Registers a setting row for the italic "not at its default" label.
func _track_setting_row(row_box: HBoxContainer, source: String, key: String) -> void:
	var state: Dictionary = {"source": source, "key": key,
		"label": row_box.get_child(0) as RichTextLabel}
	_row_states.append(state)
	_update_row_state(state)


func _update_row_states() -> void:
	_row_states = _row_states.filter(func(state: Dictionary) -> bool:
		return is_instance_valid(state["label"]))
	for state: Dictionary in _row_states:
		_update_row_state(state)
	_update_section_headers()


## Italic section headers: a section reads italic while any row it holds is
## off its default — rows in every sub-scope (tab) count, in a family section
## only the selected member's.
func _update_section_headers() -> void:
	var italics: Font = get_theme_font("italics_font", "RichTextLabel")
	for section_id: String in _section_headers:
		var entry: Dictionary = _section_headers[section_id]
		var header: Button = entry["header"]
		if not is_instance_valid(header):
			continue
		if _section_modified(entry["meta"]):
			header.add_theme_font_override("font", italics)
		else:
			header.remove_theme_font_override("font")


func _section_modified(meta: Dictionary) -> bool:
	var family: String = meta["family"]
	var selected: String = _effects.get_effect(family) if not family.is_empty() else ""
	for row: Dictionary in _settings.get_rows(meta["id"]):
		if _settings.row_hidden(row):
			continue
		if not family.is_empty() and row.get("effect", "") != selected:
			continue
		if _settings.is_modified(row["source"], row["key"]):
			return true
	return false


## The label turns italic while the value differs from the default a label
## click restores, and upright again once it matches.
func _update_row_state(state: Dictionary) -> void:
	_set_label_italic(state["label"], _settings.is_modified(state["source"], state["key"]))


## Sets a row label's BBCode from its plain text, in italics or not.
static func _set_label_italic(label: RichTextLabel, italic: bool) -> void:
	var plain: String = label.get_meta("plain_text", "")
	var escaped: String = plain.replace("[", "[lb]")
	var text: String = "[i]%s[/i]" % escaped if italic else escaped
	if label.text != text:
		label.text = text


## Updates a slider's value readout (also called by row refreshers, which
## bypass value_changed).
func _update_value_label(slider: HSlider) -> void:
	if slider.has_meta("value_label"):
		var label: Label = slider.get_meta("value_label")
		if label != null:
			label.text = String.num(slider.value, 4)


func _add_float_row(parent: Container, row: Dictionary) -> void:
	var source: String = row["source"]
	var key: String = row["key"]
	var slider := HSlider.new()
	slider.min_value = float(row["min"])
	slider.max_value = float(row["max"])
	slider.step = float(row["step"])
	slider.value = _number(_settings.get_value(source, key), float(row["min"]))
	slider.custom_minimum_size = Vector2(100.0, 16.0)
	slider.focus_mode = Control.FOCUS_NONE
	var row_box: HBoxContainer = _slider_row(parent, row["label"], slider,
		func(value: float) -> void: _settings.set_value(source, key, value),
		func() -> void:
			_settings.reset(source, key)
			slider.set_value_no_signal(_number(
				_settings.get_value(source, key), slider.min_value))
			_update_value_label(slider),
		bool(row.get("apply_on_release", false)), key)
	_track_setting_row(row_box, source, key)
	_register_refresher(slider, func() -> void:
		var value: Variant = _settings.get_value(source, key)
		slider.set_value_no_signal(_number(value, slider.min_value))
		_update_value_label(slider))


func _add_int_row(parent: Container, row: Dictionary) -> void:
	var source: String = row["source"]
	var key: String = row["key"]
	var slider := HSlider.new()
	slider.min_value = float(row["min"])
	slider.max_value = float(row["max"])
	slider.step = 1.0
	slider.value = _number(_settings.get_value(source, key), float(row["min"]))
	slider.custom_minimum_size = Vector2(100.0, 16.0)
	slider.focus_mode = Control.FOCUS_NONE
	var row_box: HBoxContainer = _slider_row(parent, row["label"], slider,
		func(value: float) -> void: _settings.set_value(source, key, int(value)),
		func() -> void:
			_settings.reset(source, key)
			slider.set_value_no_signal(_number(
				_settings.get_value(source, key), slider.min_value))
			_update_value_label(slider),
		bool(row.get("apply_on_release", false)), key)
	_track_setting_row(row_box, source, key)
	_register_refresher(slider, func() -> void:
		var value: Variant = _settings.get_value(source, key)
		slider.set_value_no_signal(_number(value, slider.min_value))
		_update_value_label(slider))


func _add_bool_row(parent: Container, row: Dictionary) -> void:
	var source: String = row["source"]
	var key: String = row["key"]
	var check := CheckButton.new()
	check.focus_mode = Control.FOCUS_NONE
	check.button_pressed = bool(_settings.get_value(source, key))
	check.toggled.connect(func(on: bool) -> void:
		_settings.set_value(source, key, on)
	)
	var row_box: HBoxContainer = _add_row(parent, row["label"], check, null, key)
	_track_setting_row(row_box, source, key)
	_register_refresher(check, func() -> void:
		check.set_pressed_no_signal(bool(_settings.get_value(source, key))))


func _add_color_row(parent: Container, row: Dictionary) -> void:
	var source: String = row["source"]
	var key: String = row["key"]
	var picker := ColorPickerButton.new()
	picker.custom_minimum_size = Vector2(60.0, 20.0)
	picker.focus_mode = Control.FOCUS_NONE
	var value: Variant = _settings.get_value(source, key)
	if value is Color:
		picker.color = value
	picker.color_changed.connect(func(color: Color) -> void:
		_settings.set_value(source, key, color)
	)
	var row_box: HBoxContainer = _add_row(parent, row["label"], picker, null, key)
	_track_setting_row(row_box, source, key)
	_make_resettable(row_box, func() -> void:
		_settings.reset(source, key)
		var current: Variant = _settings.get_value(source, key)
		if current is Color:
			picker.color = current)
	_register_refresher(picker, func() -> void:
		var current: Variant = _settings.get_value(source, key)
		if current is Color:
			picker.color = current)


func _add_enum_row(parent: Container, row: Dictionary) -> void:
	var source: String = row["source"]
	var key: String = row["key"]
	var select := OptionButton.new()
	select.add_theme_font_size_override("font_size", 12)
	select.focus_mode = Control.FOCUS_NONE
	# Long option names ("FSR 2.2 (Slow)", "Adaptive") must not widen the
	# panel: the button takes the row's width and clips its text.
	select.fit_to_longest_item = false
	select.clip_text = true
	for option: String in row["options"]:
		select.add_item(option)
	# Optional "values" maps option index -> stored value (defaults to index).
	var values: Array = row.get("values", range(row["options"].size()))
	var stored: int = int(_number(_settings.get_value(source, key), 0.0))
	var current_index: int = values.find(stored)
	if current_index < 0:
		current_index = 0
	select.select(current_index)
	select.item_selected.connect(func(index: int) -> void:
		_settings.set_value(source, key, values[index])
	)
	var row_box: HBoxContainer = _add_row(parent, row["label"], select, null, key)
	_track_setting_row(row_box, source, key)
	_make_resettable(row_box, func() -> void:
		_settings.reset(source, key)
		var value: int = int(_number(_settings.get_value(source, key), 0.0))
		var index: int = values.find(value)
		select.select(index if index >= 0 else 0))
	_register_refresher(select, func() -> void:
		var value: int = int(_number(_settings.get_value(source, key), 0.0))
		var value_index: int = values.find(value)
		select.select(value_index if value_index >= 0 else 0))


## Restart-required entries note (multi-bounce AO and future project rows).
func _add_restart_note(parent: Container) -> void:
	var note: Label = named(Label.new(), "Restart Note")
	note.text = "Project setting: applied on the next engine restart."
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_size_override("font_size", 11)
	note.modulate = Color(1.0, 1.0, 1.0, 0.6)
	parent.add_child(note, true)


# --- Family selection -------------------------------------------------------


func _on_family_selection_changed(family: String) -> void:
	var selected: String = _effects.get_effect(family)
	for section_id: String in _family_sections:
		var state: Dictionary = _family_sections[section_id]
		if state["meta"]["family"] != family:
			continue
		for id: String in state["buttons"]:
			(state["buttons"][id] as Button).set_pressed_no_signal(id == selected)
		_rebuild_family_rows(state)
		var hint: String = _effects.get_effect_hint(family)
		var hint_label: Label = state["hint"]
		hint_label.text = hint
		hint_label.visible = not hint.is_empty()
	_update_section_headers()


## The selected member's rows: rows owned by that effect (built-in SSAO's
## environment/rendering/project rows, or the selected module's rows).
func _rebuild_family_rows(state: Dictionary) -> void:
	var rows_box: VBoxContainer = state["rows_box"]
	_clear_children(rows_box)
	var family: String = state["meta"]["family"]
	var selected: String = _effects.get_effect(family)
	var rows: Array = []
	for row: Dictionary in _settings.get_rows(state["meta"]["id"]):
		if _settings.row_hidden(row):
			continue
		if row.get("effect", "") != selected:
			continue
		rows.append(row)
	GRTLog.debug("family rows rebuild: section=%s selected=%s rows=%d"
			% [state["meta"]["id"], selected, rows.size()])
	if rows.is_empty():
		var note: Label = named(Label.new(), "No Parameters")
		note.text = "No parameters for this effect."
		note.add_theme_font_size_override("font_size", 12)
		note.modulate = Color(1.0, 1.0, 1.0, 0.6)
		rows_box.add_child(note, true)
		return
	_render_scope_rows(rows_box, rows)


## After an effects restore: refresh every family selector (a boot restore no
## longer emits selection_changed) and the scene toggles.
func _on_effects_restored() -> void:
	for section_id: String in _family_sections:
		_on_family_selection_changed(_family_sections[section_id]["meta"]["family"])
	_refresh_toggles()


# --- Scene / camera / light sections ---------------------------------------


func _build_scene_toggles() -> void:
	_toggle_checks["textures"] = _toggle_row(_scene_box, "(T)extures",
		func() -> bool: return not _toggles.is_textures_off(),
		func(on: bool) -> void: _toggles.set_textures_off(not on))
	_toggle_checks["lighting"] = _toggle_row(_scene_box, "(L)ighting",
		func() -> bool: return not _toggles.is_lighting_off(),
		func(on: bool) -> void: _toggles.set_lighting_off(not on))
	_toggle_checks["sky"] = _toggle_row(_scene_box, "S(k)y",
		func() -> bool: return not _toggles.is_sky_off(),
		func(on: bool) -> void: _toggles.set_sky_off(not on))


func _refresh_toggles() -> void:
	if _toggles == null:
		return
	(_toggle_checks["textures"] as CheckButton).set_pressed_no_signal(not _toggles.is_textures_off())
	(_toggle_checks["lighting"] as CheckButton).set_pressed_no_signal(not _toggles.is_lighting_off())
	(_toggle_checks["sky"] as CheckButton).set_pressed_no_signal(not _toggles.is_sky_off())


func _build_camera_controls(parent: Container) -> void:
	if _camera == null:
		return
	var fov_slider := HSlider.new()
	fov_slider.min_value = 30.0
	fov_slider.max_value = 110.0
	fov_slider.step = 1.0
	fov_slider.value = _camera.fov
	fov_slider.custom_minimum_size = Vector2(120.0, 16.0)
	fov_slider.focus_mode = Control.FOCUS_NONE
	var fly: GRTFlyCamera = _camera as GRTFlyCamera
	if fly != null:
		_slider_row(parent, "Camera FOV", fov_slider,
			func(value: float) -> void: fly.adjust_fov(value),
			func() -> void: fly.adjust_fov(GRTFlyCamera.DEFAULT_FOV))
		# Keep the slider in sync with mouse-wheel FOV changes.
		fly.fov_changed.connect(func(f: float) -> void:
			fov_slider.value = f
		)
	else:
		_slider_row(parent, "Camera FOV", fov_slider,
			func(value: float) -> void: _camera.fov = value,
			func() -> void: _camera.fov = GRTFlyCamera.DEFAULT_FOV)


func _build_light_controls(parent: Container) -> void:
	# Already built, or no usable light yet (a host may add or replace it after
	# this panel is created; retarget_sun() fills the rows in then).
	if _sun_azimuth != null or not is_instance_valid(_sun):
		return
	_sun_azimuth = HSlider.new()
	_sun_azimuth.min_value = -180.0
	_sun_azimuth.max_value = 180.0
	_sun_azimuth.step = 1.0
	_sun_azimuth.value = _sun.rotation_degrees.y
	_sun_azimuth.custom_minimum_size = Vector2(120.0, 16.0)
	_sun_azimuth.focus_mode = Control.FOCUS_NONE

	_sun_elevation = HSlider.new()
	_sun_elevation.min_value = 0.0
	_sun_elevation.max_value = 180.0
	_sun_elevation.step = 1.0
	_sun_elevation.value = -_sun.rotation_degrees.x
	_sun_elevation.custom_minimum_size = Vector2(120.0, 16.0)
	_sun_elevation.focus_mode = Control.FOCUS_NONE

	_slider_row(parent, "Sun azimuth", _sun_azimuth,
		func(_value: float) -> void: _update_sun(),
		func() -> void: _sun_azimuth.value = _sun_home_azimuth)
	_slider_row(parent, "Sun elevation", _sun_elevation,
		func(_value: float) -> void: _update_sun(),
		func() -> void: _sun_elevation.value = _sun_home_elevation)


## Points the sun rows at a replacement light. A host may free and rebuild its
## lighting (Sky3D or otherwise) after startup, in whatever arrangement it
## uses; the panel keeps working instead of holding a dangling reference.
func retarget_sun(sun: DirectionalLight3D) -> void:
	if not is_instance_valid(sun):
		sun = null
	if sun == _sun:
		return
	_sun = sun
	if sun == null:
		return
	_sun_home_azimuth = sun.rotation_degrees.y
	_sun_home_elevation = -sun.rotation_degrees.x
	if _sun_azimuth == null:
		if _light_box != null:
			_build_light_controls(_light_box)
		return
	_sun_azimuth.set_value_no_signal(sun.rotation_degrees.y)
	_sun_elevation.set_value_no_signal(-sun.rotation_degrees.x)


func _update_sun() -> void:
	if is_instance_valid(_sun):
		_sun.rotation_degrees = Vector3(-_sun_elevation.value, _sun_azimuth.value, 0.0)


# --- Module note ------------------------------------------------------------


func _build_module_note() -> void:
	var missing: Array[String] = []
	var available: Array[String] = _effects.available_effects("ao")
	for id: String in KNOWN_MODULES:
		if not available.has(id):
			missing.append(_effects.get_title("ao", id))
	if missing.is_empty():
		return
	var note: Label = named(Label.new(), "Missing Modules")
	var text: String = "Modules not installed: "
	for i: int in missing.size():
		if i > 0:
			text += ", "
		text += missing[i]
	text += "\nSee design_notes.md."
	note.text = text
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_size_override("font_size", 11)
	note.modulate = Color(1.0, 1.0, 1.0, 0.6)
	_sections_parent.add_child(note, true)
