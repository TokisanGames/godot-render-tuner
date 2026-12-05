class_name GRTSchemaBuilder
extends RefCounted
## Builds setting schema entries from engine introspection (ClassDB property
## lists), so built-in sections never hand-maintain types or ranges and newer
## engine versions gain entries automatically. A property the running engine
## does not have simply produces no entry — version gating by introspection.
##
## Labels are derived, not maintained: a row's label is its key with the
## section's filter prefix stripped and the remainder humanized ("ssao_radius"
## under the ssao_ filter becomes "Radius"). Interface files override
## individual labels only where the derived wording would drift from the
## engine's meaning.
##
## An entry looks like:
##   {"key": "ssao_radius", "label": "Radius", "type": "float",
##    "min": 0.01, "max": 16.0, "step": 0.01}
## with "type" one of "bool", "int", "float", "enum" (plus "options"/"values")
## or "color". Ranges and enum options come from the property's hints; the
## optional `overrides` dict (min/max/step/label) wins where an engine hint is
## too loose or missing (e.g. ssr_fade_in has no range on any version).

## Tokens kept verbatim (uppercase) when humanizing key remainders.
const ACRONYMS: Dictionary = {
	"ao": true, "hdr": true, "msaa": true, "fxaa": true, "smaa": true,
	"taa": true, "ssil": true, "ssao": true, "ssr": true, "sdfgi": true,
	"gi": true, "agx": true, "lod": true, "uv": true, "fov": true,
}


## Derives a row label from a key: strips the longest matching filter prefix
## ("ssao_radius" + "ssao_" -> "Radius"), then humanizes the remainder.
## An explicit label override always wins.
static func derive_label(key: String, filters: Array, overrides: Dictionary) -> String:
	if overrides.has(key):
		return overrides[key]
	var remainder: String = key
	var best: String = ""
	for filter: String in filters:
		if key.begins_with(filter) and filter.length() > best.length():
			best = filter
	if not best.is_empty():
		remainder = key.substr(best.length())
	return humanize(remainder)


## "ao_channel_affect" -> "AO Channel Affect"; "y_scale" -> "Y Scale";
## "levels/1" -> "Levels 1" (Godot grouping slashes read as word breaks).
static func humanize(remainder: String) -> String:
	var words: PackedStringArray = remainder.replace("/", "_").split("_", false)
	var out: String = ""
	for word: String in words:
		if not out.is_empty():
			out += " "
		if ACRONYMS.has(word):
			out += word.to_upper()
		else:
			out += word.substr(0, 1).to_upper() + word.substr(1)
	return out if not out.is_empty() else remainder.capitalize()


## Builds one schema entry for `key` on `target_class`, or {} when the engine
## has no such property or its type has no row renderer.
static func property_entry(target_class: String, key: String, label: String,
		overrides: Dictionary = {}) -> Dictionary:
	return entry_from_info(find_property(target_class, key), label, overrides)


## Builds one schema entry from a PropertyInfo dictionary (ClassDB's or a
## script's property list), or {} when the type has no row renderer.
static func entry_from_info(info: Dictionary, label: String,
		overrides: Dictionary = {}) -> Dictionary:
	if info.is_empty():
		return {}
	var key: String = info["name"]
	# An explicit option list turns an int into an enum (e.g. shadow atlas
	# sizes, which the engine only hints as a range).
	if overrides.has("options"):
		return {"key": key, "label": label, "type": "enum",
			"options": overrides["options"],
			"values": overrides.get("values", range(overrides["options"].size()))}
	var kind: int = int(info["type"])
	var hint: int = int(info["hint"])
	var hint_text: String = info["hint_string"]
	# Layer masks and flag combinations have no meaningful row renderer.
	if hint >= PROPERTY_HINT_LAYERS_2D_RENDER and hint <= PROPERTY_HINT_LAYERS_3D_PHYSICS \
			or hint == PROPERTY_HINT_FLAGS:
		return {}
	match kind:
		TYPE_BOOL:
			return {"key": key, "label": label, "type": "bool"}
		TYPE_COLOR:
			return {"key": key, "label": label, "type": "color"}
		TYPE_INT:
			if hint == PROPERTY_HINT_ENUM:
				var parsed: Dictionary = parse_enum(hint_text)
				if parsed.is_empty():
					return {}
				return {"key": key, "label": label, "type": "enum",
					"options": parsed["options"], "values": parsed["values"]}
			var entry: Dictionary = {"key": key, "label": label, "type": "int"}
			_apply_range(entry, hint, hint_text, overrides, 0.0, 1.0, 1.0)
			return entry
		TYPE_FLOAT:
			var entry: Dictionary = {"key": key, "label": label, "type": "float"}
			_apply_range(entry, hint, hint_text, overrides, 0.0, 1.0, 0.01)
			return entry
	return {}


## The ClassDB PropertyInfo for `key` on `target_class` (including inherited
## properties), or {} when the engine has no such property.
static func find_property(target_class: String, key: String) -> Dictionary:
	if not ClassDB.class_exists(target_class):
		return {}
	for info: Dictionary in ClassDB.class_get_property_list(target_class, false):
		if info["name"] == key:
			return info
	return {}


## The PropertyInfo for `key` among `script`'s properties (its own and its
## base scripts'), or {} when the script declares no such property.
static func find_script_property(script: Script, key: String) -> Dictionary:
	if script == null:
		return {}
	for info: Dictionary in script.get_script_property_list():
		if info["name"] == key:
			return info
	return {}


## True when the running engine has the property (useful to gate non-schema
## writes, e.g. an effect writing a hidden property).
static func has_property(target_class: String, key: String) -> bool:
	return not find_property(target_class, key).is_empty()


## All non-internal property names of `target_class` beginning with `filter`
## (used by interface files to enumerate a section's rows automatically).
static func property_keys(target_class: String, filter: String) -> Array[String]:
	var out: Array[String] = []
	if not ClassDB.class_exists(target_class):
		return out
	for info: Dictionary in ClassDB.class_get_property_list(target_class, false):
		var name: String = info["name"]
		var usage: int = int(info["usage"])
		if (usage & PROPERTY_USAGE_INTERNAL) != 0 or (usage & PROPERTY_USAGE_STORAGE) == 0:
			continue
		if name.begins_with(filter):
			out.append(name)
	return out


## Parses an enum hint string ("Label:5,Other" -> options/values); values
## default to the option index. Returns {} for an empty hint.
static func parse_enum(hint_text: String) -> Dictionary:
	if hint_text.is_empty():
		return {}
	var options: Array[String] = []
	var values: Array[int] = []
	for token: String in hint_text.split(","):
		var sep: int = token.rfind(":")
		if sep >= 0 and token.substr(sep + 1).is_valid_int():
			options.append(token.substr(0, sep))
			values.append(int(token.substr(sep + 1)))
		else:
			options.append(token)
			values.append(options.size() - 1)
	return {"options": options, "values": values}


## Fills min/max/step from a PROPERTY_HINT_RANGE ("min,max,step,..."), falling
## back to the overrides dict and then to the given defaults.
static func _apply_range(entry: Dictionary, hint: int, hint_text: String,
		overrides: Dictionary, def_min: float, def_max: float, def_step: float) -> void:
	var min_value: float = def_min
	var max_value: float = def_max
	var step: float = def_step
	if hint == PROPERTY_HINT_RANGE:
		var parts: PackedStringArray = hint_text.split(",")
		if parts.size() >= 2 and parts[0].is_valid_float() and parts[1].is_valid_float():
			min_value = float(parts[0])
			max_value = float(parts[1])
		if parts.size() >= 3 and parts[2].is_valid_float():
			step = float(parts[2])
	entry["min"] = float(overrides.get("min", min_value))
	entry["max"] = float(overrides.get("max", max_value))
	entry["step"] = float(overrides.get("step", step))
