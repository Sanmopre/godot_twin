class_name WakeField
extends Node
## Ship wakes on the sea, for Ocean (its material samples them).
##
## Each wake follows a source node (a ship; its -Z is forward) and keeps where it has been: points in ECEF with their
## time, so the wake stays on the sea where the ship passed, also after the ship is gone (`release`). Every frame the
## wakes are drawn as ribbons into a SubViewport covering `extent` metres around the camera (red: foam, green: the
## smooth slick of the turbulent wake), which ocean.gdshader reads like the shore field:
## - the stern's turbulent wake: white churned water fading in about `foam_time`, then a smoother, lighter slick
##   that lasts many minutes (`slick_time`), widening as it ages;
## - the bow waves: foam hugging the hull from the bow, opening into the two Kelvin arms (19.47 degrees either side
##   of the track), fading within `kelvin_time`.
## Both grow with the ship's speed (none when it is stopped). The field moves with the camera in whole pixels (the
## foam does not shimmer) and its frame goes to the shader every frame, before drawing.

## Pixels per side of the field, and metres per side (~3 m pixels; a wake lasts several km, it fades out towards the
## field's edge).
@export var size := 4096
@export var extent := 12000.0
## Move the field when the camera is this far (m) from its centre.
@export var recenter_distance := 1500.0
## Seconds for the white foam of the stern wake, for its slick, and for the bow waves to fade (e-folding).
@export var foam_time := 90.0
@export var slick_time := 600.0
@export var kelvin_time := 25.0
## Points older than this (s) are dropped.
@export var max_age := 1800.0
## Speed (m/s) at which a wake is at its strongest (about 16 knots); slower ships leave less.
@export var full_speed := 8.0
## Faster than this (m/s) the source jumped (placed, teleported): its track so far stays and fades, a new one starts.
@export var jump_speed := 40.0

## Seconds on a clock that several computers share (Ocean.shared_time); NAN: a clock of its own.
var shared_time := NAN

var georeference: CesiumGeoreference
var material: ShaderMaterial

const KELVIN_SLOPE := 0.3536 # tan(19.47 degrees)

class _Wake:
	var source_id := 0
	var length := 100.0
	var beam := 20.0
	var released := false
	## Track: ship centre (ECEF, flattened xyz), its forward and starboard (ECEF unit), time (s), distance along the
	## track (m) and strength (0..1, from the speed) of each point.
	var pos := PackedFloat64Array()
	var fwd := PackedVector3Array()
	var side := PackedVector3Array()
	var time := PackedFloat64Array()
	var along := PackedFloat64Array()
	var strength := PackedFloat32Array()
	## The ship now (not a recorded point yet): same fields.
	var head := {}

	func count() -> int:
		return time.size()

	func drop_front(n: int) -> void:
		pos = pos.slice(n * 3)
		fwd = fwd.slice(n)
		side = side.slice(n)
		time = time.slice(n)
		along = along.slice(n)
		strength = strength.slice(n)


var _wakes := {} # id -> _Wake
var _next_id := 1
var _now := 0.0
var _viewport: SubViewport
var _canvas: MeshInstance2D
var _center := PackedFloat64Array()
var _east := Vector3.ZERO
var _north := Vector3.ZERO
var _shown := false


func _ready() -> void:
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(size, size)
	_viewport.disable_3d = true
	_viewport.transparent_bg = true # clears to 0: no foam
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_viewport)
	_canvas = MeshInstance2D.new()
	var additive := CanvasItemMaterial.new()
	additive.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD # wakes crossing add up
	_canvas.material = additive
	_viewport.add_child(_canvas)
	if material:
		material.set_shader_parameter(&"wake_mask", _viewport.get_texture())
		material.set_shader_parameter(&"wake_extent", extent)
	RenderingServer.frame_pre_draw.connect(_update_uniforms)


func _exit_tree() -> void:
	if RenderingServer.frame_pre_draw.is_connected(_update_uniforms):
		RenderingServer.frame_pre_draw.disconnect(_update_uniforms)
	if material:
		material.set_shader_parameter(&"wake_enabled", false)
		material.set_shader_parameter(&"wake_mask", null)


## Starts a wake behind `source` (-Z forward), a ship `length` long with a waterline `beam` (m). Returns its id.
func add(source: Node3D, length: float, beam: float) -> int:
	var w := _Wake.new()
	w.source_id = source.get_instance_id()
	w.length = maxf(length, 1.0)
	w.beam = maxf(beam, 0.5)
	var id := _next_id
	_next_id += 1
	_wakes[id] = w
	return id


## Another node or size for a wake (the ship's model changed); its track goes on.
func set_source(id: int, source: Node3D, length: float, beam: float) -> void:
	var w: _Wake = _wakes.get(id)
	if w == null:
		return
	w.source_id = source.get_instance_id()
	w.length = maxf(length, 1.0)
	w.beam = maxf(beam, 0.5)


## The ship is gone: its wake stays where it is and fades.
func release(id: int) -> void:
	var w: _Wake = _wakes.get(id)
	if w != null:
		w.released = true


func wake_count() -> int:
	return _wakes.size()


## Points recorded on a wake's track (for tests).
func point_count(id: int) -> int:
	var w: _Wake = _wakes.get(id)
	return w.count() if w != null else 0


## Foam (x) and slick (y) at an ECEF point, read back from the GPU (slow: for tests and tools). Vector2(-1, -1)
## outside the field or before the first drawing.
func sample_at_ecef(ecef: PackedFloat64Array) -> Vector2:
	if _center.is_empty() or not _shown:
		return Vector2(-1, -1)
	var d := Vector3(ecef[0] - _center[0], ecef[1] - _center[1], ecef[2] - _center[2])
	var px := Vector2(d.dot(_east), -d.dot(_north)) * (size / extent) + Vector2(size, size) * 0.5
	if px.x < 0 or px.y < 0 or px.x >= size or px.y >= size:
		return Vector2(-1, -1)
	var c := _viewport.get_texture().get_image().get_pixelv(Vector2i(px))
	return Vector2(c.r, c.g)


func _process(delta: float) -> void:
	if georeference == null or material == null:
		return
	if is_nan(shared_time):
		_now += delta
	else:
		if absf(shared_time - _now) > 5.0: # onto the shared clock: the tracks so far keep their age
			for id in _wakes:
				var track: _Wake = _wakes[id]
				for i in track.count():
					track.time[i] += shared_time - _now
		_now = shared_time
	var to_ecef := georeference.get_tx_ecef_to_engine().basis.inverse()
	var o := _origin()
	for id in _wakes.keys():
		var w: _Wake = _wakes[id]
		var source := instance_from_id(w.source_id) as Node3D if not w.released else null
		if source == null or not is_instance_valid(source) or not source.is_inside_tree():
			w.released = true
			w.head = {}
		else:
			_track(w, source, to_ecef, o)
		var old := 0
		while old < w.count() and _now - w.time[old] > max_age:
			old += 1
		if old > 0:
			w.drop_front(old)
		if w.released and w.count() == 0:
			_wakes.erase(id)
	_draw_wakes(o)


## Follows the ship: its position now (the head), and a new point every few metres or seconds.
func _track(w: _Wake, source: Node3D, to_ecef: Basis, o: PackedFloat64Array) -> void:
	var p := to_ecef * source.global_position
	var c := PackedFloat64Array([o[0] + p.x, o[1] + p.y, o[2] + p.z])
	var up := Vector3(c[0], c[1], c[2]).normalized() # good enough for a horizontal direction
	var f := to_ecef * -source.global_basis.z
	f = (f - up * f.dot(up)).normalized()
	var n := w.count()
	if n > 0:
		var moved := Vector3(c[0] - w.pos[n * 3 - 3], c[1] - w.pos[n * 3 - 2], c[2] - w.pos[n * 3 - 1]).length()
		if moved > jump_speed * maxf(_now - w.time[n - 1], 0.25):
			_split(w)
			n = 0
	var along := 0.0
	var speed := 0.0
	if n > 0:
		var last := Vector3(c[0] - w.pos[n * 3 - 3], c[1] - w.pos[n * 3 - 2], c[2] - w.pos[n * 3 - 1])
		along = w.along[n - 1] + last.length()
		var dt := _now - w.time[n - 1]
		speed = last.length() / dt if dt > 0.05 else (w.head.get("speed", 0.0) if not w.head.is_empty() else 0.0)
	var strength := clampf(speed / full_speed, 0.0, 1.0)
	w.head = {"pos": c, "fwd": f, "side": f.cross(up), "time": _now, "along": along, "strength": strength,
			"speed": speed}
	var spacing := clampf(w.beam * 0.25, 2.0, 15.0)
	if n == 0 or along - w.along[n - 1] >= spacing or _now - w.time[n - 1] >= 2.0:
		w.pos.append_array(c)
		w.fwd.append(f)
		w.side.append(f.cross(up))
		w.time.append(_now)
		w.along.append(along)
		w.strength.append(strength)


## Leaves a wake's track so far on the sea as a wake of its own (released) and starts the wake again.
func _split(w: _Wake) -> void:
	var gone := _Wake.new()
	gone.length = w.length
	gone.beam = w.beam
	gone.released = true
	gone.pos = w.pos
	gone.fwd = w.fwd
	gone.side = w.side
	gone.time = w.time
	gone.along = w.along
	gone.strength = w.strength
	_wakes[_next_id] = gone
	_next_id += 1
	w.pos = PackedFloat64Array()
	w.fwd = PackedVector3Array()
	w.side = PackedVector3Array()
	w.time = PackedFloat64Array()
	w.along = PackedFloat64Array()
	w.strength = PackedFloat32Array()
	w.head = {}


# -------------------------------------------------------------------------------------------------
# Drawing

func _draw_wakes(o: PackedFloat64Array) -> void:
	var any := false
	for id in _wakes:
		if (_wakes[id] as _Wake).count() > 0:
			any = true
			break
	if not any:
		if _shown:
			_shown = false
			_canvas.mesh = null
			material.set_shader_parameter(&"wake_enabled", false)
			_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		return
	_move_field(o)
	var verts := PackedVector2Array()
	var colors := PackedColorArray()
	for id in _wakes:
		_draw_wake(_wakes[id], verts, colors)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	if not verts.is_empty():
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_canvas.mesh = mesh
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	if not _shown:
		_shown = true
		material.set_shader_parameter(&"wake_enabled", true)


## Keeps the field around the camera, moving it in whole pixels of its grid.
func _move_field(o: PackedFloat64Array) -> void:
	if not _center.is_empty():
		var d := Vector3(o[0] - _center[0], o[1] - _center[1], o[2] - _center[2])
		if d.length() < recenter_distance:
			return
		var px := extent / size
		var up := _east.cross(_north)
		var off := _east * (roundf(d.dot(_east) / px) * px) + _north * (roundf(d.dot(_north) / px) * px) + up * d.dot(up)
		o = PackedFloat64Array([_center[0] + off.x, _center[1] + off.y, _center[2] + off.z])
	_center = o
	var frame := ShoreField._enu_at(o)
	_east = frame[0]
	_north = frame[1]


## A wake's ribbons: the stern wake along the whole track, the two bow-wave arms along its recent part.
func _draw_wake(w: _Wake, verts: PackedVector2Array, colors: PackedColorArray) -> void:
	var n := w.count()
	var samples: Array[Dictionary] = []
	for i in n:
		samples.append({"pos": PackedFloat64Array([w.pos[i * 3], w.pos[i * 3 + 1], w.pos[i * 3 + 2]]),
				"fwd": w.fwd[i], "side": w.side[i], "time": w.time[i], "along": w.along[i], "strength": w.strength[i]})
	if not w.head.is_empty():
		samples.append(w.head)
	if samples.size() < 2:
		return
	var front: Dictionary = samples[-1]
	var half := w.length * 0.5
	# Stern wake: from the stern of each past position, centre (x) foam and slick, fading to nothing at its edges
	var wake := []
	for s in samples:
		var age: float = _now - s.time
		var behind: float = front.along - s.along
		var width: float = w.beam * (0.85 + 0.25 * pow(maxf(behind + age, 0.0) / w.beam, 0.45))
		var st: float = s.strength
		var foam := st * exp(-age / foam_time) * (0.75 + 0.25 * exp(-age / 6.0))
		var slick := st * exp(-age / slick_time)
		wake.append([_at(s.pos, (s.fwd as Vector3) * -half), s.side, width * 0.5, foam, slick])
	_ribbon(wake, verts, colors)
	# Bow waves: from the bow of each recent position, out to either side as the ship moves on (Kelvin arms); along
	# the hull at first
	for side_sign in [-1.0, 1.0]:
		var arm := []
		for s in samples:
			var age: float = _now - s.time
			if age > kelvin_time * 4.0:
				continue
			var behind: float = front.along - s.along
			var out := w.beam * 0.5 * smoothstep(0.0, 0.3 * w.length, behind) + KELVIN_SLOPE * behind
			var foam: float = s.strength * exp(-age / kelvin_time) * exp(-behind / (5.0 * w.length)) * 0.9
			var bow := _at(s.pos, (s.fwd as Vector3) * (half * 0.9))
			arm.append([_offset(bow, (s.side as Vector3) * (side_sign * out)), s.side, w.beam * 0.08 + 0.03 * behind,
					foam, 0.0])
		_ribbon(arm, verts, colors)


## Triangles of a ribbon: each item [centre (field pixels), side (ECEF), half width (m), foam, slick]; three
## vertices across, the colour (foam, slick) on the centre line only.
func _ribbon(items: Array, verts: PackedVector2Array, colors: PackedColorArray) -> void:
	if items.size() < 2:
		return
	var scale := size / extent
	var rows := []
	for it in items:
		var c: Vector2 = it[0]
		var s: Vector3 = it[1]
		var across := Vector2(s.dot(_east), -s.dot(_north)).normalized() * (float(it[2]) * scale)
		var col := Color(float(it[3]), float(it[4]), 0.0, 1.0)
		var edge := Color(col.r, col.g, 0.0, 0.0)
		rows.append([c - across, c, c + across, edge, col])
	for i in rows.size() - 1:
		var a: Array = rows[i]
		var b: Array = rows[i + 1]
		for k in 2:
			var ca: Color = a[3] if k == 0 else a[4]
			var ca2: Color = a[4] if k == 0 else a[3]
			var cb: Color = b[3] if k == 0 else b[4]
			var cb2: Color = b[4] if k == 0 else b[3]
			verts.append_array([a[k], a[k + 1], b[k + 1], a[k], b[k + 1], b[k]])
			colors.append_array([ca, ca2, cb2, ca, cb2, cb])


## An ECEF point plus an offset (m, ECEF), in field pixels.
func _at(p: PackedFloat64Array, offset: Vector3) -> Vector2:
	var d := Vector3(p[0] - _center[0], p[1] - _center[1], p[2] - _center[2]) + offset
	return Vector2(d.dot(_east), -d.dot(_north)) * (size / extent) + Vector2(size, size) * 0.5


## A field pixel moved by an offset (m, ECEF).
func _offset(px: Vector2, offset: Vector3) -> Vector2:
	return px + Vector2(offset.dot(_east), -offset.dot(_north)) * (size / extent)


func _origin() -> PackedFloat64Array:
	return PackedFloat64Array([georeference.get_ecef_x(), georeference.get_ecef_y(), georeference.get_ecef_z()])


## Before drawing, after every node has moved (floating origin): the field's frame in engine space.
func _update_uniforms() -> void:
	if not _shown or georeference == null or material == null:
		return
	var basis := georeference.get_tx_ecef_to_engine().basis
	var o := _origin()
	material.set_shader_parameter(&"wake_center", basis * Vector3(_center[0] - o[0], _center[1] - o[1], _center[2] - o[2]))
	material.set_shader_parameter(&"wake_east", (basis * _east).normalized())
	material.set_shader_parameter(&"wake_north", (basis * _north).normalized())
