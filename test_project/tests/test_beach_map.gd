extends SceneTree
## Headless test of how addons/cesium_godot/water/ocean/shore_field.gd reads the land-cover map of a terrain tile: a
## point on the tile must give the class drawn there, on a tile that lies askew (tiles keep the Earth's axes) with
## relief and skirts.
##
##   godot --headless --path test_project --script res://tests/test_beach_map.gd

const SAND := 10


func _initialize() -> void:
	var ok := true
	# a map whose left third is sand
	var image := Image.create(96, 96, false, Image.FORMAT_L8)
	image.fill(Color8(7, 7, 7))
	image.fill_rect(Rect2i(0, 0, 32, 96), Color8(SAND, SAND, SAND))
	var askew := Basis(Vector3(1.0, 2.0, -0.7).normalized(), 1.1)
	var vertices := PackedVector3Array()
	var uvs := PackedVector2Array()
	for j in 9:
		for i in 9:
			var uv := Vector2(i, j) / 8.0
			for skirt in [0.0, -20.0]:
				vertices.append(askew * Vector3(uv.x * 120.0 - 60.0, 3.0 * sin(i * 1.3 + j) + skirt, uv.y * 120.0 - 60.0))
				uvs.append(uv)
	var map := ShoreField._ClassMap.new()
	map.image = image
	var fit := ShoreField._fit_uv(vertices, uvs)
	map.u = fit[0]
	map.v = fit[1]
	for x in [0.02, 0.2, 0.31, 0.36, 0.6, 0.98]:
		for y in [0.05, 0.5, 0.95]:
			var got := map.at(askew * Vector3(x * 120.0 - 60.0, 2.0, y * 120.0 - 60.0))
			var want := SAND if x < 1.0 / 3.0 else 7
			if got != want:
				printerr("class %d at (%.2f, %.2f), %d is drawn there" % [got, x, y, want])
				ok = false
	print("beach map: ", "ok" if ok else "FAILED")
	quit(0 if ok else 1)
