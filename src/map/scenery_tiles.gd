class_name SceneryTiles
extends Node2D
## Independently composited ground and scenery in the original world projection.

const INDEX_PATH := "res://data/visual/landscape.json"
const TILE_PATH := "res://assets/polish/tiles/"
const FALLBACK := preload("res://assets/polish/map/olive.webp")

var visible_tiles := 0
var tile_count := 0
var ground := Node2D.new()
var relief := Node2D.new()
var _tiles: Array[Dictionary] = []
var _last_visible := Rect2()
var _bounds := Rect2()


func configure() -> bool:
	var source := FileAccess.open(INDEX_PATH, FileAccess.READ)
	if source == null:
		return false
	var index: Dictionary = JSON.parse_string(source.get_as_text())
	if index.is_empty():
		return false
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	ground.name = &"GroundTiles"
	relief.name = &"SceneryTiles"
	add_child(ground)
	add_child(relief)
	ground.draw.connect(_draw_outer_edges)
	var size: float = index["tile_size"]
	for layer_name in ["ground", "scenery"]:
		var parent := ground if layer_name == "ground" else relief
		for tile in index["layers"][layer_name]:
			var sprite := Sprite2D.new()
			sprite.centered = false
			sprite.position = Vector2(tile["x"], tile["y"])
			sprite.scale = Vector2.ONE * size / float(tile["pixels"])
			sprite.hide()
			parent.add_child(sprite)
			var rect := Rect2(sprite.position, Vector2.ONE * size)
			_tiles.append({"view": sprite, "rect": rect, "texture": TILE_PATH + tile["file"]})
			if layer_name == "ground":
				_bounds = rect if _bounds.size == Vector2.ZERO else _bounds.merge(rect)
	tile_count = _tiles.size()
	return true


func _process(_delta: float) -> void:
	update_visible_tiles()


func update_visible_tiles() -> void:
	if _tiles.is_empty():
		return
	var view := get_viewport().get_canvas_transform().affine_inverse() * get_viewport_rect()
	if _last_visible.is_equal_approx(view):
		return
	_last_visible = view
	visible_tiles = 0
	for tile in _tiles:
		var sprite: Sprite2D = tile["view"]
		var rect: Rect2 = tile["rect"]
		# Keep a margin warm for ordinary pan steps while submitting only visible tiles.
		if sprite.texture == null and rect.intersects(view.grow(64), true):
			sprite.texture = load(tile["texture"]) as Texture2D
		sprite.visible = rect.intersects(view, true) and sprite.texture != null
		if sprite.visible:
			visible_tiles += 1


func _draw_outer_edges() -> void:
	var outside := _bounds.grow(1500)
	var corners := [
		Rect2(outside.position, Vector2(outside.size.x, 1500)),
		Rect2(Vector2(outside.position.x, _bounds.end.y), Vector2(outside.size.x, 1500)),
		Rect2(Vector2(outside.position.x, _bounds.position.y), Vector2(1500, _bounds.size.y)),
		Rect2(Vector2(_bounds.end.x, _bounds.position.y), Vector2(1500, _bounds.size.y)),
	]
	for area: Rect2 in corners:
		ground.draw_texture_rect(FALLBACK, area, true, Color("#66786c"))
