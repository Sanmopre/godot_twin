extends RefCounted
## Circles on the ground where NightLights dims the lights of the city: a district without power, for example.

const MOST := 16 # night_light_areas.gdshaderinc

var _areas := {} # name -> {latitude, longitude, radius, level}, in the order they were set
var _placed := [] # the same in the world of this frame (the floating origin moves it): [centre, radius, up, level]
var _places := PackedVector4Array() # and as the shaders want them
var _levels := PackedVector4Array()


func is_empty() -> bool:
	return _placed.is_empty()


## An area set later wins where two overlap. False when there are MOST already.
func put(area: String, latitude: float, longitude: float, radius: float, level: float) -> bool:
	if not _areas.has(area) and _areas.size() >= MOST:
		return false
	_areas.erase(area) # to the end of the order
	_areas[area] = {"latitude": latitude, "longitude": longitude, "radius": maxf(radius, 0.0), "level": clampf(level, 0.0, 1.0)}
	return true


func remove(area: String) -> bool:
	return _areas.erase(area)


func clear() -> void:
	_areas.clear()


func all() -> Dictionary:
	return _areas.duplicate(true)


## What the shaders are told: changes when an area does, or the origin.
func now() -> Array:
	return [_places, _levels]


## The brightness the areas leave at a place of the world.
func level_at(world: Vector3) -> float:
	for i in range(_placed.size() - 1, -1, -1):
		var area: Array = _placed[i]
		var d: Vector3 = world - area[0]
		d -= area[2] * d.dot(area[2])
		if d.length_squared() <= area[1] * area[1]:
			return area[3]
	return 1.0


## Every frame.
func place(georeference: CesiumGeoreference) -> void:
	_placed.clear()
	_places = PackedVector4Array()
	_levels = PackedVector4Array()
	if georeference == null or _areas.is_empty():
		return
	var to_engine := georeference.get_tx_ecef_to_engine().basis
	for area in _areas.values():
		var ecef := CesiumGeoreference.lla_to_ecef(area.latitude, area.longitude, 0.0)
		var lat := deg_to_rad(area.latitude)
		var lon := deg_to_rad(area.longitude)
		var centre := to_engine * Vector3(ecef[0] - georeference.get_ecef_x(), ecef[1] - georeference.get_ecef_y(), ecef[2] - georeference.get_ecef_z())
		var up := (to_engine * Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))).normalized()
		_placed.append([centre, area.radius, up, area.level])
		_places.append(Vector4(centre.x, centre.y, centre.z, area.radius))
		_levels.append(Vector4(up.x, up.y, up.z, area.level))
	_places.resize(MOST)
	_levels.resize(MOST)


func give_to(m: ShaderMaterial) -> void:
	m.set_shader_parameter(&"light_area_count", _placed.size())
	if not _placed.is_empty():
		m.set_shader_parameter(&"light_areas", _places)
		m.set_shader_parameter(&"light_area_levels", _levels)
