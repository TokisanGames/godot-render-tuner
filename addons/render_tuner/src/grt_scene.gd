class_name GRTScene
extends RefCounted
## A resolved view of the host scene: the level root and everything the tuner
## drives through it (environment, sun, all directional lights and the camera
## that renders the view). Resolution is deliberately read-only: finders never
## create nodes in the host scene; the environment fallback may create the
## world's in-memory Environment, which the engine would create anyway.
##
## Finders are static so the autoload can use them on a bare scene or on the
## root window without keeping a GRTScene alive. A session owns one instance and
## calls resolve() whenever the host may have replaced its scene content.

var level_root: Node
var environment: Environment
var sun: DirectionalLight3D
var lights: Array[DirectionalLight3D] = []
var camera: Camera3D


## The Environment to configure: a WorldEnvironment's resource if `root` has
## one, else the world's own Environment (always exists at runtime; created in
## memory if never assigned). `root` may be the tree root: hosts keep their
## WorldEnvironment outside the current scene (viewport-level rigs,
## SubViewport worlds).
static func find_environment(root: Node) -> Environment:
	if root == null:
		return null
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
	if root == null:
		return null
	for node: Node in root.find_children("*", "DirectionalLight3D", true, false):
		return node as DirectionalLight3D
	return null


## Every DirectionalLight3D under `root` — "lighting off" should zero them all
## (a Sky3D rig has a sun AND a moon), and hosts keep lights outside the
## current scene, so callers scan the whole tree. With `world` given, only
## lights lighting that world count (an inventory preview or minimap rendering
## its own World3D keeps its lights).
static func find_lights(root: Node, world: World3D = null) -> Array[DirectionalLight3D]:
	var out: Array[DirectionalLight3D] = []
	if root == null:
		return out
	for node: Node in root.find_children("*", "DirectionalLight3D", true, false):
		var light := node as DirectionalLight3D
		if light != null and (world == null or light.get_world_3d() == world):
			out.append(light)
	return out


## The camera rendering what the player sees (see find_game_viewport), or
## null while the game has no 3D camera yet.
static func find_camera(root: Node) -> Camera3D:
	var viewport: Viewport = find_game_viewport(root)
	return viewport.get_camera_3d() if viewport != null else null


## The viewport the game's 3D view renders through. Games do not always render
## 3D in the root window: many render through a SubViewport (render scaling,
## pixel-art upscaling, post-process chains, split screen), leaving the root
## with no 3D camera at all. Every candidate viewport — the root and every
## SubViewport in the tree — is scored: one with a current camera beats one
## without, then the larger visible area wins; ties keep the root. A viewport
## that never updates, has 3D disabled, or sits in a hidden
## SubViewportContainer (inventory previews, minimaps, portraits) is skipped.
## Falls back to the root window.
static func find_game_viewport(root: Node) -> Viewport:
	if root == null or not root.is_inside_tree():
		return null
	var tree_root: Window = root.get_tree().root
	var best: Viewport = tree_root
	var best_cam: bool = tree_root.get_camera_3d() != null
	var best_area: float = _viewport_area(tree_root)
	for node: Node in tree_root.find_children("*", "SubViewport", true, false):
		var vp := node as SubViewport
		if vp == null or vp.disable_3d \
				or vp.render_target_update_mode == SubViewport.UPDATE_DISABLED:
			continue
		var container := vp.get_parent() as SubViewportContainer
		if container != null and not container.is_visible_in_tree():
			continue
		var has_cam: bool = vp.get_camera_3d() != null
		var area: float = _viewport_area(vp)
		if (has_cam and not best_cam) or (has_cam == best_cam and area > best_area):
			best = vp
			best_cam = has_cam
			best_area = area
	return best


static func _viewport_area(vp: Viewport) -> float:
	var rect_size: Vector2 = vp.get_visible_rect().size
	return rect_size.x * rect_size.y


## The Environment `camera` actually renders with: its own override if set
## (a camera's environment replaces the world's), else its world's (assigned
## by a WorldEnvironment in that world; created in memory if none did, which
## the engine would do anyway).
static func camera_environment(camera: Camera3D) -> Environment:
	if camera == null or not is_instance_valid(camera) or not camera.is_inside_tree():
		return null
	if camera.environment != null:
		return camera.environment
	var world: World3D = camera.get_world_3d()
	if world == null:
		return null
	if world.environment == null:
		world.environment = Environment.new()
	return world.environment


## The environment, resolved in tiers: what the rendering camera actually
## uses (its own override, else its world's) when a camera is known; else the
## level root's own WorldEnvironment; then anywhere in the tree (a host may keep
## its Sky3D outside the scene — at the viewport level, in a SubViewport…); and
## finally the level's own world as a fallback.
static func resolve_environment(level_root: Node, tree_root: Node,
		camera: Camera3D = null) -> Environment:
	var env: Environment = camera_environment(camera)
	if env != null:
		return env
	if level_root != null and is_instance_valid(level_root):
		env = find_environment(level_root)
	if env == null and tree_root != null:
		env = find_environment(tree_root)
	if env == null and level_root != null and is_instance_valid(level_root):
		env = find_environment(level_root.get_viewport())
	return env


## The sun, resolved in the same tiers as the environment: the level root
## first, then anywhere in the tree (the host may rebuild its lighting outside
## the level root). With a camera known, only lights in the camera's world
## count, and a visible light beats a hidden one (a day/night rig hides the
## sun at night and shows the moon).
static func resolve_sun(level_root: Node, tree_root: Node,
		camera: Camera3D = null) -> DirectionalLight3D:
	var world: World3D = null
	if camera != null and is_instance_valid(camera) and camera.is_inside_tree():
		world = camera.get_world_3d()
	for scan: Node in [level_root, tree_root]:
		if scan == null or not is_instance_valid(scan):
			continue
		var fallback: DirectionalLight3D = null
		for light: DirectionalLight3D in find_lights(scan, world):
			if light.is_visible_in_tree():
				return light
			if fallback == null:
				fallback = light
		if fallback != null:
			return fallback
	return null


## Re-reads the host view. `camera_override` is the session's own camera while
## a session owns the view; otherwise the live viewport camera is used. Returns
## true when any resolved reference changed.
func resolve(level: Node, tree_root: Node, camera_override: Camera3D = null) -> bool:
	var new_level: Node = level if is_instance_valid(level) else null
	var new_camera: Camera3D = find_camera(tree_root)
	if is_instance_valid(camera_override):
		new_camera = camera_override
	var new_environment: Environment = resolve_environment(new_level, tree_root, new_camera)
	var new_sun: DirectionalLight3D = resolve_sun(new_level, tree_root, new_camera)
	var new_lights: Array[DirectionalLight3D] = find_lights(tree_root, camera_world(new_camera))
	var changed: bool = new_level != level_root \
			or new_environment != environment \
			or new_sun != sun \
			or new_camera != camera \
			or new_lights != lights
	level_root = new_level
	environment = new_environment
	sun = new_sun
	lights = new_lights
	camera = new_camera
	return changed


## The World3D `camera` renders, or null (no camera / not in the tree).
static func camera_world(camera: Camera3D) -> World3D:
	if camera == null or not is_instance_valid(camera) or not camera.is_inside_tree():
		return null
	return camera.get_world_3d()
