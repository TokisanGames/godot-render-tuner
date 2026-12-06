@tool
extends EditorPlugin
## Godot Render Tuner — editor plugin wiring.
##
## Activating the plugin (Project Settings > Plugins) wires the project up
## for drop-in use, with zero scene changes required:
##  - registers the `GRT` autoload (`grt_autoload.gd`), which applies
##    grt_config.ini as scenes load, owns the shared effects / scene toggles /
##    render options, and opens the in-game tuner overlay on its hotkey.
##    While the game runs it consumes nothing.
##  - registers the AO modules' shader globals (`cortao_texture`,
##    `xe_gtao_texture`), which the Materials apply mode reads through the
##    modules' .gdshaderinc includes. They default to a shared 1x1 white
##    texture, so nothing darkens before a module first publishes.
## Deactivating removes both again (a project that ships without the addon
## should not keep dead settings). Registration is idempotent, and it is
## re-checked on every editor start (_enter_tree) so a project enabled
## before these entries existed — or one where they were removed manually —
## is repaired.

const AUTOLOAD_NAME: String = "GRT"
## The leading "*" marks the autoload as an enabled singleton in
## project.godot (what the editor's UI writes).
const AUTOLOAD_VALUE: String = "*res://addons/render_tuner/src/grt_autoload.gd"
## Shared 1x1 white default texture for both modules' shader globals.
const WHITE_TEXTURE: String = "res://addons/render_tuner/shared/white.png"
const SHADER_GLOBALS: Dictionary = {
	"cortao_texture": "sampler2D",
	"xe_gtao_texture": "sampler2D",
}


func _enable_plugin() -> void:
	_register()


func _disable_plugin() -> void:
	_unregister()


func _enter_tree() -> void:
	# Repair pass for the running session: registers anything missing. Only
	# touches ProjectSettings when something is actually absent.
	_register()


func _register() -> void:
	var changed: bool = false
	if str(ProjectSettings.get_setting("autoload/" + AUTOLOAD_NAME, "")) != AUTOLOAD_VALUE:
		add_autoload_singleton(AUTOLOAD_NAME, AUTOLOAD_VALUE.trim_prefix("*"))
		# add_autoload_singleton may store the path without the singleton
		# marker; normalize so the running game treats it as a singleton.
		if str(ProjectSettings.get_setting("autoload/" + AUTOLOAD_NAME, "")) != AUTOLOAD_VALUE:
			ProjectSettings.set_setting("autoload/" + AUTOLOAD_NAME, AUTOLOAD_VALUE)
		changed = true
	for global_name: String in SHADER_GLOBALS:
		if _register_global(global_name):
			changed = true
	if changed:
		ProjectSettings.save()


func _register_global(global_name: String) -> bool:
	var setting: String = "shader_globals/" + global_name
	if not ProjectSettings.has_setting(setting):
		ProjectSettings.set_setting(setting, {"type": "sampler2D", "value": WHITE_TEXTURE})
	# New globals are only read from ProjectSettings at startup; also make
	# the global available in the live editor session.
	if not RenderingServer.global_shader_parameter_get_list().has(global_name):
		var white: Texture2D = load(WHITE_TEXTURE)
		if white == null:
			push_warning("GRT: %s not importable yet; global %s defaults to empty" % [WHITE_TEXTURE, global_name])
		RenderingServer.global_shader_parameter_add(global_name,
				RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, white)
		return true
	return false


func _unregister() -> void:
	if ProjectSettings.has_setting("autoload/" + AUTOLOAD_NAME):
		remove_autoload_singleton(AUTOLOAD_NAME)
	for global_name: String in SHADER_GLOBALS:
		if RenderingServer.global_shader_parameter_get_list().has(global_name):
			RenderingServer.global_shader_parameter_remove(global_name)
		# Assigning null erases the setting.
		ProjectSettings.set_setting("shader_globals/" + global_name, null)
	ProjectSettings.save()
