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
const COMPACT_WIDTH := 14.0
const CAPITAL_WIDTH := 18.0
const ART_FADE_START := 25.0
const ART_FADE_END := 36.0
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
var _art_opacity := 0.0


func configure(city: Dictionary) -> void:
	id = city["id"]
	_kind = VisualStyle.castle_kind(city)
	_sprite = SPRITES[_kind]


func preferred_width(ratio: float) -> float:
	return float(WIDTHS[_kind]) * clampf(pow(ratio, 0.51), 0.78, 1.92)


func art_rect(at: Vector2, width: float) -> Rect2:
	var size := Vector2(width, width * _sprite.get_height() / float(_sprite.get_width()))
	return Rect2(at - size * FOUNDATION, size)


func place(geo_anchor: Vector2, width: float, area: Rect2) -> void:
	geographic_screen = geo_anchor
	position = geo_anchor
	var capital := _kind == "capital"
	var art := art_rect(geo_anchor, width)
	var compact_size := Vector2(CAPITAL_WIDTH if capital else COMPACT_WIDTH, 25.0)
	var compact := Rect2(geo_anchor - compact_size * FOUNDATION, compact_size)
	var height_fraction := art.intersection(area).size.y / art.size.y if width > 0.0 else 0.0
	var opacity := smoothstep(ART_FADE_START, ART_FADE_END, width * height_fraction)
	shape_at_screen = compact if opacity <= 0.0 else art.merge(compact)
	z_index = (3 if capital else 2) if opacity < 1.0 else 0
	if not _size.is_equal_approx(art.size) or not is_equal_approx(_art_opacity, opacity):
		_size = art.size
		_art_opacity = opacity
		queue_redraw()


func update_allegiance(control: float, selected: bool) -> void:
	if not is_equal_approx(control, _control) or selected != _selected:
		_control = control
		_selected = selected
		queue_redraw()


func _draw() -> void:
	if not shape_at_screen.has_area():
		return
	if _art_opacity > 0.0:
		_draw_art()
	if _art_opacity < 1.0:
		_draw_compact(1.0 - _art_opacity)


func _draw_art() -> void:
	var rect := Rect2(-_size * FOUNDATION, _size)
	draw_texture_rect(SHADOW, Rect2(-_size.x * 0.47, -10, _size.x * 1.20, maxf(19, _size.y * .42)),
		false, Color(1, 1, 1, _art_opacity))
	if _selected:
		draw_set_transform(Vector2(0, 1), 0.0, Vector2(1.0, 0.42))
		draw_arc(Vector2.ZERO, _size.x * 0.39, 0, TAU, 44, Color("#efcc77", _art_opacity), 2.1, true)
		draw_set_transform(Vector2.ZERO)
	var tint := Color("#ded6be").lerp(Color("#fff7df"), _control)
	if _selected:
		tint = tint.lightened(0.11)
	tint.a = _art_opacity
	draw_texture_rect(_sprite, rect, false, tint)
	_draw_base_emblem()
	if _control > 0.015:
		var height := clampf(_size.y * 0.44, 17.0, 46.0) * lerpf(0.64, 1.0, _control)
		var width := height * BANNER.get_width() / float(BANNER.get_height())
		var top := rect.position.y - height * lerpf(0.03, 0.22, _control)
		draw_texture_rect(BANNER, Rect2(_size.x * 0.13, top, width, height), false, Color(1, 1, 1, _control * _art_opacity))


func _draw_compact(opacity: float) -> void:
	var capital := _kind == "capital"
	var radius := 7.5 if capital else 5.5
	var at := Vector2(0, -radius * 0.3)
	var top := at + Vector2(0, -radius * 0.8)
	var corners := PackedVector2Array([at + Vector2(0, radius * 0.65), at + Vector2(-radius, 0),
		top, at + Vector2(radius, 0)])
	var fill := Color("#4a3828").lerp(Color("#197581"), _control)
	fill.a = opacity
	draw_colored_polygon(corners, fill)
	corners.append(corners[0])
	draw_polyline(corners, Color("#201e18", opacity), 2.7, true)
	draw_polyline(corners, Color("#fff1c2" if _selected or capital else "#dfbf80", opacity), 1.1, true)
	draw_circle(at, 2.5 if capital else 1.8, Color("#fff3ce", opacity), true, -1.0, true)


func _draw_base_emblem() -> void:
	var at := Vector2(0, 3)
	var border := Color("#e1c27b", _art_opacity)
	var fill := Color("#685642").lerp(Color("#197581"), _control)
	fill.a = _art_opacity
	var points := PackedVector2Array([at + Vector2(-5, 0), at + Vector2(0, -4),
		at + Vector2(5, 0), at + Vector2(0, 4)])
	draw_colored_polygon(points, fill)
	points.append(points[0])
	draw_polyline(points, border, 1.0, true)
