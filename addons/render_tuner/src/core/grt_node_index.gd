class_name GRTNodeIndex
extends RefCounted
## The few nodes GRT resolves its targets from, kept current by tree events so
## Core never searches the game's tree. A large game holds 100k+ nodes, nearly
## all irrelevant to rendering setup; walking them (find_children also walks
## each node's script chain) costs hundreds of milliseconds.
##
## The autoload seeds the index with ONE walk at startup — the boot scene is
## already in the tree when autoloads become ready — and from then on feeds it
## from SceneTree.node_added / node_removed. The per-node cost of an event is a
## handful of `is` checks.
##
## Indexed: cameras, WorldEnvironments, directional lights, SubViewports,
## CanvasLayers, VoxelGIs, reflection probes, and nodes of any class an integration asked to be bound to
## (by native class or global script class name, e.g. "Sky3D").

var cameras: Array[Camera3D] = []
var environments: Array[WorldEnvironment] = []
var lights: Array[DirectionalLight3D] = []
var subviewports: Array[SubViewport] = []
var canvas_layers: Array[CanvasLayer] = []
var voxel_gis: Array[VoxelGI] = []
var reflection_probes: Array[ReflectionProbe] = []
## Native class -> which list it goes in. Lookup is one get_class() call plus
## one hash probe per added node: node_added fires for every node a level
## loads, so a chain of `is` checks per node is measurably slower. Native
## subclasses are listed explicitly (get_class() returns the exact class).
const _KINDS: Dictionary = {
	&"Camera3D": 0, &"XRCamera3D": 0,
	&"WorldEnvironment": 1,
	&"DirectionalLight3D": 2,
	&"SubViewport": 3,
	&"CanvasLayer": 4, &"ParallaxBackground": 4,
	&"VoxelGI": 5,
	&"ReflectionProbe": 6,
}

## Native class name -> true for every class add()/remove() care about: the
## _KINDS classes plus watched classes' native bases. The event handler probes
## this first, so an irrelevant node costs one get_class() and one has().
var candidates: Dictionary = _KINDS.duplicate()

## Class name -> Array[Node] of indexed instances.
var _by_class: Dictionary = {}
## Native base class -> watched class names whose instances derive from it
## (a script class like Sky3D is only checked on its native base's nodes).
var _watch_bases: Dictionary = {}


## One walk over `root` (used once, at startup). Iterates children directly:
## no name pattern matching, no script-class lookups for unwatched types.
func seed(root: Node) -> void:
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		add(node)
		stack.append_array(node.get_children())


## Starts indexing instances of `class_name_str` (native or global script
## class). Existing instances are found by the next seed or by events, so
## watch before seeding.
func watch_class(class_name_str: String) -> void:
	if _by_class.has(class_name_str):
		return
	_by_class[class_name_str] = []
	var base: StringName = native_base_of(class_name_str)
	if base.is_empty():
		return
	if not _watch_bases.has(base):
		_watch_bases[base] = []
	_watch_bases[base].append(class_name_str)
	candidates[base] = true


## Indexes `node` if relevant. Returns true when it was.
func add(node: Node) -> bool:
	var native: StringName = node.get_class()
	if not candidates.has(native):
		return false
	var kind: int = _KINDS.get(native, -1)
	match kind:
		0: _append(cameras, node)
		1: _append(environments, node)
		2: _append(lights, node)
		3: _append(subviewports, node)
		4: _append(canvas_layers, node)
		5: _append(voxel_gis, node)
		6: _append(reflection_probes, node)
	var relevant: bool = kind >= 0
	if _watch_bases.has(native):
		for class_name_str: String in _watch_bases[native]:
			if is_instance_of_class(node, class_name_str):
				_append(_by_class[class_name_str], node)
				relevant = true
	return relevant


## Drops `node` from the index. Returns true when it was indexed.
func remove(node: Node) -> bool:
	var native: StringName = node.get_class()
	if not candidates.has(native):
		return false
	var kind: int = _KINDS.get(native, -1)
	match kind:
		0: cameras.erase(node)
		1: environments.erase(node)
		2: lights.erase(node)
		3: subviewports.erase(node)
		4: canvas_layers.erase(node)
		5: voxel_gis.erase(node)
		6: reflection_probes.erase(node)
	var relevant: bool = kind >= 0
	if _watch_bases.has(native):
		for class_name_str: String in _watch_bases[native]:
			var list: Array = _by_class[class_name_str]
			if list.has(node):
				list.erase(node)
				relevant = true
	return relevant


## Indexed instances of a watched class.
func instances_of(class_name_str: String) -> Array:
	return _by_class.get(class_name_str, [])


## True when `node` is `class_name_str` natively or through its script chain
## (a GDScript `class_name`, including inherited script classes).
static func is_instance_of_class(node: Object, class_name_str: String) -> bool:
	if ClassDB.class_exists(class_name_str):
		return node.is_class(class_name_str)
	var script: Script = node.get_script()
	while script != null:
		if script.get_global_name() == class_name_str:
			return true
		script = script.get_base_script()
	return false


## Indexes existing instances of a watched class without walking the tree
## when its native base is one the index already tracks (Sky3D is a
## WorldEnvironment); otherwise walks `fallback_root` once. For integrations
## registered after the startup seed.
func adopt_existing(class_name_str: String, fallback_root: Node) -> void:
	var base: StringName = native_base_of(class_name_str)
	var known: Array = []
	match int(_KINDS.get(base, -1)):
		0: known = cameras
		1: known = environments
		2: known = lights
		3: known = subviewports
		4: known = canvas_layers
		5: known = voxel_gis
		6: known = reflection_probes
		_:
			if fallback_root != null:
				var stack: Array[Node] = [fallback_root]
				while not stack.is_empty():
					var node: Node = stack.pop_back()
					known.append(node)
					stack.append_array(node.get_children())
	for node: Node in known:
		if is_instance_valid(node) and is_instance_of_class(node, class_name_str):
			_append(_by_class[class_name_str], node)


## The global script declaring `class_name_str`, or null (native classes and
## unknown names).
static func script_of(class_name_str: String) -> Script:
	for info: Dictionary in ProjectSettings.get_global_class_list():
		if String(info["class"]) == class_name_str:
			return load(info["path"])
	return null


## The native class instances of `class_name_str` are built on: the class
## itself when native, else the script class's native base ("Sky3D" ->
## "WorldEnvironment"). Empty when the class is unknown.
static func native_base_of(class_name_str: String) -> StringName:
	if ClassDB.class_exists(class_name_str):
		return StringName(class_name_str)
	var script: Script = script_of(class_name_str)
	return script.get_instance_base_type() if script != null else &""


static func _append(list: Array, node: Node) -> void:
	if not list.has(node):
		list.append(node)
