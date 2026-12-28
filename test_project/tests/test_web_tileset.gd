extends SceneTree
## Headless test of tilesets from a web server and their cache on disk. It serves the sample tileset itself, on
## 127.0.0.1, and loads it again and again, as so many starts of a program:
##   * a first start downloads everything;
##   * the next one only asks whether the tileset.json changed;
##   * without the server, the tiles come from the disk;
##   * after the tileset changed, its tiles are asked for again;
##   * disk_cache_check_hours = 0 asks for every tile at every start;
##   * a damaged file of the cache is downloaded again;
##   * a server that is busy at first (503) only delays the tiles;
##   * a user name and password in the address reach the server, but neither the cache nor its keys;
##   * without a cache folder nothing is written.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_web_tileset.gd

const SOURCE := "res://tilesets/sample_city/"
const CACHE := "user://test_tile_cache"
const LAT := 39.7392
const LON := -104.9903
const TIMEOUT_S := 30.0

var _server := TileServer.new()
var _failures: Array[String] = []


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[web] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _run() -> void:
	_clear_cache()
	_check(_server.start() == OK, "the test server starts")
	var both: Array[String] = ["/sample_city.glb", "/tileset.json"]

	var stats := await _load_tileset("first start")
	_check(_server.take_log() == both, "first start: both files are downloaded")
	_check(stats.get("failures") == 0 and stats.get("downloaded_bytes", 0) > 13000, "first start: counted %s" % stats)

	stats = await _load_tileset("second start")
	_check(_server.take_log() == ["/tileset.json 304"], "second start: only the tileset.json is asked for")
	_check(stats.get("cache_hits") == 1 and stats.get("confirmed") == 1, "second start: counted %s" % stats)

	_server.stop()
	stats = await _load_tileset("server gone")
	_check(stats.get("used_offline") == 1 and stats.get("server_reachable") == false, "server gone: counted %s" % stats)
	stats = await _load_tileset("server gone, old copies", 0.0)
	_check(stats.get("used_offline") == 2 and stats.get("failures") == 0, "server gone, old copies: counted %s" % stats)
	_check(_server.start() == OK, "the test server starts again")

	_server.version += 1
	await _load_tileset("changed")
	_check(_server.take_log() == both, "changed: both files are downloaded again")
	await _load_tileset("after the change")
	_check(_server.take_log() == ["/tileset.json 304"], "after the change: only the tileset.json is asked for")

	await _load_tileset("check always", 0.0)
	_check(_server.take_log() == ["/sample_city.glb 304", "/tileset.json 304"], "check always: both are confirmed")

	for path in _cache_files():
		var bytes := FileAccess.get_file_as_bytes(path)
		bytes[bytes.size() - 1] ^= 0xff
		var file := FileAccess.open(path, FileAccess.WRITE)
		file.store_buffer(bytes)
		file.close()
	await _load_tileset("damaged")
	_check(_server.take_log() == both, "damaged: both files are downloaded again")

	_clear_cache()
	_server.busy = 2
	stats = await _load_tileset("busy")
	_check(stats.get("retries") == 2 and stats.get("failures") == 0, "busy: counted %s" % stats)
	_server.take_log()

	_clear_cache()
	await _load_tileset("password", 24.0, "somebody:sesame@")
	_check(_server.authorization == "Basic " + Marshalls.utf8_to_base64("somebody:sesame"), "password: reaches the server")
	_check(_cache_files().size() == 2, "password: both files are in the cache")
	for path in _cache_files():
		_check(FileAccess.get_file_as_bytes(path).hex_encode().find("sesame".to_utf8_buffer().hex_encode()) < 0,
				"password: not in %s" % path.get_file())
	await _load_tileset("password no longer given")
	_check(_server.take_log().back() == "/tileset.json 304", "password: the cache is the same without it")

	_clear_cache()
	stats = await _load_tileset("no cache", 24.0, "", "")
	_check(_cache_files().is_empty() and stats.get("cache_bytes") == 0, "no cache: nothing is written")

	_server.stop()
	_clear_cache()
	print("[web] PASS" if _failures.is_empty() else "[web] FAIL: %s" % "; ".join(_failures))
	quit(0 if _failures.is_empty() else 1)


## Loads the tileset with a new node, waits until a tile shows, and returns its statistics.
func _load_tileset(step: String, check_hours := 24.0, login := "", cache := CACHE) -> Dictionary:
	var scene := Node3D.new()
	root.add_child(scene)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	georeference.set_origin_lla(LAT, LON, 1800.0)
	var tileset := Cesium3DTileset.new()
	tileset.url = "http://%s127.0.0.1:%d/tileset.json" % [login, _server.port]
	tileset.disk_cache_path = cache
	tileset.disk_cache_check_hours = check_hours
	georeference.add_child(tileset)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(1280, 720)
	scene.add_child(viewport)
	var camera := GeoViewCamera.new()
	viewport.add_child(camera)
	camera.current = true
	camera.drive_origin = true
	camera.set_lla(LAT, LON, 1800.0)
	camera.set_view(0.0, -10.0)

	var start := Time.get_ticks_msec()
	var shown := false
	while not shown and Time.get_ticks_msec() - start < TIMEOUT_S * 1000.0:
		await process_frame
		for child in tileset.get_children():
			shown = shown or child is Cesium3DTile
	_check(shown, "%s: a tile shows" % step)
	print("[web] %s: %d ms" % [step, Time.get_ticks_msec() - start])
	# The file is written just after the tile is handed over
	await create_timer(0.2).timeout
	var stats := tileset.get_stream_stats()
	scene.queue_free()
	await process_frame
	return stats


func _check(good: bool, what: String) -> void:
	print("[web] %s %s" % ["ok  " if good else "FAIL", what])
	if not good:
		_failures.append(what)


func _cache_files() -> Array[String]:
	var files: Array[String] = []
	if not DirAccess.dir_exists_absolute(CACHE):
		return files
	for folder in DirAccess.get_directories_at(CACHE):
		for file in DirAccess.get_files_at(CACHE.path_join(folder)):
			files.append(CACHE.path_join(folder).path_join(file))
	return files


func _clear_cache() -> void:
	for path in _cache_files():
		DirAccess.remove_absolute(path)


## The least a web server has to do: GET, ETag and 304.
class TileServer:
	var port := 0
	var version := 1
	## This many requests are answered with 503 first.
	var busy := 0
	var authorization := ""
	var _listener := TCPServer.new()
	var _thread: Thread
	var _running := false
	var _mutex := Mutex.new()
	var _log: Array[String] = []

	func start() -> Error:
		var error := _listener.listen(port, "127.0.0.1")
		if error == OK:
			port = _listener.get_local_port()
			_running = true
			_thread = Thread.new()
			_thread.start(_serve)
		return error

	func stop() -> void:
		_running = false
		_thread.wait_to_finish()
		_listener.stop()

	## What was asked for since the last call, sorted.
	func take_log() -> Array[String]:
		_mutex.lock()
		var log := _log.duplicate()
		_log.clear()
		_mutex.unlock()
		log.sort()
		return log

	func _serve() -> void:
		while _running:
			if _listener.is_connection_available():
				_answer(_listener.take_connection())
			else:
				OS.delay_msec(2)

	func _answer(connection: StreamPeerTCP) -> void:
		var request := ""
		var start := Time.get_ticks_msec()
		while not request.contains("\r\n\r\n") and Time.get_ticks_msec() - start < 2000:
			connection.poll()
			var waiting := connection.get_available_bytes()
			if waiting > 0:
				request += connection.get_utf8_string(waiting)
			else:
				OS.delay_msec(1)
		if not request.begins_with("GET "):
			return
		var path := request.get_slice(" ", 1)
		var etag := "\"v%d\"" % version
		var status := "200 OK"
		var body := FileAccess.get_file_as_bytes(SOURCE + path.get_file())
		var noted := path
		if busy > 0:
			busy -= 1
			status = "503 Service Unavailable"
			body = PackedByteArray()
			noted += " 503"
		elif request.contains("If-None-Match: " + etag):
			status = "304 Not Modified"
			body = PackedByteArray()
			noted += " 304"
		for line in request.split("\r\n"):
			if line.begins_with("Authorization: "):
				authorization = line.trim_prefix("Authorization: ")
		_mutex.lock()
		_log.append(noted)
		_mutex.unlock()
		var head := "HTTP/1.1 %s\r\nETag: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [status, etag, body.size()]
		connection.put_data(head.to_utf8_buffer() + body)
		OS.delay_msec(2)
		connection.disconnect_from_host()
