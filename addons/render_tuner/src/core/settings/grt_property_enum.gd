class_name GRTPropertyEnum
extends GRTSettingsProvider
## The generic live-Object engine interface — registered for the Environment
## resource, the game's Viewport and the sun (a DirectionalLight3D). Each
## bound class declares which display sections it feeds: properties are
## enumerated from ClassDB through per-section filter prefixes (so a property
## the running engine does not have simply does not appear — Godot 4.3 shows
## no AgX or contact shadows; 4.7 adds SMAA — automatically), with the filter
## also stripping the prefix from derived labels. Sections that cannot be
## filtered use explicit key lists. Everything hardcoded lives here, in the
## interface that owns it.

## Where values go: `target.get(key)` / `target.set(key)`.
var target: Object

## Contribution specs set by the factory functions; rows are built lazily on
## first section_contributions() (ClassDB is ready any time, but building in
## the factory would also work — lazy keeps construction cheap).
var _specs: Array = []
var _built: Array = []


## Re-points the provider at a live object. Returns true when the target
## changed (the facade then captures a fresh baseline and replays overrides).
## The first bind also captures the engine defaults from a fresh instance of
## the target's class, so every row has a real default to reset to.
func bind(object: Object) -> bool:
	var changed: bool = object != (target if is_instance_valid(target) else null)
	target = object
	if changed and object != null and is_instance_valid(object) and defaults.is_empty():
		_capture_defaults(object.get_class())
	return changed


## Reads the engine defaults for every schema key off a fresh instance of
## `class_name` (the bind target's class, e.g. "Environment" or the host's
## concrete light class).
func _capture_defaults(class_name_str: String) -> void:
	if not ClassDB.class_exists(class_name_str) or not ClassDB.can_instantiate(class_name_str):
		return
	var instance: Object = ClassDB.instantiate(class_name_str)
	if instance == null:
		return
	for entry: Dictionary in schema:
		defaults[entry["key"]] = instance.get(entry["key"])
	if instance is Node:
		instance.free()  # Resources are RefCounted and die with the reference


func has_target() -> bool:
	return target != null and is_instance_valid(target)


func get_live(key: String) -> Variant:
	if not has_target():
		return null
	return target.get(key)


func set_live(key: String, value: Variant) -> void:
	if has_target():
		target.set(key, value)


## The ClassDB class the schema is built against (the bind target may arrive
## later, and schemas are version-gated per class, not per instance).
func target_class_name() -> String:
	match section:
		"environment":
			return "Environment"
		"viewport":
			return "Viewport"
		"light":
			# directional_shadow_* only exist on the directional class.
			return "DirectionalLight3D"
	return ""


func section_contributions() -> Array:
	if not _built.is_empty():
		return _built
	for spec: Dictionary in _specs:
		_built.append(_build_contribution(spec))
	return _built


## Turns one spec into a contribution: enumerates (or takes) the keys, derives
## labels, and tags each row with the routing metadata the catalog needs.
func _build_contribution(spec: Dictionary) -> Dictionary:
	# A spec may name its own class (a node's "visible" next to its resource's
	# values); the default is the interface's.
	var class_name_str: String = spec.get("class", target_class_name())
	var filters: Array = spec.get("filters", [spec.get("filter", "")])
	var labels: Dictionary = spec.get("labels", {})
	var overrides: Dictionary = spec.get("overrides", {})
	var hidden: Dictionary = spec.get("hidden", {})
	var release: Array = spec.get("apply_on_release", [])
	var gate_key: String = spec.get("gate_key", "")
	var keys: Array = spec.get("keys", [])
	if keys.is_empty() and not filters.is_empty():
		keys = _enumerate(spec)
	var rows: Array = []
	for key: String in keys:
		var label: String = GRTSchemaBuilder.derive_label(key, filters, labels)
		var entry: Dictionary = GRTSchemaBuilder.property_entry(
			class_name_str, key, label, overrides.get(key, {}))
		if entry.is_empty():
			continue
		var row: Dictionary = build_row(entry, spec)
		row["hidden"] = bool(hidden.get(key, false))
		row["gate"] = key == gate_key
		if release.has(key):
			row["apply_on_release"] = true
		rows.append(row)
	var contribution: Dictionary = {
		"section": spec.get("section", {}),
		"scope": spec.get("scope", ""),
		"scope_title": spec.get("scope_title", ""),
		"rows": rows,
	}
	# A contribution's rows join the provider's own key list once, so the
	# facade's keyed API and the defaults capture see every key.
	for row: Dictionary in rows:
		if not has_key(row["key"]):
			schema.append(row)
	return contribution


## ClassDB enumeration for a filter spec: every stored property of the bound
## class under one of the spec's filters.
func _enumerate(spec: Dictionary) -> Array[String]:
	var out: Array[String] = []
	for filter: String in spec.get("filters", [spec.get("filter", "")]):
		for key: String in GRTSchemaBuilder.property_keys(target_class_name(), filter):
			if not out.has(key):
				out.append(key)
	return out


static func for_environment() -> GRTPropertyEnum:
	var provider := GRTPropertyEnum.new()
	provider.section = "environment"
	provider.title = "Environment"
	provider._specs = [
		{
			"section": {"id": "ao", "name": "Ambient Occlusion", "priority": 1,
				"family": "ao"},
			"scope": "ssao", "effect": "ssao", "filters": ["ssao_"],
			"hidden": {"ssao_enabled": true},
			"labels": {"ssao_light_affect": "Affect Direct Light"},
		},
		{
			"section": {"id": "gi", "name": "Global Illumination", "priority": 2,
				"family": "gi"},
			"scope": "ssil", "effect": "ssil", "filters": ["ssil_"],
			"hidden": {"ssil_enabled": true},
		},
		{
			"section": {"id": "gi"},
			"scope": "sdfgi", "effect": "sdfgi", "filters": ["sdfgi_"],
			"hidden": {"sdfgi_enabled": true},
			# Each of these re-creates the SDFGI cascades.
			"apply_on_release": ["sdfgi_cascades", "sdfgi_min_cell_size",
				"sdfgi_cascade0_distance", "sdfgi_max_distance"],
		},
		{
			"section": {"id": "ambient", "name": "Ambient light", "priority": 3},
			"filters": ["ambient_light_"],
		},
		{
			"section": {"id": "tonemap", "name": "Tonemap", "priority": 4},
			"filters": ["tonemap_"],
		},
		{
			"section": {"id": "ssr", "name": "Screen-space reflections", "priority": 6},
			"filters": ["ssr_"], "gate_key": "ssr_enabled",
			"overrides": {
				"ssr_fade_in": {"min": 0.0, "max": 1.0, "step": 0.01},
				"ssr_fade_out": {"min": 0.0, "max": 1.0, "step": 0.01},
			},
		},
		{
			"section": {"id": "glow", "name": "Glow", "priority": 7},
			"filters": ["glow_"], "gate_key": "glow_enabled",
		},
		{
			"section": {"id": "adjust", "name": "Color adjustments", "priority": 8},
			"filters": ["adjustment_"], "gate_key": "adjustment_enabled",
		},
		{
			"section": {"id": "fog"},
			"filters": ["fog_"], "gate_key": "fog_enabled",
		},
		{
			"section": {"id": "volumetric_fog"},
			"filters": ["volumetric_fog_"], "gate_key": "volumetric_fog_enabled",
		},
	]
	return provider


static func for_viewport() -> GRTPropertyEnum:
	var provider := GRTPropertyEnum.new()
	provider.section = "viewport"
	provider.title = "Viewport"
	provider._specs = [
		{
			# No shared prefix on these keys: the interface owns the list.
			"section": {"id": "aa", "name": "Anti-aliasing", "priority": 5},
			"keys": ["use_taa", "msaa_3d", "screen_space_aa", "use_debanding"],
			"labels": {
				"use_taa": "TAA", "msaa_3d": "MSAA (3D)",
				"screen_space_aa": "Screen-space AA", "use_debanding": "Debanding",
			},
		},
		{
			"section": {"id": "performance"},
			"keys": ["scaling_3d_mode", "scaling_3d_scale", "fsr_sharpness"],
			"labels": {"scaling_3d_mode": "Scaling Mode",
				"scaling_3d_scale": "3D Resolution Scale",
				"fsr_sharpness": "FSR Sharpness (0 = sharpest)"},
			"overrides": {"scaling_3d_scale": {"min": 0.25, "max": 2.0, "step": 0.05}},
			# Each write reallocates the 3D render buffers.
			"apply_on_release": ["scaling_3d_scale"],
		},
		{
			"section": {"id": "detail"},
			"keys": ["mesh_lod_threshold", "anisotropic_filtering_level",
				"texture_mipmap_bias", "use_occlusion_culling"],
			"labels": {"mesh_lod_threshold": "Mesh LOD Threshold (px)",
				"anisotropic_filtering_level": "Anisotropic Filtering",
				"texture_mipmap_bias": "Texture Mipmap Bias",
				"use_occlusion_culling": "Occlusion Culling"},
			"overrides": {"mesh_lod_threshold": {"min": 0.0, "max": 16.0, "step": 0.1}},
		},
		{
			"section": {"id": "shadows"},
			"keys": ["positional_shadow_atlas_size", "positional_shadow_atlas_16_bits"],
			"labels": {"positional_shadow_atlas_size": "Omni/Spot Atlas Size",
				"positional_shadow_atlas_16_bits": "Omni/Spot Atlas 16-bit"},
			"overrides": {"positional_shadow_atlas_size": {
				"options": ["Disabled", "1024", "2048", "4096", "8192", "16384"],
				"values": [0, 1024, 2048, 4096, 8192, 16384]}},
			"apply_on_release": ["positional_shadow_atlas_size"],
		},
	]
	return provider


static func for_light() -> GRTPropertyEnum:
	var provider := GRTPropertyEnum.new()
	provider.section = "light"
	provider.title = "Light"
	provider._specs = [
		{
			# The sun's visibility: the section's enable toggle.
			"section": {"id": "light"},
			"keys": ["visible"], "gate_key": "visible",
			"labels": {"visible": "Enabled"},
		},
		{
			"section": {"id": "light"},
			"filters": ["light_"],
			"labels": {"light_energy": "Energy", "light_color": "Color",
				"light_indirect_energy": "Indirect Energy", "light_specular": "Specular"},
		},
		{
			"section": {"id": "shadows"},
			"filters": ["shadow_", "directional_shadow_"], "gate_key": "shadow_enabled",
			"labels": {
				"shadow_enabled": "Shadows",
				"shadow_blur": "Blur", "shadow_bias": "Bias",
				"shadow_normal_bias": "Normal Bias", "shadow_opacity": "Opacity",
				"directional_shadow_mode": "Sun Shadow Mode",
				"directional_shadow_split_1": "Split 1",
				"directional_shadow_split_2": "Split 2",
				"directional_shadow_split_3": "Split 3",
				"directional_shadow_blend_splits": "Blend Splits",
				"directional_shadow_pancake_size": "Pancake Size",
				"directional_shadow_max_distance": "Max Distance",
				"directional_shadow_fade_start": "Fade Start",
				"shadow_contact_shadows_allow": "Contact Shadows",
				"shadow_contact_shadows_blur": "Contact Shadow Blur",
			},
		},
	]
	return provider
