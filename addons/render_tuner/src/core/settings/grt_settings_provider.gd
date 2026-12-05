class_name GRTSettingsProvider
extends RefCounted
## One engine interface's settings: a live Object's properties (Environment,
## Viewport, the sun), live RenderingServer calls, restart-required
## ProjectSettings, or a module effect's own schema.
##
## Interfaces declare CONTRIBUTIONS — which display sections they feed and
## which of their keys land in each — and the settings catalog merges them
## into the combined schema the panel renders. This is the only layer that
## knows any specific parameter name: everything above it (facade, catalog,
## panel) stores, organizes and displays.
##
## Baselines. On first bind (or a target change) a provider snapshots the live
## state of every key. That snapshot is the source section's baseline: it is
## what persistence diffs against, so a host scene's own look is never
## persisted or overwritten unless the operator changes it. Defaults — what a
## reset restores — are the engine's own fresh-instance values, captured
## separately.

var section: String = ""
## Interface title (also the default display name when the interface creates
## a section without an explicit one).
var title: String = ""
## The interface's own key list: every key it can read and write, regardless
## of which display section the catalog routes each into.
var schema: Array = []
## Key -> live value captured at bind time.
var baseline: Dictionary = {}
## Key -> the engine's own default for the key (a fresh instance's value for
## object interfaces, the seeded engine setting for RenderingServer and
## ProjectSettings, the module's constructed state for modules). This is what
## a reset restores — distinct from the baseline, which only drives delta
## persistence.
var defaults: Dictionary = {}
## True once capture_baseline() ran (an empty baseline is legitimate for a
## provider with no schema, so the flag — not emptiness — means "captured").
var _captured: bool = false


func is_available() -> bool:
	return not schema.is_empty()


func schema_entry(key: String) -> Dictionary:
	for entry: Dictionary in schema:
		if entry["key"] == key:
			return entry
	return {}


func has_key(key: String) -> bool:
	return not schema_entry(key).is_empty()


## True when there is a live engine target to read and write. Without one the
## provider can still hold baselines and overrides, but nothing reaches the
## engine until the target appears (a host that builds its lighting late).
func has_target() -> bool:
	return false


## Live read, or null when there is no target or no such key.
func get_live(_key: String) -> Variant:
	return null


## Live write; no-op without a target.
func set_live(_key: String, _value: Variant) -> void:
	pass


## Snapshots the live state of every key as this source's baseline. Called by
## the facade on first bind and whenever the target changes — never on a
## re-point to the same target, which would silently absorb applied overrides
## into the baseline and empty the source's saved deltas.
func capture_baseline() -> void:
	baseline = {}
	for entry: Dictionary in schema:
		baseline[entry["key"]] = get_live(entry["key"])
	_captured = true


## True once the baseline has been captured (the facade captures every
## provider's baseline once, including providers without bind targets).
func has_baseline() -> bool:
	return _captured


## The value a reset restores: the engine's own default for the key (falls
## back to the baseline where no default is known).
func get_default(key: String) -> Variant:
	return defaults.get(key, baseline.get(key))


## The value the section came with: what persistence diffs against.
func get_baseline(key: String) -> Variant:
	return baseline.get(key)


## Contributions this interface makes to display sections, in declaration
## order. One contribution is:
##   section: {"id", "name", "priority"}   — creation info (first contributor
##                                           wins; the catalog resolves
##                                           priority collisions)
##   scope:    String                       — sub-scope within the section
##                                           ("" = the section's only scope)
##   scope_title: String                    — title when this contribution
##                                           introduces a sub-scope
##   effect:    String                      — for family sections: the family
##                                           member these rows belong to
##   filter:    String                      — enumerate this interface's
##                                           properties by prefix (object
##                                           interfaces)
##   keys:      Array                       — explicit key/entry list when
##                                           enumeration does not apply
##   gate_key:  String                      — the key rendered as the sub-
##                                           scope's enable toggle
##   gate_exempt: bool                      — rows render outside the gate
##   hidden:    Dictionary                  — key -> true: enumerated but
##                                           never rendered
##   labels:    Dictionary                  — key -> label override
##   overrides: Dictionary                  — key -> min/max/step overrides
func section_contributions() -> Array:
	return []


## Builds one display row entry for the catalog: schema facts from `entry`
## plus the contribution's routing metadata.
func build_row(entry: Dictionary, contribution: Dictionary) -> Dictionary:
	var row: Dictionary = entry.duplicate()
	row["source"] = section
	row["scope"] = contribution.get("scope", "")
	row["effect"] = contribution.get("effect", "")
	row["gate"] = row["key"] == contribution.get("gate_key", "")
	row["gate_exempt"] = bool(contribution.get("gate_exempt", false))
	row["hidden"] = bool(contribution.get("hidden", {}).get(row["key"], false))
	return row
