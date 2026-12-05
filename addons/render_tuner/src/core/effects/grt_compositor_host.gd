class_name GRTCompositorHost
extends RefCounted
## Keeps GRT's compositor effects attached to the camera that renders the
## view. The effects model decides WHICH effects are active (attach/detach);
## this host decides WHERE they live: on the current camera's Compositor, and
## nowhere else. When Core re-points the rendering camera (scene change, a
## session's fly camera taking over or handing back, a freed camera), every
## attached effect moves from the old camera's Compositor to the new one, so
## a switched-away camera never keeps a stale GRT effect.
##
## A camera without a Compositor gets one; GRT removes it again once its last
## effect leaves, so a host camera ends up exactly as GRT found it. A
## Compositor the host already had is only ever edited (effects appended and
## removed), never replaced.

var _camera: Camera3D
## Active effects, in attach order (the order they run in the Compositor).
var _effects: Array[CompositorEffect] = []
## Camera instance id -> the Compositor GRT created for it.
var _created: Dictionary = {}


## The camera hosting the effects, or null (none yet, or freed).
func get_camera() -> Camera3D:
	return _camera if is_instance_valid(_camera) else null


## Moves every attached effect to `camera`. Returns true when the camera
## changed (a freed previous camera counts as changed).
func set_camera(camera: Camera3D) -> bool:
	var target: Camera3D = camera if is_instance_valid(camera) else null
	var previous: Camera3D = get_camera()
	if target == previous and (previous != null or _camera == null):
		return false
	if previous != null:
		for effect: CompositorEffect in _effects:
			_remove_from(previous, effect)
	_camera = target
	if target != null:
		for effect: CompositorEffect in _effects:
			_add_to(target, effect)
	return true


func attach(effect: CompositorEffect) -> void:
	if effect == null or _effects.has(effect):
		return
	_effects.append(effect)
	var camera: Camera3D = get_camera()
	if camera != null:
		_add_to(camera, effect)


func detach(effect: CompositorEffect) -> void:
	if effect == null or not _effects.has(effect):
		return
	_effects.erase(effect)
	var camera: Camera3D = get_camera()
	if camera != null:
		_remove_from(camera, effect)


func is_attached(effect: CompositorEffect) -> bool:
	return _effects.has(effect)


func _add_to(camera: Camera3D, effect: CompositorEffect) -> void:
	if camera.compositor == null:
		var compositor := Compositor.new()
		camera.compositor = compositor
		_created[camera.get_instance_id()] = compositor
	# Engine array properties return copies; mutate then assign back.
	var effects: Array[CompositorEffect] = camera.compositor.compositor_effects
	if not effects.has(effect):
		effects.append(effect)
		camera.compositor.compositor_effects = effects


func _remove_from(camera: Camera3D, effect: CompositorEffect) -> void:
	if camera.compositor == null:
		return
	var effects: Array[CompositorEffect] = camera.compositor.compositor_effects
	var index: int = effects.find(effect)
	if index < 0:
		return
	effects.remove_at(index)
	camera.compositor.compositor_effects = effects
	var id: int = camera.get_instance_id()
	if effects.is_empty() and _created.get(id) == camera.compositor:
		camera.compositor = null
		_created.erase(id)
