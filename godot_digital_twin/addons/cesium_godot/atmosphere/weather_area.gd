class_name WeatherArea
extends Resource
## The weather of one place (Atmosphere.areas): a storm over a town, fog in a valley, a mountain range under snow. Inside it
## counts what it tells; what it leaves open is as in the rest of the scene. From outside it is seen as a whole: its clouds,
## the curtain of rain or snow below them, its fog and the white ground.
##
## The area is a circle (an ellipse) or a rectangle along the parallels and meridians. Its weather fades in over `edge`
## metres inwards from its border.

## Precipitation of an area that says nothing about it: the scene's.
const AS_THE_SCENE := -1
const METRES_PER_DEGREE := 111320.0

@export var latitude := 0.0
@export var longitude := 0.0
## Half its size to the east (x) and to the north (y), in metres: for a circle twice the radius.
@export var half_size := Vector2(10000.0, 10000.0)
## A circle or an ellipse; off: a rectangle.
@export var is_round := true
## Width of the border over which its weather begins (m).
@export var edge := 2000.0

@export_group("Air")
## Its own clouds take the place of the scene's (not of the scene's cirrus); an empty list is a hole in the clouds.
@export var own_clouds := false
@export var clouds: Array[CloudLayer] = []
## Precipitation.Type, or AS_THE_SCENE.
@export var precipitation := AS_THE_SCENE
@export_range(0.0, 1.0) var precipitation_intensity := 0.7
## Height up to which it rains or snows, and up to which `visibility` counts (m above the ellipsoid).
@export var rain_top := 3000.0
## Wind that carries the precipitation (m/s; below 0: the scene's), and where it comes from (degrees).
@export var wind_speed := -1.0
@export var wind_direction := 0.0
## Visibility below rain_top (m; 0: what the rain and the scene leave).
@export var visibility := 0.0
## Fog between two heights (m above the ellipsoid) with this visibility (m; 0: none).
@export var fog_visibility := 0.0
@export var fog_base := 0.0
@export var fog_top := 0.0

@export_group("Ground")
## As in GroundWeather: from 0 on a fixed value; -1: the rain and the snow of the area decide.
@export var fixed_wetness := -1.0
@export var fixed_puddles := -1.0
@export var fixed_snow_depth := -1.0
## How the ground is now (GroundWeather works it out).
@export var wetness := 0.0
@export var puddles := 0.0
@export var snow_depth := 0.0


## The share of its weather at a place: 0 outside, 1 inside of the border.
func share_at(at_latitude: float, at_longitude: float) -> float:
	var q := Vector2(wrapf(at_longitude - longitude, -180.0, 180.0) * cos(deg_to_rad(latitude)), at_latitude - latitude) \
			* METRES_PER_DEGREE
	var half := half_size.max(Vector2.ONE)
	var inside := (1.0 - (q / half).length()) * minf(half.x, half.y) if is_round \
			else minf(half.x - absf(q.x), half.y - absf(q.y))
	return smoothstep(0.0, border(), inside)


## `edge`, as far as there is room for it.
func border() -> float:
	return clampf(edge, 1.0, maxf(minf(half_size.x, half_size.y), 1.0))


## Middle of the area on the ellipsoid, in the engine.
func centre_in_engine(georeference: CesiumGeoreference) -> Vector3:
	const A := 6378137.0
	const E2 := 6.69437999014e-3
	var lat := deg_to_rad(latitude)
	var lon := deg_to_rad(longitude)
	var n := A / sqrt(1.0 - E2 * sin(lat) * sin(lat))
	# The differences in double precision, then turned
	return georeference.get_ecef_to_engine_basis() * Vector3(n * cos(lat) * cos(lon) - georeference.get_ecef_x(),
			n * cos(lat) * sin(lon) - georeference.get_ecef_y(), n * (1.0 - E2) * sin(lat) - georeference.get_ecef_z())


## For the shaders: middle (engine x, z) and half sizes.
func box_in_engine(georeference: CesiumGeoreference) -> Vector4:
	var c := centre_in_engine(georeference)
	return Vector4(c.x, c.z, maxf(half_size.x, 1.0), maxf(half_size.y, 1.0))


## Everything it is, to send it to another computer, and back.
func pack() -> Array:
	var out := []
	for p in _properties():
		var value: Variant = get(p)
		if p == "clouds":
			value = clouds.map(func(l: CloudLayer): return [l.type, l.coverage, l.base, l.top, l.density])
		out.append(value)
	return out


static func unpack(values: Array) -> WeatherArea:
	var area := WeatherArea.new()
	var names := area._properties()
	for i in mini(names.size(), values.size()):
		if names[i] != "clouds":
			area.set(names[i], values[i])
			continue
		for v in values[i]:
			var layer := CloudLayer.new()
			layer.type = v[0]
			layer.coverage = v[1]
			layer.base = v[2]
			layer.top = v[3]
			layer.density = v[4]
			area.clouds.append(layer)
	return area


func _properties() -> PackedStringArray:
	var out := PackedStringArray()
	for p in get_property_list():
		if p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE and p.usage & PROPERTY_USAGE_STORAGE:
			out.append(p.name)
	return out
