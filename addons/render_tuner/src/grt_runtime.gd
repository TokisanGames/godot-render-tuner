class_name GRTRuntime
extends Node
## Autoload singleton (registered as "GRT"). Applies grt_config.ini at startup
## so a game runs with its saved tuning with no scene wiring at all: it finds
## the environment (WorldEnvironment, else the world's own Environment), the
## first DirectionalLight3D and the active camera, then applies the global
## config followed by the current scene's overrides. It never creates UI.
##
## The in-game overlay, HUD and configurator takeover exist only when a
## GRTConfig node is in the scene tree. Nodes created here (the AO manager,
## render options) live under the autoload, never inside the user's scene.
##
## If the editor plugin has been disabled, this autoload early-exits: a stale
## entry in an exported project then does nothing.

const PLUGIN_PATH := "res://addons/render_tuner/plugin.cfg"

## The shared AO manager, created lazily on first use. Child of this autoload.
var ao: GRTAOManager
## The shared render-options provider, created lazily on first use.
var render_options: GRTRenderOptions
var store: GRTConfigStore

var _last_scene: Node = null


func _ready() -> void:
	if not plugin_enabled():
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	store = GRTConfigStore.new()


func _process(_delta: float) -> void:
	if store == null:
		return
	# Watch for the main scene (and later scene changes) arriving, then apply
	# the saved config for it. Cheap pointer compare per frame.
	var scene: Node = get_tree().current_scene
	if scene != _last_scene:
		_last_scene = scene
		if scene != null:
			_apply_for_scene(scene)


static func plugin_enabled() -> bool:
	var enabled: PackedStringArray = ProjectSettings.get_setting(
			"editor_plugins/enabled", PackedStringArray())
	return enabled.has(PLUGIN_PATH)


## Returns the Environment to configure: a WorldEnvironment's resource if the
## scene has one, else the world's own Environment (always exists at runtime;
## created in memory if never assigned). Never adds nodes to the user's scene.
static func find_environment(root: Node) -> Environment:
	for node: Node in root.find_children("*", "WorldEnvironment", true, false):
		var env: Environment = (node as WorldEnvironment).environment
		if env != null:
			return env
	var viewport: Viewport = root.get_viewport()
	if viewport == null:
		return null
	var world: World3D = viewport.find_world_3d()
	if world == null:
		return null
	if world.environment == null:
		world.environment = Environment.new()
	return world.environment


## The first DirectionalLight3D in the scene, or null (sun-dependent rows
## hide; lights are never created in the user's scene).
static func find_sun(root: Node) -> DirectionalLight3D:
	for node: Node in root.find_children("*", "DirectionalLight3D", true, false):
		return node as DirectionalLight3D
	return null


static func find_camera(root: Node) -> Camera3D:
	var viewport: Viewport = root.get_viewport()
	return viewport.get_camera_3d() if viewport != null else null


## The AO manager is shared: GRTConfig, the overlay and explicit API calls
## all go through this one instance.
func ensure_ao_manager(env: Environment, sun: Light3D, camera: Camera3D,
		level_root: Node = null) -> GRTAOManager:
	if ao == null:
		ao = GRTAOManager.new()
		ao.name = "GRTAOManager"
		add_child(ao)
	ao.configure(env, [sun] if sun != null else [], level_root, camera)
	return ao


func ensure_render_options(viewport: Viewport, env: Environment,
		sun: DirectionalLight3D) -> GRTRenderOptions:
	if render_options == null:
		render_options = GRTRenderOptions.new()
		render_options.name = "GRTRenderOptions"
		add_child(render_options)
	render_options.configure(viewport, env, sun)
	return render_options


## Writes the full current state of both providers into one scope section.
func save_settings(section: String, ao_manager: GRTAOManager,
		options: GRTRenderOptions) -> void:
	if store == null:
		return
	store.set_value(section, "render", options.serialize())
	store.set_value(section, "ao", ao_manager.serialize())
	store.save()


func _apply_for_scene(scene: Node) -> void:
	var env: Environment = find_environment(scene)
	if env == null:
		return
	var sun: DirectionalLight3D = find_sun(scene)
	var options: GRTRenderOptions = ensure_render_options(scene.get_viewport(), env, sun)
	# An active configurator owns the rendering camera: the AO compositor
	# effects must live on its fly camera, not on whichever camera happens to
	# be current when this applier runs (a game can switch cameras later).
	var camera: Camera3D = find_camera(scene)
	for node: Node in scene.get_tree().get_nodes_in_group("grt_config"):
		var config := node as GRTConfig
		if config != null and config.camera != null:
			camera = config.camera
			break
	var manager: GRTAOManager = ensure_ao_manager(env, sun, camera,
			scene_section_root(scene))
	var section: String = GRTConfigStore.scene_section_for(scene)
	# Global first, then the scene's section overrides per key.
	var scopes: Array[String] = [GRTConfigStore.GLOBAL_SECTION]
	if section != GRTConfigStore.GLOBAL_SECTION:
		scopes.append(section)
	for scope: String in scopes:
		var render_data: Dictionary = store.get_value(scope, "render", {})
		if not render_data.is_empty():
			options.restore(render_data)
		var ao_data: Dictionary = store.get_value(scope, "ao", {})
		if not ao_data.is_empty():
			manager.restore(ao_data)


## The subtree the AO manager may modify for its scene toggles: the node the
## GRTConfig belongs to (the scene root when instantiated from a scene file).
static func scene_section_root(scene: Node) -> Node:
	return scene