extends RefCounted
## Writes small tilesets for the tests: hilly ground in tiles, each with a map of land-cover classes, near Denver.

const LATITUDE := 39.7392
const LONGITUDE := -104.9903
const GROUND := 1800.0
const SIDE := 100.0 # of a tile (m)
const SAND := 10
const GRASS := 7


## `across` x `across` tiles into `folder` (user://...), which stand `lift` metres higher than usual. Returns the path of its
## tileset.json. The western third of every tile is sand.
static func ground(folder: String, across: int, lift := 0.0) -> String:
	DirAccess.make_dir_recursive_absolute(folder)
	var classes := Image.create(48, 48, false, Image.FORMAT_L8)
	classes.fill(Color8(GRASS, GRASS, GRASS))
	classes.fill_rect(Rect2i(0, 0, 16, 48), Color8(SAND, SAND, SAND))
	var picture := "classes.png" # one file for all tiles
	classes.save_png(folder.path_join(picture))
	var children := []
	var half := across * SIDE * 0.5
	for j in across:
		for i in across:
			var corner := Vector2(i * SIDE - half, j * SIDE - half) # east, north
			var file := "tile_%d_%d.gltf" % [i, j]
			_write(folder.path_join(file), _tile(corner, picture))
			children.append({"boundingVolume": {"box": [corner.x + SIDE / 2, corner.y + SIDE / 2, 0, SIDE / 2, 0, 0, 0, SIDE / 2, 0, 0, 0, 12]},
				"geometricError": 0, "content": {"uri": file}})
	var lat := deg_to_rad(LATITUDE)
	var lon := deg_to_rad(LONGITUDE)
	var at := CesiumGeoreference.lla_to_ecef(LATITUDE, LONGITUDE, GROUND + lift)
	_write(folder.path_join("tileset.json"), {"asset": {"version": "1.1"}, "geometricError": 5000, "root": {"transform": [
		-sin(lon), cos(lon), 0, 0, -sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat), 0,
		cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat), 0, at[0], at[1], at[2], 1],
		"boundingVolume": {"box": [0, 0, 0, half, 0, 0, 0, half, 0, 0, 0, 12]}, "geometricError": 4000, "refine": "REPLACE", "children": children}})
	return ProjectSettings.globalize_path(folder.path_join("tileset.json"))


## The height of the ground (m above GROUND + lift).
static func height_at(east: float, north: float) -> float:
	return 4.0 * sin(east * 0.05) + 3.0 * cos(north * 0.07)


static func _tile(corner: Vector2, picture: String) -> Dictionary:
	const CELLS := 24
	var points := PackedVector3Array()
	var uvs := PackedVector2Array()
	var triangles := PackedInt32Array()
	var low := Vector3.ONE * 1e9
	var high := -low
	for j in CELLS + 1:
		for i in CELLS + 1:
			var uv := Vector2(i, j) / CELLS
			var place := corner + uv * SIDE
			var p := Vector3(place.x, height_at(place.x, place.y), -place.y) # glTF: Y up, -Z north
			points.append(p)
			uvs.append(uv)
			low = low.min(p)
			high = high.max(p)
			if i < CELLS and j < CELLS:
				var n := j * (CELLS + 1) + i
				triangles.append_array([n, n + 1, n + CELLS + 2, n, n + CELLS + 2, n + CELLS + 1])
	var data := points.to_byte_array()
	var views := [{"buffer": 0, "byteOffset": 0, "byteLength": data.size()}]
	views.append({"buffer": 0, "byteOffset": data.size(), "byteLength": uvs.size() * 8})
	data.append_array(uvs.to_byte_array())
	views.append({"buffer": 0, "byteOffset": data.size(), "byteLength": triangles.size() * 4})
	data.append_array(triangles.to_byte_array())
	return {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
		"meshes": [{"primitives": [{"attributes": {"POSITION": 0, "TEXCOORD_0": 1}, "indices": 2, "material": 0}]}],
		"materials": [{"pbrMetallicRoughness": {"baseColorFactor": [0.5, 0.6, 0.4, 1]}, "extras": {"surface_material": "ground", "landcover_class_texture": 0}}],
		"textures": [{"source": 0}], "images": [{"uri": picture}],
		"accessors": [{"bufferView": 0, "componentType": 5126, "count": points.size(), "type": "VEC3", "min": [low.x, low.y, low.z], "max": [high.x, high.y, high.z]},
			{"bufferView": 1, "componentType": 5126, "count": uvs.size(), "type": "VEC2"},
			{"bufferView": 2, "componentType": 5125, "count": triangles.size(), "type": "SCALAR"}],
		"bufferViews": views, "buffers": [{"byteLength": data.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(data)}]}


static func _write(path: String, content: Dictionary) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()
