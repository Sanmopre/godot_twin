class_name TileBuildings
extends Node
## The buildings of a tileset's detailed districts, one by one: which one is at a place or was hit by a ray, what is known
## about it (name, use, height, floors, year), and whether it stands intact, damaged or collapsed.
##
## The tileset lists them (asset.extras.digital_twin.buildings of its tileset.json: files with "buildings", see
## spain_tileset_generator), with small tilesets of their own for their other states. set_state() leaves the building out of
## the tileset (Cesium3DTileset.hidden_features) and shows the tileset of the state in its place, so shadows, rays, heights,
## light and sensors follow. The two change over in one frame, once the new one has loaded.
##
## A Building is a Dictionary: ref (its key, e.g. an OpenStreetMap id), district, name, use (each "" when not known), height
## (m), levels, year_built (0: not known), state, states (PackedStringArray, what it can be), latitude, longitude, ground, top
## (ellipsoid heights, m).

const INTACT := "intact"
## Tilesets of building states: in this group, with the meta "companion_of" = the tileset they belong to. GeoViews loads
## them for the cameras of that tileset.
const COMPANIONS := &"tileset_companions"
## Settings a state's tileset takes from the tileset.
const _SHARED := [&"maximum_screen_space_error", &"build_ray_data", &"create_physics_meshes", &"generate_missing_normals_smooth",
	&"ignore_khr_materials_unlit", &"light_emission_scale", &"water_material", &"disk_cache_path", &"disk_cache_megabytes",
	&"disk_cache_check_hours"]
const _CELL := 0.002 # degrees, of the search grid

## The list of buildings has been read (or the tileset has none).
signal loaded
## A building was given another state; it shows a moment later (state_shown).
signal state_changed(ref: String, state: String, previous: String)
signal state_shown(ref: String, state: String)
## The tileset of a state was added, or is about to go: for whoever keeps a list of tilesets (e.g. to cast rays).
signal companion_added(companion: Cesium3DTileset)
signal companion_removed(companion: Cesium3DTileset)

@export var tileset: Cesium3DTileset
## A state is shown after this many seconds even if none of its tiles has loaded (it may be out of every view).
@export var longest_wait := 6.0

var is_loaded := false
var _entries := {} # ref -> entry of buildings.json, with "url" added
var _grid := {} # Vector2i cell -> Array of refs
var _states := {} # ref -> state, only of those that are not intact
var _shown := {} # ref -> Cesium3DTileset now in its place
var _changes := {} # ref -> {state, next: Cesium3DTileset or null, since: msec, ready: bool}


func _ready() -> void:
	process_priority = 1000 # after the cameras have updated the tilesets
	_load.call_deferred()


# --- What is known ----------------------------------------------------------------------------------------------------

func count() -> int:
	return _entries.size()


func refs() -> PackedStringArray:
	return PackedStringArray(_entries.keys())


func has_building(ref: String) -> bool:
	return _entries.has(ref)


## A Building (see above), or {} when there is none with this ref.
func get_building(ref: String) -> Dictionary:
	var e: Dictionary = _entries.get(ref, {})
	if e.is_empty():
		return {}
	var box: Array = e.box
	return {"ref": ref, "district": str(e.get("district", "")), "name": str(e.get("name", "")), "use": str(e.get("use", "")),
		"height": float(e.get("height", float(e.top) - float(e.ground))), "levels": int(e.get("levels", 0)),
		"year_built": int(e.get("year_built", 0)), "state": get_state(ref), "states": PackedStringArray([INTACT] + (e.get("states", {}) as Dictionary).keys()),
		"latitude": rad_to_deg((float(box[1]) + float(box[3])) * 0.5), "longitude": rad_to_deg((float(box[0]) + float(box[2])) * 0.5),
		"ground": float(e.ground), "top": float(e.top)}


## The ref of the building that covers a point (degrees), or "".
func building_at(latitude: float, longitude: float) -> String:
	for ref in _grid.get(_cell(longitude, latitude), []):
		if _covers(_entries[ref], longitude, latitude):
			return ref
	return ""


## The refs of the buildings within `radius` metres of a point, nearest first: [{ref, distance}]; 0 inside. With `height` (ellipsoid,
## m), distances are in space, to the block between the ground and the highest roof.
func buildings_near(latitude: float, longitude: float, radius: float, height := NAN) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var north := 111320.0
	var east := north * maxf(cos(deg_to_rad(latitude)), 0.01)
	var a := _cell(longitude - radius / east, latitude - radius / north)
	var b := _cell(longitude + radius / east, latitude + radius / north)
	var seen := {}
	for x in range(a.x, b.x + 1):
		for y in range(a.y, b.y + 1):
			for ref in _grid.get(Vector2i(x, y), []):
				if seen.has(ref):
					continue
				seen[ref] = true
				var e: Dictionary = _entries[ref]
				var d := 0.0 if _covers(e, longitude, latitude) else INF
				for ring: Array in e.outlines:
					if d == 0.0:
						break
					for i in ring.size():
						var p := Vector2((float(ring[i][0]) - longitude) * east, (float(ring[i][1]) - latitude) * north)
						var o: Array = ring[(i + 1) % ring.size()]
						var q := Vector2((float(o[0]) - longitude) * east, (float(o[1]) - latitude) * north)
						d = minf(d, Geometry2D.get_closest_point_to_segment(Vector2.ZERO, p, q).length())
				if is_finite(height):
					d = Vector2(d, maxf(maxf(float(e.ground) - height, height - float(e.top)), 0.0)).length()
				if d <= radius:
					out.append({"ref": ref, "distance": d})
	out.sort_custom(func(p, q): return p.distance < q.distance)
	return out


## The building a ray hit (the result of Cesium3DTileset.raycast), or "".
static func ref_of_hit(hit: Dictionary) -> String:
	return str((hit.get("feature", {}) as Dictionary).get("ref", ""))


## Whether a node belongs to a tileset, or to the tileset of the state of one of its buildings: for whoever changes the materials
## of a tileset (light, sensors).
static func is_part_of(of: Node, node: Node) -> bool:
	if of.is_ancestor_of(node):
		return true
	var parent := node.get_parent()
	while parent != null and not parent is Cesium3DTileset:
		parent = parent.get_parent()
	return parent != null and parent.has_meta(&"companion_of") and parent.get_meta(&"companion_of") == of


# --- States -----------------------------------------------------------------------------------------------------------

func get_state(ref: String) -> String:
	return _states.get(ref, INTACT)


## {ref: state} of the buildings that are not intact.
func get_changed() -> Dictionary:
	return _states.duplicate()


## True while a change of state is still loading.
func is_changing(ref := "") -> bool:
	return not _changes.is_empty() if ref.is_empty() else _changes.has(ref)


## Gives a building another state ("intact", and those of its "states"). Returns "" or what is wrong.
func set_state(ref: String, state: String) -> String:
	if not _entries.has(ref):
		return "no building '%s' in the tileset" % ref
	var states: Dictionary = _entries[ref].get("states", {})
	if state != INTACT and not states.has(state):
		return "building '%s' has no state '%s'" % [ref, state] if not states.is_empty() else "the tileset has no other states for building '%s'" % ref
	var previous := get_state(ref)
	if state == previous:
		return ""
	if state == INTACT:
		_states.erase(ref)
	else:
		_states[ref] = state
	if _changes.has(ref):
		_drop(_changes[ref].next)
	var next: Cesium3DTileset = null
	if state != INTACT:
		next = _companion(ref, state)
	_changes[ref] = {"state": state, "next": next, "since": Time.get_ticks_msec(), "ready": false}
	set_process(true)
	state_changed.emit(ref, state, previous)
	return ""


## Every building intact again.
func reset() -> void:
	for ref in _states.keys():
		set_state(ref, INTACT)


func _process(_delta: float) -> void:
	if _changes.is_empty() or not is_instance_valid(tileset):
		return
	var hidden := {}
	for ref in tileset.hidden_features:
		hidden[ref] = true
	var before := hidden.size()
	var changed := false
	for ref in _changes:
		var c: Dictionary = _changes[ref]
		if not c.ready:
			c.ready = c.next == null or _has_tiles(c.next) or Time.get_ticks_msec() - int(c.since) > longest_wait * 1000.0
			if c.ready and hidden.has(ref) != (c.next != null):
				if c.next != null:
					hidden[ref] = true
				else:
					hidden.erase(ref)
				changed = true
	if changed or hidden.size() != before:
		tileset.hidden_features = PackedStringArray(hidden.keys())
		if tileset.is_hiding_features():
			return
	if tileset.is_hiding_features():
		return # its tiles are being built again; everything changes over when they are
	for ref in _changes.keys():
		var c: Dictionary = _changes[ref]
		if not c.ready:
			continue
		_drop(_shown.get(ref))
		_shown.erase(ref)
		if c.next != null:
			_shown[ref] = c.next
			c.next.visible = true
			companion_added.emit(c.next)
		_changes.erase(ref)
		state_shown.emit(ref, c.state)
		for node in get_tree().get_nodes_in_group(GeoViews.TILE_VIEWS): # BouncedLight: the light around has changed
			if node.has_method(&"refresh"):
				node.call(&"refresh")


func _has_tiles(companion: Cesium3DTileset) -> bool:
	for child in companion.get_children():
		if child is Cesium3DTile:
			return true
	return false


func _companion(ref: String, state: String) -> Cesium3DTileset:
	var c := Cesium3DTileset.new()
	c.name = "%s_%s" % [ref.validate_node_name(), state]
	c.visible = false
	for property in _SHARED:
		c.set(property, tileset.get(property))
	c.enable_frustum_culling = false # few tiles, and they must load wherever the cameras look
	c.set_meta(&"companion_of", tileset)
	c.add_to_group(COMPANIONS)
	c.url = str(_entries[ref].url).path_join(_entries[ref].states[state])
	tileset.get_parent().add_child(c)
	get_tree().call_group(TileNodes.GROUP, &"companion_added", c)
	return c


func _drop(companion: Cesium3DTileset) -> void:
	if is_instance_valid(companion):
		companion_removed.emit(companion)
		companion.queue_free()


# --- The list ---------------------------------------------------------------------------------------------------------

func _load() -> void:
	if tileset == null or tileset.url.strip_edges().is_empty():
		_done()
		return
	var root = await _json(tileset.url)
	var base := tileset.url.get_base_dir()
	var about: Dictionary = {}
	if root is Dictionary:
		about = ((root.get("asset", {}) as Dictionary).get("extras", {}) as Dictionary).get("digital_twin", {})
	for file in about.get("buildings", []):
		var url := base.path_join(str(file))
		var list = await _json(url)
		if list is Dictionary:
			for e in list.get("buildings", []):
				e.url = url.get_base_dir()
				_add(e)
	_done()


func _done() -> void:
	is_loaded = true
	loaded.emit()


func _add(e: Dictionary) -> void:
	var ref := str(e.ref)
	_entries[ref] = e
	var a := _cell(rad_to_deg(float(e.box[0])), rad_to_deg(float(e.box[1])))
	var b := _cell(rad_to_deg(float(e.box[2])), rad_to_deg(float(e.box[3])))
	for x in range(a.x, b.x + 1):
		for y in range(a.y, b.y + 1):
			_grid.get_or_add(Vector2i(x, y), []).append(ref)


## A JSON file, local or from the web; null when it cannot be read.
func _json(url: String) -> Variant:
	if url.begins_with("http://") or url.begins_with("https://"):
		var request := HTTPRequest.new()
		request.use_threads = true
		add_child(request)
		var parsed: Variant = null
		if request.request(url) == OK:
			var answer: Array = await request.request_completed
			if answer[0] == HTTPRequest.RESULT_SUCCESS and answer[1] == 200:
				var body: PackedByteArray = answer[3]
				if body.size() > 2 and body[0] == 0x1f and body[1] == 0x8b: # stored gzipped
					body = body.decompress_dynamic(-1, FileAccess.COMPRESSION_GZIP)
				parsed = JSON.parse_string(body.get_string_from_utf8())
		request.queue_free()
		return parsed
	var path := url.trim_prefix("file:///") if OS.get_name() == "Windows" else url.trim_prefix("file://")
	return JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null


static func _cell(longitude: float, latitude: float) -> Vector2i:
	return Vector2i(floori(longitude / _CELL), floori(latitude / _CELL))


static func _covers(e: Dictionary, longitude: float, latitude: float) -> bool:
	# Metres-sized numbers around the point: Vector2 holds single precision
	for ring: Array in e.outlines:
		var inside := false
		var j := ring.size() - 1
		for i in ring.size():
			var xi := float(ring[i][0]) - longitude
			var yi := float(ring[i][1]) - latitude
			var xj := float(ring[j][0]) - longitude
			var yj := float(ring[j][1]) - latitude
			if (yi > 0.0) != (yj > 0.0) and 0.0 < (xj - xi) * -yi / (yj - yi) + xi:
				inside = not inside
			j = i
		if inside:
			return true
	return false
