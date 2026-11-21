class_name GRTFlyCamera
extends Camera3D
## Free-fly camera: WASD + Space/Ctrl to move, mouse look while the mouse is
## captured, mouse wheel adjusts FOV, Shift sprints. Movement keys are polled
## directly with physical keycodes — the addon registers no InputMap entries,
## so the host project's bindings are never used or overridden. (Reset and
## mouse-release hotkeys live in the tuner session.)

signal fov_changed(fov: float)

@export var base_speed: float = 7.0
@export var fast_multiplier: float = 4.0
@export var mouse_sensitivity: float = 0.0025
@export var wheel_fov_step: float = 5.0
@export var min_fov: float = 30.0
@export var max_fov: float = 110.0

const DEFAULT_FOV := 75.0

const KEY_FORWARD := KEY_W
const KEY_BACK := KEY_S
const KEY_LEFT := KEY_A
const KEY_RIGHT := KEY_D
const KEYS_UP: Array[Key] = [KEY_E]
const KEYS_DOWN: Array[Key] = [KEY_Q]
const KEY_FAST := KEY_SHIFT

var _yaw: float = 0.0
var _pitch: float = 0.0
var _velocity := Vector3.ZERO
var _home_transform := Transform3D()
var _home_fov: float = 75.0
var _has_home: bool = false
## The camera attributes the inherited copy was made from, so a host that
## swaps its WorldEnvironment (and its attributes) gets re-synced.
var _attrs_source: CameraAttributes


func _ready() -> void:
	# YXZ so rotation = (pitch, yaw, 0) behaves like a proper FPS rig.
	rotation_order = EulerOrder.EULER_ORDER_YXZ


## Spawns a session camera next to the source camera's viewport. The scene's
## active camera is only read for a starting pose, never reparented or
## reconfigured: that keeps cameras with custom scripts out of GRT's type
## assumptions. A SubViewport-hosted game renders through its own viewport, so
## the fly camera (and any compositor effect on it) must live there to be
## visible. `fallback_parent` hosts the camera when the scene has none.
static func spawn(from: Camera3D, fallback_parent: Node) -> GRTFlyCamera:
	var parent: Node = fallback_parent
	if from != null and is_instance_valid(from) and from.get_viewport() != null:
		parent = from.get_viewport()
	if parent == null:
		return null
	var fly := GRTFlyCamera.new()
	fly.name = "GRTFlyCamera"
	parent.add_child(fly, true)
	if from != null and is_instance_valid(from):
		fly.copy_pose_from(from)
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


## Copies a usable starting pose from the host camera. A cutscene/telephoto
## FOV is unusable for flying; the fly camera keeps its default unless the
## source FOV is already in range.
func copy_pose_from(from: Camera3D) -> void:
	global_transform = from.global_transform
	if from.fov >= min_fov and from.fov <= max_fov:
		fov = from.fov
	sync_orientation()
	save_home_pose()


## The fly camera must never show the host's depth of field. A camera without
## its own attributes inherits the World3D's camera_attributes (set by
## WorldEnvironment), and a host camera rig that drives DOF at runtime (an
## autofocus rig racks focus through that shared resource) would blur the
## tuner's view. Give the camera a copy of the host attributes with both DOF
## directions forced off, keeping exposure/auto-exposure. Re-synced when the
## host swaps its WorldEnvironment. Returns true when anything changed.
func sync_inherited_attributes(level_root: Node) -> bool:
	var source: CameraAttributes = _find_world_attributes(level_root)
	if source == _attrs_source and (source == null) == (attributes == null):
		return false
	_attrs_source = source
	if source == null:
		attributes = null
		return true
	var copy: CameraAttributes = source.duplicate()
	copy.set("dof_blur_far_enabled", false)
	copy.set("dof_blur_near_enabled", false)
	attributes = copy
	return true


## The attributes a camera without its own would inherit: the first
## WorldEnvironment's, scanning the level root first, then the whole viewport.
func _find_world_attributes(level_root: Node) -> CameraAttributes:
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


## Re-sync the internal yaw/pitch with the node's current rotation (call after
## look_at() or any external reorientation).
func sync_orientation() -> void:
	_yaw = rotation.y
	_pitch = rotation.x


func save_home_pose() -> void:
	_home_transform = global_transform
	_home_fov = fov
	_has_home = true


func reset_pose() -> void:
	if not _has_home:
		return
	global_transform = _home_transform
	_velocity = Vector3.ZERO
	_yaw = rotation.y
	_pitch = rotation.x
	adjust_fov(_home_fov)


func adjust_fov(value: float) -> void:
	fov = clampf(value, min_fov, max_fov)
	fov_changed.emit(fov)


## Handles mouse look and wheel FOV. Returns true when the event was used, so
## The tuner session's root input shim can consume it before the game's UI (which
## otherwise takes the wheel) sees it. Also called from _unhandled_input for
## a standalone fly camera.
func handle_look_input(event: InputEvent) -> bool:
	if event is InputEventMouseMotion:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			return false
		_yaw -= event.relative.x * mouse_sensitivity
		_pitch = clampf(
			_pitch - event.relative.y * mouse_sensitivity,
			deg_to_rad(-89.0),
			deg_to_rad(89.0)
		)
		rotation = Vector3(_pitch, _yaw, 0.0)
		return true
	if event is InputEventMouseButton and event.pressed \
			and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				adjust_fov(fov - wheel_fov_step)
				return true
			MOUSE_BUTTON_WHEEL_DOWN:
				adjust_fov(fov + wheel_fov_step)
				return true
	return false


func _unhandled_input(event: InputEvent) -> void:
	handle_look_input(event)


func _physics_process(delta: float) -> void:
	var move := Vector2(
		_key_held(KEY_RIGHT) - _key_held(KEY_LEFT),
		_key_held(KEY_BACK) - _key_held(KEY_FORWARD))
	var dir: Vector3 = global_basis * Vector3(move.x, 0.0, move.y)
	if _any_held(KEYS_UP):
		dir += Vector3.UP
	if _any_held(KEYS_DOWN):
		dir += Vector3.DOWN
	if dir.length_squared() > 1.0:
		dir = dir.normalized()
	var speed: float = base_speed
	if Input.is_physical_key_pressed(KEY_FAST):
		speed *= fast_multiplier
	_velocity = _velocity.lerp(dir * speed, 1.0 - exp(-9.0 * delta))
	global_position += _velocity * delta


func _key_held(key: Key) -> float:
	return 1.0 if Input.is_physical_key_pressed(key) else 0.0


func _any_held(keys: Array[Key]) -> bool:
	for key: Key in keys:
		if Input.is_physical_key_pressed(key):
			return true
	return false
