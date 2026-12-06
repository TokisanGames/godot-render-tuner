class_name GRTModuleEffectProvider
extends GRTSettingsProvider
## Engine interface for one discovered module effect (XeGTAO, CORTAO, ...).
## Reads and writes route through the module's own contract — get()/get_schema()
## for reads, apply_setting() for writes (which clamps and rebuilds pipelines
## as needed) — so the module stays the authority over its own settings.
##
## The module's rows are contributed to its family's display section (Ambient
## Occlusion for the ao family) tagged with the module's effect id and scope,
## so the section's selector shows them only while the module is selected.
## One provider per installed module stays registered even while its effect
## is not selected, so tuning survives switching between effects and is
## persisted for the inactive ones too. The module instance itself is the
## live target: its baseline is the state it is constructed with, which is
## also what a reset restores.

var module: CompositorEffect
## The family member this module belongs to (also its scope id and section
## routing within family sections).
var effect_id: String = ""
var effect_title: String = ""
var family: String = ""
## The family section's display name (the module's get_section()).
var family_name: String = ""


func _init(instance: CompositorEffect, member_family: String, member_id: String,
		member_title: String, section_name: String = "") -> void:
	module = instance
	family = member_family
	family_name = section_name
	effect_id = member_id
	effect_title = member_title
	section = member_id
	title = member_title
	schema = instance.get_schema() if instance.has_method("get_schema") else []
	# The module's constructed state is its baseline AND its default; capture
	# it now — module interfaces register after the facade's target rebind, so
	# nothing else would.
	capture_baseline()


func has_target() -> bool:
	return module != null and is_instance_valid(module)


func get_live(key: String) -> Variant:
	if not has_target():
		return null
	return module.get(key)


## A module's constructed state is both its baseline and its default.
func get_default(key: String) -> Variant:
	return get_baseline(key)


func set_live(key: String, value: Variant) -> void:
	if has_target() and module.has_method("apply_setting"):
		module.apply_setting(key, value)


## Routes the module's rows into its family's display section, scoped and
## owned by this module's effect id. Module-authored labels are kept as-is;
## the id-prefix filter only strips keys a module may have prefixed itself.
func section_contributions() -> Array:
	var rows: Array = []
	for entry: Dictionary in schema:
		var row: Dictionary = build_row(entry, {
			"scope": effect_id, "effect": effect_id,
			"gate_key": "",
		})
		if not effect_id.is_empty() and entry["key"].begins_with(effect_id + "_"):
			row["label"] = GRTSchemaBuilder.derive_label(entry["key"], [effect_id + "_"], {})
		rows.append(row)
	return [{
		"section": {"id": family, "name": family_name, "family": family},
		"scope": effect_id, "rows": rows,
	}]
