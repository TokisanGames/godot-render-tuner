class_name GRTSettingsCatalog
extends RefCounted
## Registry that merges the engine interfaces' contributions into the
## combined schema the panel displays. It knows nothing about any specific
## parameter: interface files declare display sections (name, default
## priority, optional family) and route their keys into them; this catalog
## stores, orders, resolves priority collisions and exposes the result.
##
## Sections may carry sub-scopes (a section whose rows are grouped into
## switchable views — e.g. the AO family's effects, or GI's SSIL/SDFGI). Row
## entries carry the path back to their source (source section + key) so the
## facade can act on them.
##
## Display priorities default to whatever the creating interface declared,
## adjusted to the next free slot on collision, and are overridden by the
## persisted ui meta (grt_config) so a future reorder UI only edits that.

var _providers: Array[GRTSettingsProvider] = []
## source id -> provider (the facade's keyed API resolves rows to these).
var _by_section: Dictionary = {}
## Display sections: id -> {name, priority, family, scopes: {id: title}}.
var _sections: Dictionary = {}
## Display rows: section id -> Array of row entries (with "source"/"key").
var _rows: Dictionary = {}
## Persisted per-section scope selections: section id -> scope id.
var _scopes: Dictionary = {}
## The project's own layout layer from grt_config (ui -> rows), kept so it
## round-trips through ui_meta().
var _user_layout: Dictionary = {}
## Display rows after the layout layer (GRTLayout): section id -> rows.
## Rebuilt lazily whenever rows or the layout change.
var _view: Dictionary = {}
var _view_dirty: bool = true


## Registers an interface and merges its contributions into the registry.
func register(provider: GRTSettingsProvider) -> void:
	if provider.section.is_empty():
		push_warning("GRT: cannot register settings interface '%s'" % provider.title)
		return
	if _by_section.has(provider.section):
		push_warning("GRT: cannot register settings interface '%s' twice" % provider.section)
		return
	_providers.append(provider)
	_by_section[provider.section] = provider
	for contribution: Dictionary in provider.section_contributions():
		_merge_contribution(provider, contribution)


func _merge_contribution(provider: GRTSettingsProvider, contribution: Dictionary) -> void:
	var info: Dictionary = contribution.get("section", {})
	var id: String = info.get("id", "")
	if id.is_empty():
		push_warning("GRT: interface '%s' contributed rows without a section id" % provider.section)
		return
	if not _sections.has(id):
		var topic: Dictionary = GRTLayout.SECTIONS.get(id, {})
		_sections[id] = {
			"name": topic.get("name", info.get("name", id.capitalize())),
			"priority": _normalize_priority(int(topic.get("priority",
					info.get("priority", 1000)))),
			"family": info.get("family", ""),
			"scopes": {},
		}
	if not contribution.get("scope", "").is_empty() \
			and not contribution.get("scope_title", "").is_empty():
		_sections[id]["scopes"][contribution["scope"]] = contribution["scope_title"]
	if not _rows.has(id):
		_rows[id] = []
	for row: Dictionary in contribution.get("rows", []):
		_rows[id].append(row)
	_view_dirty = true


## Slots a new section at its declared priority, or the next free slot.
func _normalize_priority(priority: int) -> int:
	var used: Dictionary = {}
	for id: String in _sections:
		used[_sections[id]["priority"]] = true
	while used.has(priority):
		priority += 1
	return priority


func get_provider(section: String) -> GRTSettingsProvider:
	return _by_section.get(section)


func providers() -> Array[GRTSettingsProvider]:
	return _providers


## The interface (source) ids in registration order.
func sources() -> Array[String]:
	var out: Array[String] = []
	for provider: GRTSettingsProvider in _providers:
		out.append(provider.section)
	return out


## Display sections in priority order:
## [{id, name, family, scopes: [{id, title}]}].
func sections_meta() -> Array:
	var out: Array = []
	for id: String in _sections:
		var data: Dictionary = _sections[id]
		var scopes: Array = []
		for scope_id: String in data["scopes"]:
			scopes.append({"id": scope_id, "title": data["scopes"][scope_id]})
		out.append({"id": id, "name": data["name"], "family": data["family"],
			"scopes": scopes, "priority": data["priority"]})
	# A layout "sections" list puts its sections first, in its order.
	var custom: Array = _user_layout.get("sections", [])
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ia: int = custom.find(a["id"])
		var ib: int = custom.find(b["id"])
		if ia >= 0 or ib >= 0:
			if ia < 0:
				return false
			if ib < 0:
				return true
			return ia < ib
		return int(a["priority"]) < int(b["priority"]))
	return out


## A section's display rows: generated rows with the layout layer applied
## (hidden, renamed, reordered, regrouped).
func rows(section: String) -> Array:
	if _view_dirty:
		_view = GRTLayout.apply(GRTLayout.merge(GRTLayout.defaults(), _user_layout), _rows)
		_view_dirty = false
	return _view.get(section, [])


## A section renders when at least one of its rows' source interfaces has a
## live target right now, and the interface it requires (GRTLayout "requires")
## has one: the lighting section disappears with no sun, VoxelGI with none.
func section_available(section: String) -> bool:
	var required: String = GRTLayout.SECTIONS.get(section, {}).get("requires", "")
	if not required.is_empty():
		var owner: GRTSettingsProvider = _by_section.get(required)
		if owner == null or not owner.has_target():
			return false
	for row: Dictionary in rows(section):
		var provider: GRTSettingsProvider = _by_section.get(row["source"])
		if provider != null and provider.has_target() and provider.has_key(row["key"]):
			return true
	return false


## The section's currently selected sub-scope: the persisted selection, or
## the first declared scope.
func get_scope(section: String) -> String:
	if _scopes.has(section):
		return _scopes[section]
	for meta: Dictionary in sections_meta():
		if meta["id"] == section:
			var scopes: Array = meta["scopes"]
			return scopes[0]["id"] if scopes.size() > 0 else ""
	return ""


func set_scope(section: String, scope: String) -> void:
	_scopes[section] = scope


## Snapshot for grt_config's ui dict: per-section scope selections, plus the
## project's own layout layer when it has one. Section order is not saved:
## it comes from GRTLayout.SECTIONS, or the layout layer's "sections" list.
func ui_meta() -> Dictionary:
	var out: Dictionary = {"scopes": _scopes.duplicate()}
	if not _user_layout.is_empty():
		out["rows"] = _user_layout.duplicate(true)
	return out


## Applies persisted ui meta: scope selections and the project's layout
## layer (rows, and optionally a "sections" order list).
func apply_ui_meta(meta: Dictionary) -> void:
	var scopes: Dictionary = meta.get("scopes", {})
	if scopes is Dictionary:
		_scopes = scopes.duplicate()
	var layout: Variant = meta.get("rows", {})
	_user_layout = layout.duplicate(true) if layout is Dictionary else {}
	_view_dirty = true
