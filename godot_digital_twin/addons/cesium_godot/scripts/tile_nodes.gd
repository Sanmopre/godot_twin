class_name TileNodes
extends Node
## Tells its parent about the nodes that draw a tileset: those there are, and every one that comes into view from then on,
## also of the tilesets that stand in for some of its buildings (TileBuildings). A child of whoever wants to know:
##
##   TileNodes.follow(self, tileset, _on_tile_node)
##
## Without a tileset, or with a node that is not a Cesium3DTileset: all that is drawn under it (or in the whole scene).

const GROUP := &"tile_nodes"

## A mesh or a batch of instances is drawn. A tile that comes back into view brings the same nodes again.
signal shown(node: GeometryInstance3D)

var _of: Node


static func follow(who: Node, of: Node, on_shown: Callable) -> TileNodes:
	var made := TileNodes.new()
	made.name = "TileNodes"
	made._of = of
	made.shown.connect(on_shown)
	who.add_child(made)
	return made


func _enter_tree() -> void:
	add_to_group(GROUP)
	if _of is Cesium3DTileset:
		_listen(_of)
		for companion in get_tree().get_nodes_in_group(TileBuildings.COMPANIONS):
			companion_added(companion)
		return
	get_tree().node_added.connect(_on_node_added)
	for node in (_of if _of != null else get_tree().root).find_children("*", "GeometryInstance3D", true, false):
		_on_node_added(node)


func _exit_tree() -> void:
	if get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)


## TileBuildings has added a tileset for the state of a building.
func companion_added(companion: Cesium3DTileset) -> void:
	if companion.has_meta(&"companion_of") and companion.get_meta(&"companion_of") == _of:
		_listen(companion)


func _listen(tileset: Cesium3DTileset) -> void:
	if not tileset.tile_shown.is_connected(_on_tile_shown):
		tileset.tile_shown.connect(_on_tile_shown)
	for tile in tileset.get_shown_tiles():
		_on_tile_shown(tile)


func _on_tile_shown(tile: Cesium3DTile) -> void:
	for node: GeometryInstance3D in tile.get_drawn_nodes():
		shown.emit(node)


func _on_node_added(node: Node) -> void:
	if (node is MeshInstance3D or node is MultiMeshInstance3D) and (_of == null or _of.is_ancestor_of(node)):
		shown.emit(node)
