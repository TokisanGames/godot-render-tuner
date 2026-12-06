class_name GRTGroupProvider
extends GRTPropertyEnum
## A live-Object interface over SEVERAL objects of one class: every VoxelGI's
## data, every reflection probe in the game's world, the camera attributes
## (the game's own plus the fly camera's copy while a session is open). A
## write goes to all of them; reads come from the first. Rows are enumerated
## from ClassDB exactly like GRTPropertyEnum.
##
## Baselines. With `per_object_baseline` (probes, VoxelGI) each object keeps
## the state it had when GRT first saw it, and writing the provider's
## baseline value (a clear, or a value set back) restores every object to its
## OWN starting value, so probes tuned differently by the level designer get
## their own values back. Without it (camera attributes, where the second
## object is a mirror of the first) every object receives the same value.
## Objects seen again keep their first baseline: re-capturing would absorb
## GRT's own overrides into it.

## The class the schema is built against.
var schema_class: String = ""
## See the class description.
var per_object_baseline: bool = true
## The bound objects; the first is the one values are read from.
var targets: Array[Object] = []
## When set, every key except `node_keys` reads and writes the object held in
## this property of each target (a VoxelGI's "data"), so the node itself can
## carry the section's enable toggle ("visible").
var via: String = ""
var node_keys: Array = []
## Mirrors (every target after the first) restore these values instead of the
## first target's baseline: the fly camera's copy keeps depth of field off.
var mirror_restore: Dictionary = {}
## Object instance id -> {key -> value captured when the object was adopted}.
var _own_baselines: Dictionary = {}


func target_class_name() -> String:
	return schema_class


## Re-points the provider at `objects` (nulls and freed objects skipped).
## Returns true when the list changed.
func bind_all(objects: Array) -> bool:
	var live: Array[Object] = []
	for object: Variant in objects:
		if object is Object and is_instance_valid(object) and not live.has(object):
			live.append(object)
	if live == _valid_targets():
		return false
	targets = live
	target = live[0] if not live.is_empty() else null
	var ids: Dictionary = {}
	for object: Object in live:
		ids[object.get_instance_id()] = true
	for id: int in _own_baselines.keys():
		if not ids.has(id):
			_own_baselines.erase(id)
	if defaults.is_empty() and not live.is_empty():
		_capture_defaults(schema_class)
		for key: String in node_keys:
			if key == "visible":
				defaults[key] = true
	return true


func has_target() -> bool:
	return not _valid_targets().is_empty()


## Adopts objects not seen before (their current state becomes their own
## baseline); the provider's baseline is the first object's.
func capture_baseline() -> void:
	for object: Object in _valid_targets():
		var id: int = object.get_instance_id()
		if _own_baselines.has(id):
			continue
		var values: Dictionary = {}
		for entry: Dictionary in schema:
			var holder: Object = _holder(object, entry["key"])
			values[entry["key"]] = holder.get(entry["key"]) if holder != null else null
		_own_baselines[id] = values
	var first: Array[Object] = _valid_targets()
	baseline = _own_baselines.get(first[0].get_instance_id(), {}).duplicate() \
			if not first.is_empty() else {}
	_captured = true


func get_live(key: String) -> Variant:
	var live: Array[Object] = _valid_targets()
	if live.is_empty():
		return null
	var holder: Object = _holder(live[0], key)
	return holder.get(key) if holder != null else null


func set_live(key: String, value: Variant) -> void:
	var restore: bool = baseline.has(key) and value == baseline[key]
	var live: Array[Object] = _valid_targets()
	for i: int in live.size():
		var holder: Object = _holder(live[i], key)
		if holder == null:
			continue
		var write: Variant = value
		if restore and per_object_baseline:
			var own: Dictionary = _own_baselines.get(live[i].get_instance_id(), {})
			write = own.get(key, value)
		elif restore and i > 0 and mirror_restore.has(key):
			write = mirror_restore[key]
		holder.set(key, write)


## The object `key` lives on for `object`: the object itself, or the resource
## in its `via` property.
func _holder(object: Object, key: String) -> Object:
	if via.is_empty() or node_keys.has(key):
		return object
	var inner: Variant = object.get(via)
	return inner if inner is Object else null


func _valid_targets() -> Array[Object]:
	var out: Array[Object] = []
	for object: Object in targets:
		if is_instance_valid(object):
			out.append(object)
	return out


## The camera attributes the game renders with, in the Camera section:
## exposure / auto exposure, and depth of field. The fly camera's copy starts
## with depth of field off (a game's focus rig would blur the free view); the
## DoF switches here turn it on in both, and clearing them turns it off in the
## copy again.
static func for_camera_attributes() -> GRTGroupProvider:
	var provider := GRTGroupProvider.new()
	provider.section = "camera"
	provider.title = "Camera attributes"
	provider.schema_class = "CameraAttributesPractical"
	provider.per_object_baseline = false
	provider.mirror_restore = {"dof_blur_far_enabled": false, "dof_blur_near_enabled": false}
	provider._specs = [
		{
			"section": {"id": "camera"}, "scope": "exposure", "scope_title": "Exposure",
			"keys": ["exposure_multiplier"], "gate_exempt": true,
			"labels": {"exposure_multiplier": "Exposure Multiplier"},
			"overrides": {"exposure_multiplier": {"min": 0.0, "max": 8.0, "step": 0.01}},
		},
		{
			"section": {"id": "camera"}, "scope": "exposure",
			"keys": ["auto_exposure_enabled", "auto_exposure_scale", "auto_exposure_speed",
				"auto_exposure_min_sensitivity", "auto_exposure_max_sensitivity"],
			"gate_key": "auto_exposure_enabled",
			"labels": {"auto_exposure_enabled": "Auto Exposure",
				"auto_exposure_scale": "Scale", "auto_exposure_speed": "Speed",
				"auto_exposure_min_sensitivity": "Min Sensitivity (ISO)",
				"auto_exposure_max_sensitivity": "Max Sensitivity (ISO)"},
			"overrides": {
				"auto_exposure_min_sensitivity": {"min": 0.0, "max": 3200.0, "step": 1.0},
				"auto_exposure_max_sensitivity": {"min": 0.0, "max": 3200.0, "step": 1.0},
			},
		},
		{
			"section": {"id": "camera"}, "scope": "dof", "scope_title": "Depth of field",
			"keys": ["dof_blur_far_enabled", "dof_blur_far_distance",
				"dof_blur_far_transition", "dof_blur_near_enabled",
				"dof_blur_near_distance", "dof_blur_near_transition", "dof_blur_amount"],
			"labels": {"dof_blur_far_enabled": "Far Blur",
				"dof_blur_far_distance": "Far Distance (m)",
				"dof_blur_far_transition": "Far Transition (m)",
				"dof_blur_near_enabled": "Near Blur",
				"dof_blur_near_distance": "Near Distance (m)",
				"dof_blur_near_transition": "Near Transition (m)",
				"dof_blur_amount": "Amount"},
			"overrides": {
				"dof_blur_far_distance": {"min": 0.1, "max": 500.0, "step": 0.1},
				"dof_blur_far_transition": {"min": 0.0, "max": 100.0, "step": 0.1},
				"dof_blur_near_distance": {"min": 0.0, "max": 50.0, "step": 0.05},
				"dof_blur_near_transition": {"min": 0.0, "max": 20.0, "step": 0.05},
				"dof_blur_amount": {"min": 0.0, "max": 1.0, "step": 0.01},
			},
		},
	]
	return provider


## Every VoxelGI in the game's world: its visibility (the section's enable
## toggle) and its data's live values (subdiv and size need a re-bake, so they
## are not here).
static func for_voxel_gi() -> GRTGroupProvider:
	var provider := GRTGroupProvider.new()
	provider.section = "voxel_gi"
	provider.title = "VoxelGI"
	provider.schema_class = "VoxelGIData"
	provider.via = "data"
	provider.node_keys = ["visible"]
	provider._specs = [
		{
			"section": {"id": "voxelgi"}, "class": "VoxelGI",
			"keys": ["visible"], "gate_key": "visible",
			"labels": {"visible": "Enabled"},
		},
		{
			"section": {"id": "voxelgi"},
			"keys": ["energy", "propagation", "dynamic_range", "bias", "normal_bias",
				"use_two_bounces", "interior"],
			"labels": {"use_two_bounces": "Two Bounces"},
		},
	]
	return provider


## Every reflection probe in the game's world. Size, offset and blend
## distance are placement and stay with the level.
static func for_reflection_probes() -> GRTGroupProvider:
	var provider := GRTGroupProvider.new()
	provider.section = "reflection_probe"
	provider.title = "Reflection probes"
	provider.schema_class = "ReflectionProbe"
	provider._specs = [
		{
			"section": {"id": "reflection_probes"},
			"keys": ["visible"], "gate_key": "visible",
			"labels": {"visible": "Enabled"},
		},
		{
			"section": {"id": "reflection_probes"},
			"keys": ["update_mode", "intensity", "max_distance", "enable_shadows",
				"mesh_lod_threshold", "box_projection", "interior", "ambient_mode",
				"ambient_color", "ambient_color_energy"],
			"labels": {"update_mode": "Update Mode", "enable_shadows": "Shadows",
				"mesh_lod_threshold": "Mesh LOD Threshold (px)",
				"ambient_color_energy": "Ambient Energy"},
			"overrides": {"mesh_lod_threshold": {"min": 0.0, "max": 16.0, "step": 0.1}},
		},
	]
	return provider
