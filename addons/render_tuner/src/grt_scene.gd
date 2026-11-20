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
## current scene, so callers scan the whole tree.
static func find_lights(root: Node) -> Array[DirectionalLight3D]:
	var out: Array[DirectionalLight3D] = []
	if root == null:
		return out
	for node: Node in root.find_children("*", "DirectionalLight3D", true, false):
		var light := node as DirectionalLight3D
		if light != null:
			out.append(light)
	return out


static func find_camera(root: Node) -> Camera3D:
	if root == null:
		return null
	var viewport: Viewport = root.get_viewport()
	return viewport.get_camera_3d() if viewport != null else null


## The environment, resolved in tiers: the level root's own WorldEnvironment
## first; then anywhere in the tree (a host may keep its Sky3D outside the
## scene — at the viewport level, in a SubViewport…); and finally the level's
## own world as a fallback. A session's own viewport is used only as a last
## resort, because a SubViewport-hosted game renders a different world than the
## root one.
static func resolve_environment(level_root: Node, tree_root: Node) -> Environment:
	var env: Environment = null
	if level_root != null and is_instance_valid(level_root):
		env = find_environment(level_root)
	if env == null and tree_root != null:
		env = find_environment(tree_root)
	if env == null and level_root != null and is_instance_valid(level_root):
		env = find_environment(level_root.get_viewport())
	return env


## The sun, resolved in the same tiers as the environment: the level root
## first, then anywhere in the tree (the host may rebuild its lighting outside
## the level root).
static func resolve_sun(level_root: Node, tree_root: Node) -> DirectionalLight3D:
	if level_root != null and is_instance_valid(level_root):
		var scene_sun: DirectionalLight3D = find_sun(level_root)
		if scene_sun != null:
			return scene_sun
	if tree_root == null:
		return null
	for node: Node in tree_root.find_children("*", "DirectionalLight3D", true, false):
		var light := node as DirectionalLight3D
		if light != null:
			return light
	return null


## Re-reads the host view. `camera_override` is the session's own camera while
## a session owns the view; otherwise the live viewport camera is used. Returns
## true when any resolved reference changed.
func resolve(level: Node, tree_root: Node, camera_override: Camera3D = null) -> bool:
	var new_level: Node = level if is_instance_valid(level) else null
	var new_environment: Environment = resolve_environment(new_level, tree_root)
	var new_sun: DirectionalLight3D = resolve_sun(new_level, tree_root)
	var new_lights: Array[DirectionalLight3D] = find_lights(tree_root)
	var new_camera: Camera3D = find_camera(tree_root)
	if is_instance_valid(camera_override):
		new_camera = camera_override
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
