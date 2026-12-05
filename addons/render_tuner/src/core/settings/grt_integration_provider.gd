class_name GRTIntegrationProvider
extends GRTSettingsProvider
## Settings of a third-party plugin's node (Sky3D, a weather system, ...),
## built from a plain-data spec so a plugin can register with GRT without
## depending on any GRT class. GRT ships specs for plugins it knows (see
## core/integrations/); any other plugin can pass its own to
## `GRT.register_integration(spec)`.
##
## Spec keys:
##   id: String            — settings source id (the ini sub-section)
##   title: String         — display title
##   class: String         — the node's class: a global script class name
##                           ("Sky3D") or a native class
##   contributions: Array  — rows routed into display sections by topic, each
##                           {"section": {"id", "name"?, "priority"?},
##                            "keys": [...], "labels"?: {key: label},
##                            "overrides"?: {key: {min, max, step}},
##                            "scope"?, "gate_key"?, "gate_exempt"?}
##   no_persist: Array     — keys tunable live but never saved (e.g. the
##                           time of day a cycle keeps moving)
##   supersedes: Dictionary — source -> [keys]: built-in rows this plugin
##                           drives while bound (hidden, neither saved nor
##                           restored, so GRT never fights the plugin)
##   retarget_signals: Array — signals of the node after which GRT re-resolves
##                           its targets (e.g. the plugin swapping its
##                           Environment resource)
##
## The provider binds to one instance of `class` (the autoload picks it from
## the event-fed node index, preferring one inside the current level). With no
## instance bound its rows are hidden and its sections unavailable.

## Emitted when one of the spec's retarget signals fires on the bound node.
signal retarget_requested

var class_name_str: String = ""
## source -> Array of keys this integration drives while bound.
var supersedes: Dictionary = {}
var target: Node
var _script: Script
var _retarget_signals: Array = []
var _contributions: Array = []


## Builds a provider from `spec`, or null when the spec is malformed or the
## class is not part of this project (the plugin is not installed).
static func from_spec(spec: Dictionary) -> GRTIntegrationProvider:
	var id: String = spec.get("id", "")
	var cls: String = spec.get("class", "")
	if id.is_empty() or cls.is_empty():
		push_warning("GRT: integration spec needs an id and a class")
		return null
	var script: Script = null
	if not ClassDB.class_exists(cls):
		script = GRTNodeIndex.script_of(cls)
		if script == null:
			return null
	var provider := GRTIntegrationProvider.new()
	provider.section = id
	provider.title = spec.get("title", id.capitalize())
	provider.class_name_str = cls
	provider.supersedes = spec.get("supersedes", {})
	provider._script = script
	provider._retarget_signals = spec.get("retarget_signals", [])
	provider._build(spec)
	return provider


func _build(spec: Dictionary) -> void:
	var no_persist: Array = spec.get("no_persist", [])
	for contribution_spec: Dictionary in spec.get("contributions", []):
		var labels: Dictionary = contribution_spec.get("labels", {})
		var overrides: Dictionary = contribution_spec.get("overrides", {})
		var rows: Array = []
		for key: String in contribution_spec.get("keys", []):
			var label: String = labels.get(key, GRTSchemaBuilder.humanize(key))
			var entry: Dictionary = GRTSchemaBuilder.entry_from_info(
					_property_info(key), label, overrides.get(key, {}))
			if entry.is_empty():
				continue
			if no_persist.has(key):
				entry["persist"] = false
			if not has_key(key):
				schema.append(entry)
				defaults[key] = _default_of(key)
			rows.append(build_row(entry, contribution_spec))
		_contributions.append({
			"section": contribution_spec.get("section", {}),
			"scope": contribution_spec.get("scope", ""),
			"scope_title": contribution_spec.get("scope_title", ""),
			"rows": rows,
		})


func _property_info(key: String) -> Dictionary:
	if _script != null:
		var info: Dictionary = GRTSchemaBuilder.find_script_property(_script, key)
		if not info.is_empty():
			return info
		return GRTSchemaBuilder.find_property(_script.get_instance_base_type(), key)
	return GRTSchemaBuilder.find_property(class_name_str, key)


func _default_of(key: String) -> Variant:
	if _script != null:
		var value: Variant = _script.get_property_default_value(key)
		if value != null:
			return value
		return ClassDB.class_get_property_default_value(
				_script.get_instance_base_type(), key)
	return ClassDB.class_get_property_default_value(class_name_str, key)


func section_contributions() -> Array:
	return _contributions


## Points the provider at `node` (null unbinds). Returns true when the bound
## node changed; the facade then captures a baseline and replays overrides.
func bind(node: Node) -> bool:
	var current: Node = target if is_instance_valid(target) else null
	if node == current:
		return false
	if current != null:
		for signal_name: String in _retarget_signals:
			if current.has_signal(signal_name) \
					and current.is_connected(signal_name, _on_retarget_signal):
				current.disconnect(signal_name, _on_retarget_signal)
	target = node
	if node != null:
		for signal_name: String in _retarget_signals:
			if node.has_signal(signal_name):
				node.connect(signal_name, _on_retarget_signal)
	return true


func _on_retarget_signal(_a: Variant = null, _b: Variant = null,
		_c: Variant = null) -> void:
	retarget_requested.emit()


func has_target() -> bool:
	return is_instance_valid(target) and target.is_inside_tree()


func get_live(key: String) -> Variant:
	return target.get(key) if has_target() else null


func set_live(key: String, value: Variant) -> void:
	if has_target():
		target.set(key, value)


## True while bound and driving `key` of built-in source `source`.
func supersedes_key(source: String, key: String) -> bool:
	return has_target() and supersedes.get(source, []).has(key)
