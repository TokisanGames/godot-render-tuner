class_name GRTHistory
extends RefCounted
## The tuner session's undo / redo stacks (Ctrl+Z / Ctrl+Shift+Z). An entry
## is one change: a setting ({kind: "setting", section, key, old, new}) or an
## effect selection ({kind: "effect", family, old, new}). Rapid changes to the
## same thing (a slider drag sends one per tick) merge into one entry, so one
## undo takes back the whole drag.

## Changes to the same thing closer together than this merge into one entry.
const MERGE_MS: int = 1000
const MAX_ENTRIES: int = 200

var _undo: Array[Dictionary] = []
var _redo: Array[Dictionary] = []


## Records a change. A new change clears the redo stack.
func record(entry: Dictionary) -> void:
	var now: int = Time.get_ticks_msec()
	_redo.clear()
	if not _undo.is_empty():
		var top: Dictionary = _undo.back()
		if _same_target(top, entry) and now - int(top["time"]) < MERGE_MS:
			top["new"] = entry["new"]
			top["time"] = now
			if top["old"] == top["new"]:
				_undo.pop_back()  # Dragged back to where it started.
			return
	var stored: Dictionary = entry.duplicate()
	stored["time"] = now
	_undo.append(stored)
	if _undo.size() > MAX_ENTRIES:
		_undo.pop_front()


## The entry to undo (moved to the redo stack), or {} when there is none.
func undo() -> Dictionary:
	if _undo.is_empty():
		return {}
	var entry: Dictionary = _undo.pop_back()
	_redo.append(entry)
	return entry


## The entry to redo (moved back to the undo stack), or {} when there is none.
func redo() -> Dictionary:
	if _redo.is_empty():
		return {}
	var entry: Dictionary = _redo.pop_back()
	entry["time"] = 0  # A redone entry never merges with the next change.
	_undo.append(entry)
	return entry


func clear() -> void:
	_undo.clear()
	_redo.clear()


func can_undo() -> bool:
	return not _undo.is_empty()


func can_redo() -> bool:
	return not _redo.is_empty()


static func _same_target(a: Dictionary, b: Dictionary) -> bool:
	if a["kind"] != b["kind"]:
		return false
	if a["kind"] == "effect":
		return a["family"] == b["family"]
	return a["section"] == b["section"] and a["key"] == b["key"]
