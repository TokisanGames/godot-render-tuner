class_name GRTInputShim
extends Node
## Root-level input shim for the tuner session. The tuner's UI lives in a root
## CanvasLayer so it draws above a game that renders through a SubViewport;
## this node rides alongside it because a node inside that SubViewport does
## not see events the root UI already consumed.
##
## The autoload keeps this layer as the second-to-last root child (right before
## the autoload itself), and _input propagates in
## reverse tree order, so this node's _input runs before the game's own
## _input handlers — a host UI commonly consumes the wheel (for map zoom, for
## example) and would otherwise starve both FOV and the panel.
##
## It only consumes what the tuner actually uses: mouse look/wheel while the
## mouse is captured, the wheel over the tuner UI while the mouse is released
## (routed to sliders and the panel's scroll view — the game's _input handlers
## would otherwise eat the event before the GUI stage could), the tuner's
## raw-key hotkeys, and key presses while a hotkey rebind is being captured.
## Everything else — including mouse buttons and wheel over the game view —
## passes through untouched.

var tuner: GRTTuner
var camera: GRTFlyCamera
var ui_layer: CanvasLayer

## Wheel scroll distance, matching Godot's default for a control.
const WHEEL_STEP: float = 64.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		if tuner != null and tuner.hotkey_capture:
			# Rebinding the overlay hotkey: the next key is the new binding.
			tuner.capture_hotkey_key(event)
			get_viewport().set_input_as_handled()
			return
		if tuner != null and tuner.handle_key(event):
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseButton and event.pressed \
			and (event.button_index == MOUSE_BUTTON_WHEEL_UP
				or event.button_index == MOUSE_BUTTON_WHEEL_DOWN):
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			# Flying: the wheel is FOV. Consumed here so the game's UI (which
			# may also use it, e.g. minimap zoom) never sees it.
			if camera != null and is_instance_valid(camera) \
					and camera.handle_look_input(event):
				get_viewport().set_input_as_handled()
			return
		# Released (panel interaction): over the tuner UI the wheel belongs to
		# GRT; over the game view it passes through untouched.
		if _route_wheel(event):
			get_viewport().set_input_as_handled()
		return
	if camera == null or not is_instance_valid(camera):
		return
	if camera.handle_look_input(event):
		get_viewport().set_input_as_handled()


## Routes a released-state wheel event into the tuner UI. Returns false when
## the pointer is not over a tuner control (the game gets the event).
func _route_wheel(event: InputEventMouseButton) -> bool:
	return _route_node_wheel(_tuner_control_at(event.position), event)


## Topmost tuner control under a viewport position. Hit-tested against the
## tuner's own controls: hover tracking can be stale, and a hit-test against
## the whole viewport could resolve to a game control stacked below the panel.
func _tuner_control_at(pos: Vector2) -> Control:
	if ui_layer == null:
		return null
	var best: Control = null
	for node: Node in ui_layer.find_children("*", "Control", true, false):
		var c: Control = node as Control
		if c == null or not c.is_visible_in_tree() \
				or c.mouse_filter == Control.MOUSE_FILTER_IGNORE:
			continue
		if c.get_global_rect().has_point(pos):
			best = c
	return best


## Routes a wheel event as if the pointer were over `target`: wheel over a
## slider adjusts it, otherwise the nearest scroll view scrolls.
func _route_node_wheel(target: Control, event: InputEventMouseButton) -> bool:
	if target == null or not is_instance_valid(target) \
			or not ui_layer.is_ancestor_of(target):
		return false
	var up: bool = event.button_index == MOUSE_BUTTON_WHEEL_UP
	var node: Node = target
	var slider: Slider = null
	var scroll: ScrollContainer = null
	while node != null and node != ui_layer:
		if slider == null and node is Slider:
			slider = node
		if scroll == null and node is ScrollContainer:
			scroll = node
		node = node.get_parent()
	if slider != null:
		# Wheel up increases a slider, like dragging its handle up.
		var step: float = slider.step
		if step <= 0.0:
			step = (slider.max_value - slider.min_value) / 50.0
		slider.value += step * event.factor * (1.0 if up else -1.0)
		return true
	if scroll != null:
		var bar: VScrollBar = scroll.get_v_scroll_bar()
		bar.value += maxf(bar.step, WHEEL_STEP) * event.factor * (-1.0 if up else 1.0)
	return true
