class_name GRTRenderingServerSettings
extends GRTSettingsProvider
## Engine interface for global render-cost settings applied through live
## RenderingServer calls that have no object property: the SSAO and SSIL
## quality sets (environment_set_ssao_quality / environment_set_ssil_quality).
## Rows route into the Ambient Occlusion (ssao scope) and Global Illumination
## (ssil scope) sections alongside the environment rows for the same features.
##
## STARTUP VALUES — why ProjectSettings paths live in this file: the
## RenderingServer has setters but NO getters for these knobs, so the state
## cannot be read back. The initial values are therefore seeded ONCE from the
## exact ProjectSettings paths the engine itself reads at startup for the same
## settings. They are not editable project settings — grt_project_settings
## owns user-facing restart-required settings — this is this interface's own
## startup contract, kept here because it describes how these RS calls begin.
##
## Shadow-atlas quality would live here too; it is still a later addition.

var _state: Dictionary = {}


func _init() -> void:
	section = "rendering"
	title = "RenderingServer"
	_state = _seed_state()
	schema = _key_entries()


## This interface's keys with their row facts. The RenderingServer calls are
## not ClassDB-enumerable, so the list is explicit — hardcoded here, in the
## only file that should know these parameter names. Labels are derived from
## the keys with the scope's filter stripped, so they read as plain names.
func _key_entries() -> Array:
	var quality: Dictionary = {"type": "enum",
		"options": _QUALITY_OPTIONS, "values": _QUALITY_VALUES}
	var out: Array = []
	for spec: Dictionary in [
		{"key": "ssao_quality", "entry": quality},
		{"key": "ssao_half_size", "entry": {"type": "bool"}},
		{"key": "ssao_blur_passes", "entry": {"type": "int", "min": 0.0, "max": 6.0, "step": 1.0}},
		{"key": "ssao_adaptive_target", "entry": {"type": "float", "min": 0.0, "max": 1.0, "step": 0.01}},
		{"key": "ssao_fadeout_from", "entry": {"type": "float", "min": 0.0, "max": 500.0, "step": 1.0}},
		{"key": "ssao_fadeout_to", "entry": {"type": "float", "min": 0.0, "max": 1000.0, "step": 1.0}},
		{"key": "ssil_quality", "entry": quality},
		{"key": "ssil_half_size", "entry": {"type": "bool"}},
		{"key": "ssil_blur_passes", "entry": {"type": "int", "min": 0.0, "max": 6.0, "step": 1.0}},
		{"key": "ssil_adaptive_target", "entry": {"type": "float", "min": 0.0, "max": 1.0, "step": 0.01}},
		{"key": "ssil_fadeout_from", "entry": {"type": "float", "min": 0.0, "max": 500.0, "step": 1.0}},
		{"key": "ssil_fadeout_to", "entry": {"type": "float", "min": 0.0, "max": 1000.0, "step": 1.0}},
	]:
		var entry: Dictionary = spec["entry"].duplicate()
		entry["key"] = spec["key"]
		# No getter: the seeded project value may not be what the game set.
		entry["unreadable"] = true
		var filters: Array = ["ssao_"] if spec["key"].begins_with("ssao_") else ["ssil_"]
		entry["label"] = GRTSchemaBuilder.derive_label(spec["key"], filters, _LABEL_OVERRIDES)
		out.append(entry)
	return out


## Label overrides where the derived wording would drift from the meaning.
const _LABEL_OVERRIDES: Dictionary = {
	"ssao_fadeout_from": "Fade Start (m)", "ssao_fadeout_to": "Fade End (m)",
	"ssil_fadeout_from": "Fade Start (m)", "ssil_fadeout_to": "Fade End (m)",
}

const _QUALITY_OPTIONS: Array[String] = ["Very Low", "Low", "Medium", "High", "Ultra"]
const _QUALITY_VALUES: Array[int] = [0, 1, 2, 3, 4]

## Startup values for the quality calls — see the class comment for why these
## ProjectSettings paths are read here and nowhere else.
const _SEED_SETTINGS: Dictionary = {
	"ssao_quality": "rendering/environment/ssao/quality",
	"ssao_half_size": "rendering/environment/ssao/half_size",
	"ssao_blur_passes": "rendering/environment/ssao/blur_passes",
	"ssao_adaptive_target": "rendering/environment/ssao/adaptive_target",
	"ssao_fadeout_from": "rendering/environment/ssao/fadeout_from",
	"ssao_fadeout_to": "rendering/environment/ssao/fadeout_to",
	"ssil_quality": "rendering/environment/ssil/quality",
	"ssil_half_size": "rendering/environment/ssil/half_size",
	"ssil_blur_passes": "rendering/environment/ssil/blur_passes",
	"ssil_adaptive_target": "rendering/environment/ssil/adaptive_target",
	"ssil_fadeout_from": "rendering/environment/ssil/fadeout_from",
	"ssil_fadeout_to": "rendering/environment/ssil/fadeout_to",
}


## Routes the keys into the display sections: ssao_* feeds Ambient Occlusion
## (the ssao scope), ssil_* feeds Global Illumination (the ssil scope).
func section_contributions() -> Array:
	var ao_rows: Array = []
	var gi_rows: Array = []
	for entry: Dictionary in schema:
		var ssao: bool = entry["key"].begins_with("ssao_")
		var row: Dictionary = build_row(entry, {
			"scope": "ssao" if ssao else "ssil",
			"effect": "ssao" if ssao else "ssil",
		})
		if ssao:
			ao_rows.append(row)
		else:
			gi_rows.append(row)
	return [
		{"section": {"id": "ao"}, "scope": "ssao", "rows": ao_rows},
		{"section": {"id": "gi"}, "scope": "ssil", "rows": gi_rows},
	]


## No object to bind: the calls are global. The base capture_baseline() reads
## the seeded state through get_live(), which is exactly the engine defaults —
## so get_default() falls back to the baseline and both agree.


func has_target() -> bool:
	return true


func get_live(key: String) -> Variant:
	return _state.get(key)


func set_live(key: String, value: Variant) -> void:
	if not _state.has(key):
		return
	_state[key] = value
	RenderingServer.environment_set_ssao_quality(
		int(_state["ssao_quality"]), bool(_state["ssao_half_size"]),
		float(_state["ssao_adaptive_target"]), int(_state["ssao_blur_passes"]),
		float(_state["ssao_fadeout_from"]), float(_state["ssao_fadeout_to"]))
	RenderingServer.environment_set_ssil_quality(
		int(_state["ssil_quality"]), bool(_state["ssil_half_size"]),
		float(_state["ssil_adaptive_target"]), int(_state["ssil_blur_passes"]),
		float(_state["ssil_fadeout_from"]), float(_state["ssil_fadeout_to"]))


## Reads the engine's configured values once (they have no runtime getter).
func _seed_state() -> Dictionary:
	var out: Dictionary = {}
	for key: String in _SEED_SETTINGS:
		out[key] = ProjectSettings.get_setting(_SEED_SETTINGS[key])
	return out
