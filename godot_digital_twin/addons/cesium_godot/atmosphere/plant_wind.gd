class_name PlantWind
extends Node
## Trees and crops of the tiles move in the wind of an Atmosphere (wind_speed, wind_direction): trunks lean and swing, boughs
## rise and fall, leaves flutter, gusts run over the fields.
##
## - The tile loader says which surfaces are plants and where each of them stands (material meta "plant", CUSTOM1), also for
##   tilesets made before there was wind. The materials keep their StandardMaterial3D; the shader behind them gets the lines
##   that move the vertices (TileMaterials), so shadows and depth follow. The infrared twins of Iris use the same lines.
## - Everything is a function of the time and the place on the Earth: with `shared_time` all computers that show a scene draw
##   the same movement, and it does not jump when the origin moves.
## - Not moved: the pictures of trees from about 170 m on, hedges and potted plants. Rays, line of sight and the collision
##   shapes know the plants at rest.

const Shaders := preload("plant_wind_shaders.gd")
const SurfaceShader := preload("surface_shader.gd")

@export var atmosphere: Atmosphere
@export var georeference: Node3D
## The tileset whose plants move.
@export var tileset: Node3D
@export var enabled := true:
	set(value):
		enabled = value
		if _tile_materials != null:
			_tile_materials.update()
## Wind (m/s) in the plants when the Atmosphere has less: air is seldom quite still. 0: only the Atmosphere's.
@export_range(0.0, 10.0, 0.1, "suffix:m/s") var breeze := 2.0
## How much the plants move, compared with what is natural for the wind.
@export_range(0.0, 3.0, 0.05) var strength := 1.0
## Seconds in which the plants follow a change of the wind.
@export_range(0.0, 30.0, 0.1, "suffix:s") var easing := 3.0

## Seconds on a clock that several computers share, set every frame before this node's _process. NAN: a clock of its own.
var shared_time := NAN

var _tile_materials: TileMaterials
var _time := 0.0
var _wind := Vector2.INF # towards east (x) and north (y), as the plants feel it now
static var _globals_added := false


func _ready() -> void:
	add_to_group(&"plant_wind")
	process_priority = 128 # after GeoViews (50) and the Atmosphere (110)
	if atmosphere == null:
		atmosphere = get_tree().get_first_node_in_group(&"atmosphere") as Atmosphere
	register_globals()
	_tile_materials = TileMaterials.share(self, tileset, -10)


func _exit_tree() -> void:
	if is_instance_valid(_tile_materials):
		_tile_materials.leave(self)
	_tile_materials = null
	RenderingServer.global_shader_parameter_set(&"plant_wind", Vector4.ZERO)


## The global uniforms, for every shader that draws plants (also without this node: no wind).
static func register_globals() -> void:
	if _globals_added:
		return
	_globals_added = true
	GroundWeather.register_globals() # its noise
	for key in Shaders.GLOBALS:
		var value: Variant = Vector4.ZERO
		match Shaders.GLOBALS[key]:
			RenderingServer.GLOBAL_VAR_TYPE_MAT4: value = Projection.IDENTITY
			RenderingServer.GLOBAL_VAR_TYPE_SAMPLER3D: value = GroundWeather.noise_texture().get_rid()
		RenderingServer.global_shader_parameter_add(key, Shaders.GLOBALS[key], value)


## The wind that the plants are to follow, towards east (x) and north (y), m/s.
func wanted_wind() -> Vector2:
	var speed := atmosphere.wind_speed if atmosphere != null else 0.0
	var from := deg_to_rad(atmosphere.wind_direction if atmosphere != null else 0.0)
	return -Vector2(sin(from), cos(from)) * maxf(speed, breeze) * strength


func _process(delta: float) -> void:
	if not is_nan(shared_time):
		delta = clampf(shared_time - _time, 0.0, 1.0)
		_time = shared_time
	else:
		_time += delta
	var wanted := wanted_wind()
	if not _wind.is_finite() or easing <= 0.0:
		_wind = wanted
	else:
		_wind = wanted + (_wind - wanted) * exp(-3.0 * delta / easing)
	var values := uniforms(_wind if enabled else Vector2.ZERO, _time)
	for key in values:
		RenderingServer.global_shader_parameter_set(key, values[key])


## The uniforms for a wind (towards east and north, m/s) at a time (s).
func uniforms(wind: Vector2, time: float) -> Dictionary:
	var speed := wind.length()
	var to := wind / speed if speed > 0.01 else Vector2(0.0, -1.0)
	var turn: Basis = georeference.get_tx_ecef_to_engine().basis.orthonormalized() if georeference != null else Basis.IDENTITY
	var here: PackedFloat64Array = PackedFloat64Array([georeference.get(&"ecefX"), georeference.get(&"ecefY"), georeference.get(&"ecefZ")]) \
			if georeference != null else PackedFloat64Array([0.0, 0.0, 0.0])
	var to_earth: Basis = turn.inverse()
	var swing := Vector4()
	for i in 4:
		swing[i] = fposmod(time * Shaders.SWINGS[i], 1.0) * TAU
	# The gusts travel along the two of eight directions next to the wind's: their way does not jump when the wind turns
	var eighth := fposmod(to.angle(), TAU) / (TAU / 8.0)
	return {
		&"plant_wind": Vector4(to.x, 0.0, -to.y, speed),
		&"plant_wind_swing": swing,
		&"plant_wind_earth": Projection(Transform3D(to_earth, Vector3(fposmod(here[0], Shaders.WRAP),
				fposmod(here[1], Shaders.WRAP), fposmod(here[2], Shaders.WRAP)))),
		&"plant_wind_gusts_a": _travelled(to_earth, floorf(eighth), time, 0.0),
		&"plant_wind_gusts_b": _travelled(to_earth, floorf(eighth) + 1.0, time, smoothstep(0.0, 1.0, eighth - floorf(eighth))),
	}


func _travelled(to_earth: Basis, eighth: float, time: float, share: float) -> Vector4:
	var angle := fposmod(eighth, 8.0) * TAU / 8.0
	var way := to_earth * Vector3(cos(angle), 0.0, -sin(angle))
	var far := time * Shaders.GUSTS
	return Vector4(fposmod(way.x * far, Shaders.WRAP), fposmod(way.y * far, Shaders.WRAP), fposmod(way.z * far, Shaders.WRAP), share)


# --- Materials: what TileMaterials asks ----------------------------------------------------

func patches_materials() -> bool:
	return enabled


func material_key(m: BaseMaterial3D) -> String:
	return ["", "wood", "leaves"][clampi(int(m.get_meta(&"plant", 0)), 0, 2)]


func material_lines(_kind: SurfaceShader.Kind, key: String) -> SurfaceShader.Lines:
	return Shaders.lines(key == "leaves") if key != "" else null


func material_patched(_m: BaseMaterial3D) -> void:
	pass
