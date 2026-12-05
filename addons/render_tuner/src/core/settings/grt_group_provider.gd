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
			values[entry["key"]] = object.get(entry["key"])
		_own_baselines[id] = values
	var first: Array[Object] = _valid_targets()
	baseline = _own_baselines.get(first[0].get_instance_id(), {}).duplicate() \
			if not first.is_empty() else {}
	_captured = true


func get_live(key: String) -> Variant:
	var live: Array[Object] = _valid_targets()
	return live[0].get(key) if not live.is_empty() else null


func set_live(key: String, value: Variant) -> void:
	var restore: bool = per_object_baseline and baseline.has(key) \
			and value == baseline[key]
	for object: Object in _valid_targets():
		var own: Dictionary = _own_baselines.get(object.get_instance_id(), {})
		object.set(key, own[key] if restore and own.has(key) else value)


func _valid_targets() -> Array[Object]:
	var out: Array[Object] = []
	for object: Object in targets:
		if is_instance_valid(object):
			out.append(object)
	return out


## Exposure and auto exposure on the camera attributes the game renders with.
## Depth of field is left out: its focus distances belong to the game's camera
## rig, and the session's fly camera never shows it.
static func for_camera_attributes() -> GRTGroupProvider:
	var provider := GRTGroupProvider.new()
	provider.section = "camera"
	provider.title = "Camera attributes"
	provider.schema_class = "CameraAttributesPractical"
	provider.per_object_baseline = false
	provider._specs = [
		{
			"section": {"id": "exposure"},
			"keys": ["exposure_multiplier"], "gate_exempt": true,
			"labels": {"exposure_multiplier": "Exposure Multiplier"},
			"overrides": {"exposure_multiplier": {"min": 0.0, "max": 8.0, "step": 0.01}},
		},
		{
			"section": {"id": "exposure"},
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
	]
	return provider


## The live VoxelGIData values of every VoxelGI in the game's world (the
## node's own subdiv and size need a re-bake, so they are not here).
static func for_voxel_gi() -> GRTGroupProvider:
	var provider := GRTGroupProvider.new()
	provider.section = "voxel_gi"
	provider.title = "VoxelGI"
	provider.schema_class = "VoxelGIData"
	provider._specs = [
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
