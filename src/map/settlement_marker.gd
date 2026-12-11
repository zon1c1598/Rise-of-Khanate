class_name SettlementMarker
extends Node2D
## Local origin is the foundation of the artwork in every level of detail.

const SPRITES := {
	"capital": preload("res://assets/stage02/castles/capital.png"),
	"fortress": preload("res://assets/stage02/castles/fortress.png"),
	"outpost": preload("res://assets/stage02/castles/outpost.png"),
	"mountain": preload("res://assets/stage02/castles/mountain.png"),
	"aksu": preload("res://assets/polish/castles/aksu.png"),
	"ekibastuz": preload("res://assets/polish/castles/ekibastuz.png"),
	"atameken": preload("res://assets/polish/castles/atameken.png"),
	"watch": preload("res://assets/polish/castles/watch.png"),
	"granary": preload("res://assets/polish/castles/granary.png"),
	"palisade": preload("res://assets/polish/castles/palisade.png"),
}
const WIDTHS := {
	"capital": 96.0, "fortress": 61.0, "outpost": 50.0, "mountain": 75.0,
	"aksu": 62.0, "ekibastuz": 69.0, "atameken": 47.0,
	"watch": 58.0, "granary": 58.0, "palisade": 49.0,
}
const FOUNDATION := Vector2(0.5, 0.86)
const COMPACT_WIDTH := 22.0
const BANNER := preload("res://assets/stage02/ui/banner.png")
const SHADOW := preload("res://assets/polish/map/keep_shadow.png")

var shape_at_screen := Rect2()
var geographic_screen := Vector2.ZERO
var id: String
var _kind: String
var _sprite: Texture2D
var _control := 0.0
var _selected := false
var _size := Vector2.ZERO


func configure(city: Dictionary) -> void:
	id = city["id"]
	_kind = VisualStyle.castle_kind(city)
	_sprite = SPRITES[_kind]


func preferred_width(ratio: float) -> float:
	return float(WIDTHS[_kind]) * clampf(pow(ratio, 0.51), 0.78, 1.92)


func art_rect(at: Vector2, width: float) -> Rect2:
	var size := Vector2(width, width * _sprite.get_height() / float(_sprite.get_width()))
	return Rect2(at - size * FOUNDATION, size)


func place(geo_anchor: Vector2, width: float) -> void:
	geographic_screen = geo_anchor
	position = geo_anchor
	shape_at_screen = art_rect(geo_anchor, width)
	if not _size.is_equal_approx(shape_at_screen.size):
		_size = shape_at_screen.size
		queue_redraw()


func update_allegiance(control: float, selected: bool) -> void:
	if not is_equal_approx(control, _control) or selected != _selected:
		_control = control
		_selected = selected
		queue_redraw()


func _draw() -> void:
	if _size == Vector2.ZERO:
		return
	var rect := Rect2(-_size * FOUNDATION, _size)
	if _size.x < COMPACT_WIDTH:
		_draw_compact()
		return
	draw_texture_rect(SHADOW, Rect2(-_size.x * 0.47, -10, _size.x * 1.20, maxf(19, _size.y * .42)), false)
	if _selected:
		draw_set_transform(Vector2(0, 1), 0.0, Vector2(1.0, 0.42))
		draw_arc(Vector2.ZERO, _size.x * 0.39, 0, TAU, 44, Color("#efcc77"), 2.1, true)
		draw_set_transform(Vector2.ZERO)
	var tint := Color("#ded6be").lerp(Color("#fff7df"), _control)
	if _selected:
		tint = tint.lightened(0.11)
	draw_texture_rect(_sprite, rect, false, tint)
	_draw_base_emblem()
	if _control > 0.015:
		var height := clampf(_size.y * 0.44, 17.0, 46.0) * lerpf(0.64, 1.0, _control)
		var width := height * BANNER.get_width() / float(BANNER.get_height())
		var top := rect.position.y - height * lerpf(0.03, 0.22, _control)
		draw_texture_rect(BANNER, Rect2(_size.x * 0.13, top, width, height), false, Color(1, 1, 1, _control))


func _draw_compact() -> void:
	var radius := minf(_size.x, _size.y) * 0.42
	var corners := PackedVector2Array([Vector2.ZERO, Vector2(-radius, -radius),
		Vector2(0, -2.0 * radius), Vector2(radius, -radius)])
	draw_colored_polygon(corners, Color("#4e4436").lerp(Color("#127782"), _control))
	corners.append(Vector2.ZERO)
	draw_polyline(corners, Color("#fff1c2") if _selected else Color("#cead73"), 1.2, true)
	draw_circle(Vector2(0, -radius), radius * 0.28, Color("#ede0aa"), true, -1.0, true)


func _draw_base_emblem() -> void:
	var at := Vector2(0, 3)
	var border := Color("#e1c27b")
	var fill := Color("#685642").lerp(Color("#197581"), _control)
	var points := PackedVector2Array([at + Vector2(-5, 0), at + Vector2(0, -4),
		at + Vector2(5, 0), at + Vector2(0, 4)])
	draw_colored_polygon(points, fill)
	points.append(points[0])
	draw_polyline(points, border, 1.0, true)
