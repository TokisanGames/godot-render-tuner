class_name GRTConfigStore
extends RefCounted
## Persistence for Render Tuner settings: a single grt_config.ini holding a
## [global] section plus one section per scene, keyed by the scene file path
## (e.g. [res://src/main.tscn]). Load order is [global] first, then the scene
## section overrides per key. Each section carries ONE key, "settings": a
## dictionary of sub-dictionaries, one per settings provider section
## (environment, viewport, light, rendering, project, per-effect, effects,
## scene) plus grt (the overlay's own preferences).
##
## There is deliberately no migration from the pre-0.4 ini shape (separate
## render/ao/tuner keys): those files are simply ignored, and unknown settings
## sub-sections are never retained.
##
## File locations. The rule is "read and write the same file":
## - Editor and editor playtests (not `template`): `res://grt_config.ini`, so
##   tuning lives in the project and gets committed. A stale `user://` file
##   left by a test export can never shadow it.
## - Exported games (`template`): `user://grt_config.ini` for writes, with
##   `res://grt_config.ini` (if shipped) as read-only defaults under it. The
##   first save creates the user file; later saves never touch the PCK.
##
## A failed write (e.g. the file is locked) keeps the store dirty, so the
## change is retried on the next save instead of being silently dropped.
const FILE_NAME: String = "grt_config.ini"
const GLOBAL_SECTION: String = "global"
const SETTINGS_KEY: String = "settings"

var _config := ConfigFile.new()
var _path: String = ""
var _dirty: bool = false


func _init() -> void:
	_path = _detect_path()
	reload()


## True for exported builds (debug and release), false in the editor and in
## playtests run from the project sources.
static func is_exported() -> bool:
	return OS.has_feature("template")


static func _detect_path() -> String:
	if is_exported():
		return "user://" + FILE_NAME
	if _res_writable():
		return "res://" + FILE_NAME
	return "user://" + FILE_NAME


static func _res_writable() -> bool:
	if not FileAccess.file_exists("res://project.godot"):
		return false
	var test: String = "res://" + FILE_NAME + ".write_test"
	var file: FileAccess = FileAccess.open(test, FileAccess.WRITE)
	if file == null:
		return false
	file.close()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(test))
	return true


## Section name for a scene's overrides: the scene file path, or [global]
## when the scene has no file path (never saved / built in code).
static func scene_section_for(scene: Node) -> String:
	if scene == null or scene.scene_file_path.is_empty():
		return GLOBAL_SECTION
	return scene.scene_file_path


## The settings dict stored for `scope`, or {} when none.
func load_settings(scope: String) -> Dictionary:
	var value: Variant = get_value(scope, SETTINGS_KEY, {})
	return value if value is Dictionary else {}


## Replaces the settings dict stored for `scope`. The autoload composes the
## full dict (provider sections + effects + scene + grt) before calling.
func save_settings(scope: String, settings: Dictionary) -> void:
	set_value(scope, SETTINGS_KEY, settings)
	save()


## Removes a whole section (a scene's saved tuning) and writes the file.
func erase_section(section: String) -> void:
	if not _config.has_section(section):
		return
	_config.erase_section(section)
	_dirty = true
	save()


func reload() -> void:
	_config = ConfigFile.new()
	_dirty = false
	if not is_exported():
		# Dev project: the res:// file is the single source of truth.
		_merge_into(_config, _path)
		return
	# Export: shipped defaults first (if the ini made it into the PCK), then
	# the player's own saves on top, per key.
	_merge_into(_config, "res://" + FILE_NAME)
	_merge_into(_config, "user://" + FILE_NAME)


static func _merge_into(dest: ConfigFile, path: String) -> void:
	var src := ConfigFile.new()
	if src.load(path) != OK:
		return
	for section: String in src.get_sections():
		for key: String in src.get_section_keys(section):
			dest.set_value(section, key, src.get_value(section, key))


func get_value(section: String, key: String, default: Variant = null) -> Variant:
	return _config.get_value(section, key, default)


## Skips identical writes so save() only touches disk on real changes.
func set_value(section: String, key: String, value: Variant) -> void:
	if _config.has_section_key(section, key) and _config.get_value(section, key) == value:
		return
	_config.set_value(section, key, value)
	_dirty = true


func has_section(section: String) -> bool:
	return _config.has_section(section)


func save() -> void:
	if not _dirty:
		return
	var err: Error = _config.save(_path)
	if err != OK:
		# Keep dirty: the file may be locked (viewer/sync/AV); the next save
		# retries instead of the change being lost.
		push_warning("GRT: failed to save %s (error %d), will retry" % [_path, err])
		return
	_dirty = false
