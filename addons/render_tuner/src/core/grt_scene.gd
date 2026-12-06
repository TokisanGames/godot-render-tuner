class_name GRTScene
extends RefCounted
## Core's single resolved view of the host game: the level root, the viewport
## that renders the game's 3D, the game's own camera, the camera that renders
## right now (the session's fly camera while one is open), and the
## environment, sun and directional lights that view uses. The autoload owns
## the only instance and re-resolves it on tree events (GRTAutoload.retarget);
## every consumer — settings providers, effects, scene toggles, the session —
## reads its targets from here instead of resolving its own.
##
## Resolution never searches the game's tree: it asks the engine first
## (Viewport.get_camera_3d, World3D.environment) and otherwise reads the
## event-fed GRTNodeIndex. It is read-only: nothing is created in the host
## scene; the environment fallback may create the world's in-memory
## Environment, which the engine would create anyway.

## The event-fed node index everything is resolved from (owned by Core).
var index: GRTNodeIndex
## Set by GRTAutoload.apply_scene() for games that load levels themselves
## (custom scene loaders): the node that is "the level". When unset or freed,
## the tree's current scene is the level.
var level_override: Node
var level_root: Node
## The viewport the game's 3D renders through (a SubViewport for games that
## render into one; the root window otherwise).
var viewport: Viewport
## The game's own camera. While a session overrides the view this stays the
## camera the session took over from (the game's camera is no longer current,
## so it could not be found again by asking the viewport).
var host_camera: Camera3D
## Set by a tuner session to its fly camera; null while the game owns the view.
var camera_override: Camera3D
## The camera that renders the view: camera_override if set, else host_camera.
var camera: Camera3D
var environment: Environment
var sun: DirectionalLight3D
var lights: Array[DirectionalLight3D] = []
## The camera attributes the game renders with: the game camera's own, else
## its world's (created on the world when neither exists, which renders the
## same as none). `view_attributes` is the rendering camera's, when it differs
## (the session's fly camera renders with a copy).
var camera_attributes: CameraAttributes
var view_attributes: CameraAttributes
## VoxelGIs and reflection probes in the game's world.
var voxel_gis: Array[VoxelGI] = []
var reflection_probes: Array[ReflectionProbe] = []


func _init(node_index: GRTNodeIndex = null) -> void:
	index = node_index if node_index != null else GRTNodeIndex.new()


## Re-reads the host view from `tree`. The level root is the apply_scene()
## override if alive, else the tree's current scene (the root window until one
## is assigned); the camera is the session override if one is set, else the
## game viewport's current camera. Returns true when any resolved reference
## changed (freed objects count as changed).
func resolve(tree: SceneTree) -> bool:
	var tree_root: Window = tree.root
	var new_level: Node = level_override if is_instance_valid(level_override) else null
	if new_level == null:
		new_level = tree.current_scene if tree.current_scene != null else tree_root
	var override: Camera3D = camera_override if is_instance_valid(camera_override) else null
	var new_host: Camera3D = null
	if override != null:
		# The game's camera is hidden behind the override: keep the one the
		# session took over from.
		new_host = host_camera if is_instance_valid(host_camera) else null
	else:
		var game_viewport: Viewport = find_game_viewport(tree_root)
		new_host = game_viewport.get_camera_3d() if game_viewport != null else null
	var new_camera: Camera3D = override if override != null else new_host
	var new_viewport: Viewport = null
	if new_camera != null and new_camera.is_inside_tree():
		new_viewport = new_camera.get_viewport()
	else:
		new_viewport = find_game_viewport(tree_root)
	var world: World3D = camera_world(new_camera)
	if world == null and new_viewport != null:
		world = new_viewport.find_world_3d()
	var new_environment: Environment = resolve_environment(new_camera, new_level, world)
	var new_lights: Array[DirectionalLight3D] = find_lights(world)
	var new_sun: DirectionalLight3D = resolve_sun(new_lights, new_level)
	var new_attributes: CameraAttributes = resolve_attributes(new_host, world)
	var new_view_attributes: CameraAttributes = null
	if new_camera != null and new_camera != new_host and new_camera.attributes != null 			and new_camera.attributes != new_attributes:
		new_view_attributes = new_camera.attributes
	var new_voxel_gis: Array[VoxelGI] = []
	for node: VoxelGI in index.voxel_gis:
		if node.is_inside_tree() and (world == null or node.get_world_3d() == world):
			new_voxel_gis.append(node)
	var new_probes: Array[ReflectionProbe] = []
	for node: ReflectionProbe in index.reflection_probes:
		if node.is_inside_tree() and (world == null or node.get_world_3d() == world):
			new_probes.append(node)
	var changed: bool = new_level != _valid(level_root) \
			or new_viewport != _valid(viewport) \
			or new_host != _valid(host_camera) \
			or new_camera != _valid(camera) \
			or new_environment != environment \
			or new_sun != _valid(sun) \
			or new_lights != lights 			or new_attributes != camera_attributes 			or new_view_attributes != view_attributes 			or new_voxel_gis != voxel_gis 			or new_probes != reflection_probes
	level_root = new_level
	viewport = new_viewport
	host_camera = new_host
	camera = new_camera
	environment = new_environment
	sun = new_sun
	lights = new_lights
	camera_attributes = new_attributes
	view_attributes = new_view_attributes
	voxel_gis = new_voxel_gis
	reflection_probes = new_probes
	return changed


## The camera attributes the game camera renders with: its own, else its
## world's. When neither exists the world gets a default
## CameraAttributesPractical (it renders exactly like none) so exposure can be
## tuned at all.
static func resolve_attributes(game_camera: Camera3D, world: World3D) -> CameraAttributes:
	if game_camera != null and is_instance_valid(game_camera) 			and game_camera.attributes != null:
		return game_camera.attributes
	if world == null:
		return null
	if world.camera_attributes == null:
		world.camera_attributes = CameraAttributesPractical.new()
	return world.camera_attributes


## The viewport the game's 3D view renders through. Games do not always render
## 3D in the root window: many render through a SubViewport (render scaling,
## pixel-art upscaling, post-process chains, split screen), leaving the root
## with no 3D camera at all. Every candidate viewport — the root and every
## indexed SubViewport — is scored: one with a current camera beats one
## without, then the larger visible area wins; ties keep the root. A viewport
## that never updates, has 3D disabled, or sits in a hidden
## SubViewportContainer (inventory previews, minimaps, portraits) is skipped.
func find_game_viewport(tree_root: Window) -> Viewport:
	var best: Viewport = tree_root
	var best_cam: bool = tree_root.get_camera_3d() != null
	var best_area: float = _viewport_area(tree_root)
	for vp: SubViewport in index.subviewports:
		if not vp.is_inside_tree() or vp.disable_3d \
				or vp.render_target_update_mode == SubViewport.UPDATE_DISABLED:
			continue
		var container: SubViewportContainer = vp.get_parent() as SubViewportContainer
		if container != null and not container.is_visible_in_tree():
			continue
		var has_cam: bool = vp.get_camera_3d() != null
		var area: float = _viewport_area(vp)
		if (has_cam and not best_cam) or (has_cam == best_cam and area > best_area):
			best = vp
			best_cam = has_cam
			best_area = area
	return best


## The camera rendering what the player sees, or null while the game has no 3D
## camera yet.
func find_camera(tree_root: Window) -> Camera3D:
	var game_viewport: Viewport = find_game_viewport(tree_root)
	return game_viewport.get_camera_3d() if game_viewport != null else null


## Every directional light lighting `world` (all of them with `world` null) —
## "lighting off" zeroes them all (a Sky3D rig has a sun AND a moon). A light
## in another World3D (an inventory preview, a minimap) does not count.
func find_lights(world: World3D) -> Array[DirectionalLight3D]:
	var out: Array[DirectionalLight3D] = []
	for light: DirectionalLight3D in index.lights:
		if light.is_inside_tree() and (world == null or light.get_world_3d() == world):
			out.append(light)
	return out


## The sun among `candidates`: a visible light beats a hidden one (a day/night
## rig hides the sun at night and shows the moon), and a light inside the
## level beats one outside it.
func resolve_sun(candidates: Array[DirectionalLight3D], level: Node) -> DirectionalLight3D:
	var best: DirectionalLight3D = null
	var best_score: int = -1
	for light: DirectionalLight3D in candidates:
		var score: int = (2 if light.is_visible_in_tree() else 0) \
				+ (1 if level != null and level.is_ancestor_of(light) else 0)
		if score > best_score:
			best = light
			best_score = score
	return best


## The environment, resolved in tiers: what the rendering camera actually uses
## (its own override, else its world's) when a camera is known; else an indexed
## WorldEnvironment in the game's world (one inside the level first); finally
## the world's own Environment.
func resolve_environment(render_camera: Camera3D, level: Node, world: World3D) -> Environment:
	var env: Environment = camera_environment(render_camera)
	if env != null:
		return env
	var fallback: Environment = null
	for node: WorldEnvironment in index.environments:
		if node.environment == null or not node.is_inside_tree():
			continue
		if world != null and node.get_viewport().find_world_3d() != world:
			continue
		if level != null and level.is_ancestor_of(node):
			return node.environment
		if fallback == null:
			fallback = node.environment
	if fallback != null:
		return fallback
	if world == null:
		return null
	if world.environment == null:
		world.environment = Environment.new()
	return world.environment


## Indexed CanvasLayers drawing into `vp` (the tuner keeps its UI above them).
func canvas_layers_in(vp: Viewport) -> Array[CanvasLayer]:
	var out: Array[CanvasLayer] = []
	for layer: CanvasLayer in index.canvas_layers:
		if layer.is_inside_tree() and layer.get_viewport() == vp:
			out.append(layer)
	return out


## The Environment `camera` actually renders with: its own override if set
## (a camera's environment replaces the world's), else its world's (assigned
## by a WorldEnvironment in that world; created in memory if none did, which
## the engine would do anyway).
static func camera_environment(render_camera: Camera3D) -> Environment:
	if render_camera == null or not is_instance_valid(render_camera) \
			or not render_camera.is_inside_tree():
		return null
	if render_camera.environment != null:
		return render_camera.environment
	var world: World3D = render_camera.get_world_3d()
	if world == null:
		return null
	if world.environment == null:
		world.environment = Environment.new()
	return world.environment


## The World3D `camera` renders, or null (no camera / not in the tree).
static func camera_world(render_camera: Camera3D) -> World3D:
	if render_camera == null or not is_instance_valid(render_camera) \
			or not render_camera.is_inside_tree():
		return null
	return render_camera.get_world_3d()


static func _viewport_area(vp: Viewport) -> float:
	var rect_size: Vector2 = vp.get_visible_rect().size
	return rect_size.x * rect_size.y


## `object` if it is still alive, else null: a freed Object compares equal to
## null only through is_instance_valid, so comparisons go through this.
static func _valid(object: Variant) -> Object:
	return object if is_instance_valid(object) else null
