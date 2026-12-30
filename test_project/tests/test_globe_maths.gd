extends SceneTree
## Headless test of the conversions of CesiumGeoreference: latitude, longitude and height to ECEF and back everywhere, also at
## the poles and on the axis; the origin of the engine there; a ray to the ellipsoid.
##
##   godot --headless --path test_project --script res://tests/test_globe_maths.gd

const A := 6378137.0
const F := 1.0 / 298.257223563

var _failures: Array[String] = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var worst_there := 0.0
	var worst_back := 0.0
	var worst_height := 0.0
	for lat: float in [-90.0, -89.9999999, -89.9, -60.0, -0.0000001, 0.0, 33.3, 45.0, 89.99, 89.9999999, 90.0]:
		for lon: float in [-180.0, -104.9903, 0.0, 0.0001, 90.0, 179.9999]:
			for h: float in [-420.0, 0.0, 8848.0, 400000.0, 36.0e6]:
				var ecef := CesiumGeoreference.lla_to_ecef(lat, lon, h)
				# The closed formula of WGS84
				var e2 := F * (2.0 - F)
				var s := sin(deg_to_rad(lat))
				var n := A / sqrt(1.0 - e2 * s * s)
				var ring := (n + h) * cos(deg_to_rad(lat))
				worst_there = maxf(worst_there, absf(ecef[0] - ring * cos(deg_to_rad(lon))) + absf(ecef[1] - ring * sin(deg_to_rad(lon)))
						+ absf(ecef[2] - (n * (1.0 - e2) + h) * s))
				var lla := CesiumGeoreference.ecef_to_lla(ecef[0], ecef[1], ecef[2])
				worst_height = maxf(worst_height, absf(lla[2] - h))
				# (the longitude of a pole says nothing: compared as distances)
				worst_back = maxf(worst_back, absf(deg_to_rad(lla[0] - lat)) * A + absf(deg_to_rad(wrapf(lla[1] - lon, -180.0, 180.0))) * absf(ring))
	_check(worst_there < 1e-5, "to ECEF as the formula of WGS84 (%.9f m)" % worst_there)
	_check(worst_back < 1e-4, "and back to the same place (%.9f m)" % worst_back)
	_check(worst_height < 1e-4, "at the same height (%.9f m)" % worst_height)

	var georeference := CesiumGeoreference.new()
	root.add_child(georeference)
	for place: Array in [["the north pole", 90.0, 0.0], ["the south pole", -90.0, 0.0], ["Denver", 39.7392, -104.9903], ["the equator", 0.0, 180.0]]:
		georeference.set_origin_lla(place[1], place[2], 1000.0)
		var basis := georeference.get_tx_ecef_to_engine().basis
		var lat := deg_to_rad(place[1])
		var lon := deg_to_rad(place[2])
		var up := (basis * Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))).normalized()
		_check(up.distance_to(Vector3.UP) < 1e-5 and absf(basis.determinant() - 1.0) < 1e-4, "%s: up is up" % place[0])
		var down := georeference.ray_to_surface(Vector3.ZERO, Vector3.DOWN)
		var lla := CesiumGeoreference.ecef_to_lla(down.x, down.y, down.z)
		_check(absf(lla[2]) < 1.0 and absf(lla[0] - place[1]) < 1e-4, "%s: a ray down meets the ellipsoid below (%.4f, %.2f m)" % [place[0], lla[0], lla[2]])
		_check(is_nan(georeference.ray_to_surface(Vector3.ZERO, Vector3.UP).x), "%s: a ray up meets nothing" % place[0])
	georeference.free()
	print("[globe] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


func _check(ok: bool, what: String) -> void:
	print("[globe] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures.append(what)
