class_name GRTFlyCamera
extends Camera3D
## Free-fly camera: WASD + Space/Ctrl to move, mouse look while the mouse is
## captured, mouse wheel adjusts FOV, Shift sprints. Movement keys are polled
## directly with physical keycodes — the addon registers no InputMap entries,
## so the host project's bindings are never used or overridden. (Reset and
## mouse-release hotkeys live in GRTConfig.)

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
const KEYS_UP: Array[Key] = [KEY_SPACE, KEY_E]
const KEYS_DOWN: Array[Key] = [KEY_CTRL, KEY_Q]
const KEY_FAST := KEY_SHIFT

var _yaw: float = 0.0
var _pitch: float = 0.0
var _velocity := Vector3.ZERO
var _home_transform := Transform3D()
var _home_fov: float = 75.0
var _has_home: bool = false


func _ready() -> void:
	# YXZ so rotation = (pitch, yaw, 0) behaves like a proper FPS rig.
	rotation_order = EulerOrder.EULER_ORDER_YXZ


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


## True once the user has flown or changed FOV since the last save_home_pose().
## GRTConfig uses this to stop copying a late-arriving game camera once the
## user has taken control.
func has_moved_from_home() -> bool:
	if not _has_home:
		return false
	return not global_transform.is_equal_approx(_home_transform) \
			or not is_equal_approx(fov, _home_fov)


func adjust_fov(value: float) -> void:
	fov = clampf(value, min_fov, max_fov)
	fov_changed.emit(fov)


## Handles mouse look and wheel FOV. Returns true when the event was used, so
## GRTConfig's root input catcher can consume it before the game's UI (which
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
