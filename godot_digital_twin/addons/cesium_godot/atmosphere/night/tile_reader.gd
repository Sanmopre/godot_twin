extends RefCounted
## What the lights at night need to know of the tiles. The loader works it out while it loads them and leaves it in the
## metadata of meshes, batches and pictures (Loader/TileNightData.h): reading those back from the graphics card, as is done
## here for others, stops the frame.

const METRES := 6 # numbers for a piece


## The mesh of a node as its tile has it, also while an area has put a dark copy in its place.
static func mesh_of(node: Node) -> Mesh:
	if node.has_meta(&"lit_mesh"):
		return node.get_meta(&"lit_mesh")
	if node is MultiMeshInstance3D:
		return (node as MultiMeshInstance3D).multimesh.mesh if (node as MultiMeshInstance3D).multimesh != null else null
	return (node as MeshInstance3D).mesh if node is MeshInstance3D else null


## Where the instances of a batch are.
static func places_of(instances: MultiMesh) -> Array[Transform3D]:
	var places: Array[Transform3D] = []
	var known: PackedFloat32Array = instances.get_meta(&"transforms", PackedFloat32Array())
	for i in instances.instance_count:
		if known.size() < (i + 1) * 12:
			places.append(instances.get_instance_transform(i))
			continue
		var n := i * 12 # three rows of four
		places.append(Transform3D(Vector3(known[n], known[n + 4], known[n + 8]), Vector3(known[n + 1], known[n + 5], known[n + 9]),
				Vector3(known[n + 2], known[n + 6], known[n + 10]), Vector3(known[n + 3], known[n + 7], known[n + 11])))
	return places


## The pieces of a surface made of lamps: {bounds: AABB, pieces: [middle, size (x, up, z)] of each}.
static func lamps_of(mesh: Mesh, surface: int, up: Vector3) -> Dictionary:
	var known: Dictionary = mesh.get_meta(&"lamps", {}).get(surface, {})
	if known.is_empty():
		var arrays := mesh.surface_get_arrays(surface)
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		known = Cesium3DTileset.find_lamps(arrays[Mesh.ARRAY_VERTEX], indices, up)
	var numbers: PackedFloat32Array = known.pieces
	var pieces := []
	for i in range(0, numbers.size(), METRES):
		pieces.append([Vector3(numbers[i], numbers[i + 1], numbers[i + 2]), Vector3(numbers[i + 3], numbers[i + 4], numbers[i + 5])])
	return {"bounds": known.bounds, "pieces": pieces}


## The lamps of a surface of light points: {positions, normals (the way they face)}.
static func points_of(mesh: Mesh, surface: int) -> Dictionary:
	var known: Dictionary = mesh.get_meta(&"light_points", {}).get(surface, {})
	if not known.is_empty():
		return known
	var arrays := mesh.surface_get_arrays(surface)
	var positions := PackedVector3Array()
	var normals := PackedVector3Array()
	for i in range(0, (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), 4): # four corners each
		positions.append(arrays[Mesh.ARRAY_VERTEX][i])
		normals.append(arrays[Mesh.ARRAY_NORMAL][i])
	return {"positions": positions, "normals": normals}


## The window panes in the picture of a facade: {share: of the picture, mask: Texture2D or null}.
static func glass_of(picture: Texture2D) -> Dictionary:
	if not picture.has_meta(&"glass_share"):
		var glass := Cesium3DTileset.find_glass(picture.get_image())
		picture.set_meta(&"glass_share", glass.share)
		if glass.mask != null:
			picture.set_meta(&"glass_mask", ImageTexture.create_from_image(glass.mask))
	return {"share": picture.get_meta(&"glass_share"), "mask": picture.get_meta(&"glass_mask") if picture.has_meta(&"glass_mask") else null}
