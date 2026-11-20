class_name GRTPanel
extends PanelContainer
## Right-hand settings panel. The AO mode section is generated from
## GRTEffects.get_mode_schema(); scene/camera/light rows are static. Modes from
## missing optional modules are not shown. Clicking a slider's label resets it
## to its default value.

const DEFAULT_FOV := 75.0

var _effects: GRTEffects
var _toggles: GRTSceneToggles
var _camera: Camera3D
var _sun: DirectionalLight3D
var _render_options: GRTRenderOptions
## The sun's rotation at setup time doubles as each slider's reset default.
var _sun_home_azimuth: float = -32.0
var _sun_home_elevation: float = 75.0
var _box: VBoxContainer
var _modes_grid: GridContainer
var _settings_box: VBoxContainer
var _scene_box: VBoxContainer
## Holds the sun sliders so they can be created later if the host replaces its
## light after the panel was built.
var _light_box: VBoxContainer
var _sun_azimuth: HSlider
var _sun_elevation: HSlider
## Branding row: title + the X close button.
var _title_row: HBoxContainer
var _title_label: Label
var _close_button: Button
## The tuner session this panel belongs to (set via setup_tuner()).
var _tuner: GRTTuner
var _hotkey_button: Button
## Container the tuning sections are built into: `_box` itself, or the
## content of the top-level "Settings" collapsible while it is being filled.
var _sections_parent: VBoxContainer
var _mode_group := ButtonGroup.new()
var _mode_buttons: Dictionary = {}  # mode -> Button
var _toggle_checks: Dictionary = {}  # "textures"/"lighting"/"sky" -> CheckButton
var _mode_hint: Label
## Refresh closures for the schema rows: {widget: Control, refresh: Callable}.
## Called (with invalid widgets pruned) whenever restored state arrives, so
## rows built before the autoload's startup restore show the real values.
var _row_refreshers: Array[Dictionary] = []
## While building the persistent render sections (AA / quality / SSIL / SSR /
## contact) their rows register refreshers; the AO mode rows don't (they are
## rebuilt wholesale on mode change / restore instead).
var _persistent_rows: bool = false
## [header, content, separator] of the SSAO quality section, shown only while
## the built-in SSAO mode is active.
var _ssao_section: Array = []


func _ready() -> void:
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 1.0
	# Full height; the extra right offset keeps breathing room between the
	# content and the screen edge.
	offset_left = -368.0
	offset_right = -24.0
	offset_top = 0.0
	offset_bottom = 0.0

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin)

	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	margin.add_child(scroll)

	_box = VBoxContainer.new()
	_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_box.add_theme_constant_override("separation", 6)
	scroll.add_child(_box)

	# Title row: branding + close button (the button only works once
	# setup_tuner() hands the panel its session).
	_title_row = HBoxContainer.new()
	_title_row.add_theme_constant_override("separation", 8)
	_box.add_child(_title_row)
	_title_label = Label.new()
	_title_label.text = "Godot Render Tuner"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_row.add_child(_title_label)
	_close_button = Button.new()
	_close_button.text = "X"
	_close_button.focus_mode = Control.FOCUS_NONE
	_close_button.tooltip_text = "Close GRT"
	_close_button.pressed.connect(func() -> void:
		if _tuner != null:
			_tuner.request_close()
	)
	_title_row.add_child(_close_button)
	_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title_label.add_theme_font_size_override("font_size", 22)
	_sections_parent = _box

	_modes_grid = GridContainer.new()
	_modes_grid.columns = 2
	_modes_grid.add_theme_constant_override("h_separation", 6)
	_modes_grid.add_theme_constant_override("v_separation", 6)
	_settings_box = VBoxContainer.new()
	_settings_box.add_theme_constant_override("separation", 4)
	_scene_box = VBoxContainer.new()
	_scene_box.add_theme_constant_override("separation", 4)


func setup(effects: GRTEffects, toggles: GRTSceneToggles, camera: Camera3D, sun: DirectionalLight3D, render_options: GRTRenderOptions) -> void:
	_effects = effects
	_toggles = toggles
	_camera = camera
	_sun = sun if is_instance_valid(sun) else null
	_render_options = render_options
	if _sun != null:
		_sun_home_azimuth = _sun.rotation_degrees.y
		_sun_home_elevation = -_sun.rotation_degrees.x
	effects.mode_changed.connect(_on_mode_changed)
	toggles.feature_state_changed.connect(_refresh_toggles)
	effects.state_restored.connect(_on_effects_restored)
	toggles.state_restored.connect(_refresh_toggles)
	if render_options != null:
		render_options.state_restored.connect(_refresh_rows)

	_add_separator()
	var scene_content: VBoxContainer = _collapsible("Scene")
	_build_scene_toggles()
	scene_content.add_child(_scene_box)
	_build_camera_controls(scene_content)
	_light_box = VBoxContainer.new()
	_light_box.add_theme_constant_override("separation", 4)
	scene_content.add_child(_light_box)
	_build_light_controls(_light_box)
	_add_separator()
	var ao_content: VBoxContainer = _collapsible("AO mode & settings")
	_build_mode_buttons()
	ao_content.add_child(_modes_grid)
	ao_content.add_child(_settings_box)
	_mode_hint = Label.new()
	_mode_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_mode_hint.add_theme_font_size_override("font_size", 11)
	_mode_hint.modulate = Color(1.0, 1.0, 1.0, 0.65)
	ao_content.add_child(_mode_hint)
	_add_separator()
	_build_aa_section()
	_build_extra_sections()
	_build_module_note()

	_on_mode_changed(effects.get_mode())


## Hands the panel its session: brands the title with the autoload version,
## adds the X close target, the Tuner settings section (top of the panel) and
## the keyboard-command footer. Called by GRTTuner right after setup().
func setup_tuner(tuner: GRTTuner) -> void:
	_tuner = tuner
	_title_label.text = "Godot Render Tuner - " + _tuner.autoload.version
	_close_button.visible = true
	# The hotkey button follows meta changes (e.g. a programmatic rebind); the
	# key and its modifiers arrive as separate writes, so refresh on both.
	_tuner.autoload.tuner_meta_changed.connect(func(key: String) -> void:
		if key == "hotkey_key" or key == "hotkey_mods":
			refresh_hotkey_label()
	)

	var tuner_box := VBoxContainer.new()
	# The session options live in their own collapsible "Settings" group at
	# the top of the panel (collapsed by default).
	_sections_parent = tuner_box
	var settings_content: VBoxContainer = _collapsible("Settings", true)
	_sections_parent = settings_content
	# Save scope first, then the startup/persistence options.
	settings_content.add_child(_tuner._build_scope_selector())
	var apply_check: CheckButton = _toggle_row(settings_content, "Load environment settings at start",
		func() -> bool: return _tuner.autoload.meta_get("apply_at_start", true),
		func(on: bool) -> void: _tuner.autoload.set_tuner_meta("apply_at_start", on))
	apply_check.tooltip_text = "Off: grt_config.ini is not applied on boot or " \
			+ "scene change. The scene's own environment is still read so the " \
			+ "panel mirrors it."
	var persist_check: CheckButton = _toggle_row(settings_content, "Persist settings",
		func() -> bool: return _tuner.persist,
		func(on: bool) -> void:
			_tuner.persist = on
			_tuner.autoload.set_tuner_meta("persist", on))
	persist_check.tooltip_text = "When off, changes last only for this session " \
			+ "(testing) and nothing is written to grt_config.ini."
	var export_check: CheckButton = _toggle_row(settings_content, "Overlay in exported game",
		func() -> bool: return _tuner.autoload.meta_get("overlay_in_export", false),
		func(on: bool) -> void: _tuner.autoload.set_tuner_meta("overlay_in_export", on))
	export_check.tooltip_text = "Allows the overlay hotkey to work in exported " \
			+ "builds. Off by default for shipping."
	_hotkey_button = Button.new()
	_hotkey_button.focus_mode = Control.FOCUS_NONE
	_hotkey_button.tooltip_text = "Click, then press a key combo (e.g. Alt+`): " \
			+ "it becomes the overlay hotkey. Esc cancels."
	_hotkey_button.pressed.connect(func() -> void: _tuner.begin_hotkey_capture())
	var hotkey_row := HBoxContainer.new()
	hotkey_row.add_theme_constant_override("separation", 8)
	var hotkey_label := Label.new()
	hotkey_label.text = "Overlay hotkey"
	hotkey_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hotkey_row.add_child(hotkey_label)
	_hotkey_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hotkey_row.add_child(_hotkey_button)
	settings_content.add_child(hotkey_row)
	refresh_hotkey_label()
	_sections_parent = _box
	add_extra_control(tuner_box)

	# Keyboard commands, at the bottom of the panel.
	var keys := Label.new()
	keys.text = ("(%s) close · (F9) panel · (F12) HUD · (R)eset pose · "
			+ "(Tab) cycle modes · Esc mouse") % _hotkey_text()
	keys.add_theme_font_size_override("font_size", 11)
	keys.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	keys.modulate = Color(1.0, 1.0, 1.0, 0.65)
	_box.add_child(keys)


## The bound hotkey key (physical keycode int) from the autoload meta.
func _hotkey_key() -> int:
	return int(_tuner.autoload.meta_get("hotkey_key", KEY_QUOTELEFT))


## Human-readable key name: the raw character for printable ASCII keys
## (backtick, letters, digits), the engine name otherwise (F10, Escape…).
func _hotkey_suffix() -> String:
	var key: int = _hotkey_key()
	if key >= 32 and key < 128:
		return String.chr(key)
	var keycode: Key = key
	return OS.get_keycode_string(keycode)


## Full combo label from the stored modifier mask, e.g. "Alt+`".
func _hotkey_text() -> String:
	var mods: int = int(_tuner.autoload.meta_get("hotkey_mods", 2))
	var text: String = ""
	if mods & 1:
		text += "Ctrl+"
	if mods & 2:
		text += "Alt+"
	if mods & 4:
		text += "Shift+"
	if mods & 8:
		text += "Meta+"
	return text + _hotkey_suffix()


## Updates the hotkey button's label from the stored binding.
func refresh_hotkey_label() -> void:
	if _hotkey_button != null:
		_hotkey_button.text = _hotkey_text()


## While capturing, the button asks for the new key instead of re-triggering.
func set_hotkey_capturing(on: bool) -> void:
	if _hotkey_button == null:
		return
	_hotkey_button.disabled = on
	_hotkey_button.text = "Press a key… (Esc cancels)" if on else _hotkey_text()


## Inserts an arbitrary control right under the title (public hook for host
## integrations; the tuner builds its own sections directly).
func add_extra_control(control: Control) -> void:
	_box.add_child(control)
	_box.move_child(control, 1)  # below the title, above all sections


## Adds a collapsible accordion section: a flat header button that toggles the
## content's visibility. Returns the content box to fill.
func _collapsible(title: String, collapsed: bool = false) -> VBoxContainer:
	var header := Button.new()
	header.focus_mode = Control.FOCUS_NONE
	header.flat = true
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.text = ("▸ " if collapsed else "▾ ") + title
	var content := VBoxContainer.new()
	content.visible = not collapsed
	content.add_theme_constant_override("separation", 4)
	header.pressed.connect(func() -> void:
		content.visible = not content.visible
		header.text = ("▾ " if content.visible else "▸ ") + title
	)
	_sections_parent.add_child(header)
	_sections_parent.add_child(content)
	return content


## Same, but also returns the header so a whole section can be hidden
## (see the SSAO quality section, shown only in the SSAO mode).
func _collapsible_pair(title: String) -> Array:
	var header := Button.new()
	header.focus_mode = Control.FOCUS_NONE
	header.flat = true
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.text = "▾ " + title
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 4)
	header.pressed.connect(func() -> void:
		content.visible = not content.visible
		header.text = ("▾ " if content.visible else "▸ ") + title
	)
	_sections_parent.add_child(header)
	_sections_parent.add_child(content)
	return [content, header]


# --- Build helpers ---------------------------------------------------------


func _heading(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 14)
	return label


func _add_separator() -> HSeparator:
	var sep := HSeparator.new()
	sep.modulate = Color(1.0, 1.0, 1.0, 0.35)
	_sections_parent.add_child(sep)
	return sep


func _add_row(parent: Container, label_text: String, control: Control, trailing: Control = null) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(140.0, 0.0)
	# Wrap instead of overflowing the panel on long labels (the min width is
	# clamped to the container when autowrap is on, see Label::get_minimum_size).
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	control.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(control)
	# Check rows: clicking the label toggles the button too (the label is
	# otherwise dead space next to a small checkbox).
	if control is BaseButton and (control as BaseButton).toggle_mode:
		label.mouse_filter = Control.MOUSE_FILTER_STOP
		label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		label.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed \
					and event.button_index == MOUSE_BUTTON_LEFT:
				var button := control as BaseButton
				button.button_pressed = not button.button_pressed
		)
	if trailing != null:
		trailing.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(trailing)
	parent.add_child(row)
	return row


## Makes the row's label clickable: clicking it runs the reset callable.
func _make_resettable(row: HBoxContainer, reset: Callable) -> void:
	var label := row.get_child(0) as Label
	label.mouse_filter = Control.MOUSE_FILTER_STOP
	label.tooltip_text = "Click to reset to default"
	label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	label.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed \
				and event.button_index == MOUSE_BUTTON_LEFT:
			reset.call()
	)


## Standard slider row: value readout on the right, label click resets.
func _slider_row(parent: Container, label_text: String, slider: HSlider,
		default_value: float, on_change: Callable) -> void:
	var value_label := Label.new()
	value_label.custom_minimum_size = Vector2(44.0, 0.0)
	value_label.text = String.num(slider.value, 4)
	slider.value_changed.connect(func(value: float) -> void:
		value_label.text = String.num(value, 4)
		on_change.call(value)
	)
	# The readout is updated together with the slider by row refreshers.
	slider.set_meta("value_label", value_label)
	var row: HBoxContainer = _add_row(parent, label_text, slider, value_label)
	_make_resettable(row, func() -> void: slider.value = default_value)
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


func _toggle_row(parent: Container, label: String, getter: Callable, setter: Callable) -> CheckButton:
	var check := CheckButton.new()
	check.focus_mode = Control.FOCUS_NONE
	check.button_pressed = getter.call()
	check.toggled.connect(func(on: bool) -> void: setter.call(on))
	_add_row(parent, label, check)
	return check


func _clear_children(node: Node) -> void:
	for child: Node in node.get_children():
		node.remove_child(child)
		child.queue_free()


# --- AO mode section -------------------------------------------------------


func _build_mode_buttons() -> void:
	for mode: int in _effects.available_modes:
		var button := Button.new()
		var position: int = _effects.available_modes.find(mode)
		# Keys 1-4 select modes positionally; show that on the button.
		button.text = _effects.get_mode_name(mode) if position > 3 \
				else "(%d) %s" % [position + 1, _effects.get_mode_name(mode)]
		button.toggle_mode = true
		button.button_group = _mode_group
		button.focus_mode = Control.FOCUS_NONE
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(func() -> void: _effects.set_mode(mode))
		_modes_grid.add_child(button)
		_mode_buttons[mode] = button


func _rebuild_settings_box() -> void:
	_clear_children(_settings_box)
	var schema: Array = _effects.get_mode_schema(_effects.get_mode())
	if schema.is_empty():
		var empty := Label.new()
		empty.text = "No parameters for this mode."
		empty.add_theme_font_size_override("font_size", 12)
		empty.modulate = Color(1.0, 1.0, 1.0, 0.6)
		_settings_box.add_child(empty)
		return
	_build_schema_section(_settings_box, schema,
		func(key: String) -> Variant: return _effects.get_setting(_effects.get_mode(), key),
		func(key: String, value: Variant) -> void: _effects.apply_setting(_effects.get_mode(), key, value))


## Generic schema section renderer: works for AO modes (via the manager) and
## for GRTRenderOptions sections (AA / SSIL / SSR / contact shadows).
func _build_schema_section(parent: Container, schema: Array, getter: Callable, setter: Callable) -> void:
	for entry: Dictionary in schema:
		match entry["type"]:
			"float":
				_add_float_row(parent, entry, getter, setter)
			"int":
				_add_int_row(parent, entry, getter, setter)
			"bool":
				_add_bool_row(parent, entry, getter, setter)
			"enum":
				_add_enum_row(parent, entry, getter, setter)


## Registers a row's refresh closure so restored state can update the widget
## (signal-free, so refreshing never re-triggers saves). Only rows of the
## persistent render sections register: the AO mode section is rebuilt
## wholesale instead (its rows would go stale after _clear_children).
func _register_refresher(widget: Control, refresh: Callable) -> void:
	if _persistent_rows:
		_row_refreshers.append({"widget": widget, "refresh": refresh})


## Re-reads every persistent row's value from its getter into the widget.
func _refresh_rows() -> void:
	for entry: Dictionary in _row_refreshers:
		var widget: Control = entry["widget"]
		if is_instance_valid(widget):
			entry["refresh"].call()


## Updates a slider's value readout (also called by row refreshers, which
## bypass value_changed).
func _update_value_label(slider: HSlider) -> void:
	if slider.has_meta("value_label"):
		var label := slider.get_meta("value_label") as Label
		if label != null:
			label.text = String.num(slider.value, 4)


## After a manager restore: refresh the mode buttons (a boot restore no
## longer emits mode_changed), the scene toggles, and rebuild the mode
## settings rows from the live state.
func _on_effects_restored() -> void:
	_on_mode_changed(_effects.get_mode())
	_refresh_toggles()


func _add_float_row(parent: Container, entry: Dictionary, getter: Callable, setter: Callable) -> void:
	var slider := HSlider.new()
	slider.min_value = entry["min"]
	slider.max_value = entry["max"]
	slider.step = entry["step"]
	var raw: Variant = getter.call(entry["key"])
	var current: float = float(raw) if raw != null else float(entry.get("default", 0.0))
	slider.value = current
	slider.custom_minimum_size = Vector2(100.0, 16.0)
	slider.focus_mode = Control.FOCUS_NONE
	_slider_row(parent, entry["label"], slider,
		float(entry.get("default", current)),
		func(value: float) -> void: setter.call(entry["key"], value))
	_register_refresher(slider, func() -> void:
		var value: Variant = getter.call(entry["key"])
		slider.set_value_no_signal(float(value) if value != null else float(entry.get("default", 0.0)))
		_update_value_label(slider))


func _add_int_row(parent: Container, entry: Dictionary, getter: Callable, setter: Callable) -> void:
	var slider := HSlider.new()
	slider.min_value = entry["min"]
	slider.max_value = entry["max"]
	slider.step = 1.0
	var raw: Variant = getter.call(entry["key"])
	var current: int = int(raw) if raw != null else int(entry.get("default", 0))
	slider.value = current
	slider.custom_minimum_size = Vector2(100.0, 16.0)
	slider.focus_mode = Control.FOCUS_NONE
	_slider_row(parent, entry["label"], slider,
		float(int(entry.get("default", current))),
		func(value: float) -> void: setter.call(entry["key"], int(value)))
	_register_refresher(slider, func() -> void:
		var value: Variant = getter.call(entry["key"])
		slider.set_value_no_signal(float(int(value)) if value != null else float(int(entry.get("default", 0))))
		_update_value_label(slider))


func _add_bool_row(parent: Container, entry: Dictionary, getter: Callable, setter: Callable) -> void:
	var check := CheckButton.new()
	check.focus_mode = Control.FOCUS_NONE
	var raw: Variant = getter.call(entry["key"])
	check.button_pressed = bool(raw) if raw != null else bool(entry.get("default", false))
	check.toggled.connect(func(on: bool) -> void:
		setter.call(entry["key"], on)
	)
	_add_row(parent, entry["label"], check)
	_register_refresher(check, func() -> void:
		var value: Variant = getter.call(entry["key"])
		check.set_pressed_no_signal(bool(value) if value != null else bool(entry.get("default", false))))


func _add_enum_row(parent: Container, entry: Dictionary, getter: Callable, setter: Callable) -> void:
	var select := OptionButton.new()
	select.focus_mode = Control.FOCUS_NONE
	for option: String in entry["options"]:
		select.add_item(option)
	# Optional "values" maps option index -> stored value (defaults to index).
	var values: Array = entry.get("values", range(entry["options"].size()))
	var stored: int = int(getter.call(entry["key"]))
	var current_index: int = values.find(stored)
	if current_index < 0:
		current_index = 0
	var default_stored: int = int(entry.get("default", stored))
	var default_index: int = values.find(default_stored)
	if default_index < 0:
		default_index = 0
	select.select(current_index)
	select.item_selected.connect(func(index: int) -> void:
		setter.call(entry["key"], values[index])
	)
	var row: HBoxContainer = _add_row(parent, entry["label"], select)
	_make_resettable(row, func() -> void:
		select.select(default_index)
		setter.call(entry["key"], values[default_index]))
	_register_refresher(select, func() -> void:
		var value: int = int(getter.call(entry["key"]))
		var value_index: int = values.find(value)
		select.select(value_index if value_index >= 0 else 0))


func _on_mode_changed(mode: int) -> void:
	for m: int in _mode_buttons:
		(_mode_buttons[m] as Button).set_pressed_no_signal(m == mode)
	_rebuild_settings_box()
	_update_ssao_section_visibility(mode)
	if _mode_hint != null:
		_mode_hint.text = _effects.get_mode_hint(mode) if _effects != null else ""
		_mode_hint.visible = not _mode_hint.text.is_empty()


## The built-in SSAO's quality settings only matter while that mode is active.
func _update_ssao_section_visibility(mode: int) -> void:
	if _ssao_section.is_empty():
		return
	var show: bool = mode == GRTEffects.Mode.SSAO
	for node: Node in _ssao_section:
		node.visible = show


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
	var fly := _camera as GRTFlyCamera
	if fly != null:
		_slider_row(parent, "Camera FOV", fov_slider, GRTFlyCamera.DEFAULT_FOV,
			func(value: float) -> void: fly.adjust_fov(value))
		# Keep the slider in sync with mouse-wheel FOV changes.
		fly.fov_changed.connect(func(f: float) -> void:
			fov_slider.value = f
		)
	else:
		_slider_row(parent, "Camera FOV", fov_slider, 75.0,
			func(value: float) -> void: _camera.fov = value)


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

	_slider_row(parent, "Sun azimuth", _sun_azimuth, _sun_home_azimuth,
		func(_value: float) -> void: _update_sun())
	_slider_row(parent, "Sun elevation", _sun_elevation, _sun_home_elevation,
		func(_value: float) -> void: _update_sun())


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


# --- Rendering sections (AA / extra) ----------------------------------------


func _build_aa_section() -> void:
	if _render_options == null:
		return
	var aa_schema: Array = _render_options.get_section_schema("aa")
	if aa_schema.size() > 0:
		_persistent_rows = true
		var aa_box: VBoxContainer = _collapsible("Anti-aliasing")
		_build_schema_section(aa_box, aa_schema,
			_render_options.get_aa, _render_options.set_aa)
		_persistent_rows = false
		_add_separator()


## Everything after AO and AA: built-in effect quality, SSIL, SSR, contact
## shadows, multi-bounce, plus the missing-module note.
func _build_extra_sections() -> void:
	_persistent_rows = true
	if _render_options != null:
		var quality_schema: Array = _render_options.get_section_schema("quality")
		if quality_schema.size() > 0:
			var pair: Array = _collapsible_pair("SSAO quality (built-in)")
			var quality_box: VBoxContainer = pair[0]
			_build_schema_section(quality_box, quality_schema,
				_render_options.get_quality, _render_options.set_quality)
			var hint := Label.new()
			hint.text = "Render cost of the built-in SSAO; applies live."
			hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			hint.add_theme_font_size_override("font_size", 11)
			hint.modulate = Color(1.0, 1.0, 1.0, 0.6)
			quality_box.add_child(hint)
			var sep: HSeparator = _add_separator()
			_ssao_section = [pair[1], quality_box, sep]
			_update_ssao_section_visibility(_effects.get_mode())

		var ssil_schema: Array = _render_options.get_section_schema("ssil")
		if ssil_schema.size() > 0:
			var ssil_box: VBoxContainer = _collapsible("SSIL")
			_build_schema_section(ssil_box, ssil_schema,
				_render_options.get_ssil, _render_options.set_ssil)
			_add_separator()

		var ssr_schema: Array = _render_options.get_section_schema("ssr")
		if ssr_schema.size() > 0:
			var ssr_box: VBoxContainer = _collapsible("Screen-space reflections")
			_build_schema_section(ssr_box, ssr_schema,
				_render_options.get_ssr, _render_options.set_ssr)
			_add_separator()

		var contact_schema: Array = _render_options.get_section_schema("contact")
		if contact_schema.size() > 0:
			var contact_box: VBoxContainer = _collapsible("Contact shadows (4.8+)")
			_build_schema_section(contact_box, contact_schema,
				_render_options.get_contact, _render_options.set_contact)
			_add_separator()

	if not GRTEffects.multi_bounce_supported():
		_persistent_rows = false
		return
	var render_box: VBoxContainer = _collapsible("Rendering (4.8+)")
	var mb_check := CheckButton.new()
	mb_check.focus_mode = Control.FOCUS_NONE
	mb_check.button_pressed = _effects.is_multi_bounce_enabled()
	mb_check.toggled.connect(func(on: bool) -> void:
		_effects.set_multi_bounce_enabled(on)
	)
	_add_row(render_box, "Multi-bounce AO", mb_check)
	_register_refresher(mb_check, func() -> void:
		mb_check.set_pressed_no_signal(_effects.is_multi_bounce_enabled()))
	var hint := Label.new()
	hint.text = "Project setting; restart required."
	hint.add_theme_font_size_override("font_size", 11)
	hint.modulate = Color(1.0, 1.0, 1.0, 0.6)
	render_box.add_child(hint)
	_persistent_rows = false


func _build_module_note() -> void:
	var missing: Array[String] = []
	for mode: int in [GRTEffects.Mode.XEGTAO, GRTEffects.Mode.CORTAO]:
		if not _effects.available_modes.has(mode):
			missing.append(_effects.get_mode_name(mode))
	if missing.is_empty():
		return
	var note := Label.new()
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
	_sections_parent.add_child(note)
