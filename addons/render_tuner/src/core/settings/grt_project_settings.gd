class_name GRTProjectSettings
extends GRTSettingsProvider
## Engine interface for restart-required settings exposed through
## ProjectSettings — used sparingly, and only for paths the engine genuinely
## reads once at startup. Every entry is an explicit allowlist row owned by
## this file (path, label, type, the engine version that introduced it,
## routing into its display section); nothing is generated here, because
## ProjectSettings holds hundreds of unrelated keys.
##
## Writes persist via ProjectSettings.save() (project.godot) and need an
## engine restart to take effect, which the panel notes next to the rows.

## {path, label, type, section, scope, effect, minor: engine minor version
## that introduced the setting (0 = any Godot 4.x), restart}.
const ENTRIES: Array[Dictionary] = [
	{"path": "rendering/lights_and_shadows/multi_bounce_occlusion/enabled",
		"label": "Multi-bounce AO", "type": "bool",
		"section": "ao", "scope": "ssao", "effect": "ssao", "minor": 8},
]


func _init() -> void:
	section = "project"
	title = "ProjectSettings"
	schema = []
	for entry: Dictionary in ENTRIES:
		if not _supported(entry):
			continue
		schema.append({
			"key": entry["path"],
			"label": entry["label"],
			"type": entry["type"],
			"min": float(entry.get("min", 0.0)),
			"max": float(entry.get("max", 1.0)),
			"step": float(entry.get("step", 1.0)),
			"restart": true,
		})


## Version gate: an entry only exists on engines that have the setting.
func _supported(entry: Dictionary) -> bool:
	var minor: int = int(entry.get("minor", 0))
	if minor == 0:
		return true
	var version: Dictionary = Engine.get_version_info()
	return version["major"] > 4 \
			or (version["major"] == 4 and int(version["minor"]) >= minor)


func has_target() -> bool:
	return true


## The saved project.godot value, or the engine default.
func get_live(key: String) -> Variant:
	if not has_key(key):
		return null
	return ProjectSettings.get_setting(key, _engine_default(key))


func set_live(key: String, value: Variant) -> void:
	if not has_key(key):
		return
	ProjectSettings.set_setting(key, value)
	# Persist into project.godot so the change survives without the tuner.
	ProjectSettings.save()


## The value the engine ships with, for paths the project has not set. It is
## both the default (what a reset restores) and the baseline fallback.
func _engine_default(key: String) -> Variant:
	match key:
		"rendering/lights_and_shadows/multi_bounce_occlusion/enabled":
			return false
	return null


func get_default(key: String) -> Variant:
	return _engine_default(key) if has_key(key) else null


## Routes the entries into their display sections.
func section_contributions() -> Array:
	var by_section: Dictionary = {}
	for entry: Dictionary in schema:
		var spec: Dictionary = {}
		for candidate: Dictionary in ENTRIES:
			if candidate["path"] == entry["key"]:
				spec = candidate
				break
		var section_id: String = spec.get("section", "project")
		if not by_section.has(section_id):
			by_section[section_id] = []
		var row: Dictionary = build_row(entry, spec)
		row["note"] = "restart"
		by_section[section_id].append(row)
	var out: Array = []
	for section_id: String in by_section:
		out.append({"section": {"id": section_id}, "rows": by_section[section_id]})
	return out
