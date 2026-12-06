class_name GRTPrefs
extends RefCounted
## The tuner overlay's own preferences, stored in the ini's [global]
## settings.grt dict — apply_at_start, persist, overlay_in_export and the
## overlay hotkey. These are the overlay's own state, not scene tuning: they
## are saved immediately on change (otherwise the persist toggle could never
## be turned back on) and are never gated by it.
##
## Hotkeys stay raw physical keycodes plus a modifier bitmask
## (1=Ctrl, 2=Alt, 4=Shift, 8=Meta) — the host InputMap is never touched.

signal prefs_changed(key: String)

## Canonical defaults; get_value falls back to these when nothing is stored.
const DEFAULTS: Dictionary = {
	"apply_at_start": true,
	"persist": true,
	"profile_autosave": true,
	"overlay_in_export": false,
	"hotkey_key": KEY_QUOTELEFT,
	"hotkey_mods": 2,
}

var _values: Dictionary = {}


## Loads the stored values on top of the canonical defaults.
func load(stored: Dictionary) -> void:
	_values = DEFAULTS.duplicate()
	for key: String in DEFAULTS:
		if stored.has(key):
			_values[key] = stored[key]


func get_value(key: String, default: Variant = null) -> Variant:
	return _values.get(key, DEFAULTS.get(key, default))


## Updates one preference and announces it; the autoload persists the grt
## section immediately.
func set_value(key: String, value: Variant) -> void:
	_values[key] = value
	prefs_changed.emit(key)


func set_hotkey(key: int, mods: int) -> void:
	set_value("hotkey_key", key)
	set_value("hotkey_mods", mods)


func hotkey_key() -> int:
	return int(get_value("hotkey_key", KEY_QUOTELEFT))


func hotkey_mods() -> int:
	return int(get_value("hotkey_mods", 2))


## True when a key event matches the stored overlay hotkey exactly — the
## modifiers must match, so the plain key (and other modifier combos) never
## trigger the overlay by accident.
func matches_hotkey(event: InputEventKey) -> bool:
	var mods: int = hotkey_mods()
	return event.physical_keycode == hotkey_key() \
			and event.ctrl_pressed == bool(mods & 1) \
			and event.alt_pressed == bool(mods & 2) \
			and event.shift_pressed == bool(mods & 4) \
			and event.meta_pressed == bool(mods & 8)


## Full combo label, e.g. "Alt+`" or "Ctrl+Alt+F2".
func hotkey_label() -> String:
	var text: String = ""
	var mods: int = hotkey_mods()
	if mods & 1:
		text += "Ctrl+"
	if mods & 2:
		text += "Alt+"
	if mods & 4:
		text += "Shift+"
	if mods & 8:
		text += "Meta+"
	var key: int = hotkey_key()
	if key >= 32 and key < 128:
		return text + String.chr(key)
	return text + OS.get_keycode_string(key as Key)


## Snapshot for the ini's settings.grt dict.
func serialize() -> Dictionary:
	var out: Dictionary = {}
	for key: String in DEFAULTS:
		out[key] = _values.get(key, DEFAULTS[key])
	return out
