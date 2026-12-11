class_name SettlementMarker
extends Node2D
## Screen-sized artwork pinned by the ground contact of the original map coordinate.

const SPRITES := {
	"capital": preload("res://assets/stage02/castles/capital.png"),
	"fortress": preload("res://assets/stage02/castles/fortress.png"),
	"outpost": preload("res://assets/stage02/castles/outpost.png"),
	"mountain": preload("res://assets/stage02/castles/mountain.png"),
}
const BANNER := preload("res://assets/stage02/ui/banner.png")

var shape_at_screen := Rect2()
var id: String
var _kind: String
var _sprite: Texture2D
var _controlled := false
var _selected := false
var _size := Vector2.ZERO


func configure(city: Dictionary) -> void:
	id = city["id"]
	_kind = VisualStyle.castle_kind(city)
	_sprite = SPRITES[_kind]


func update_frame(anchor: Vector2, ratio: float, controlled: bool, selected: bool) -> void:
	position = anchor
	var nominal := {"capital": 91.0, "fortress": 61.0, "outpost": 49.0, "mountain": 72.0}
	var width: float = nominal[_kind] * clampf(pow(ratio, 0.62), 0.78, 2.15)
	if id == "kz_pvl_atameken":
		width *= lerpf(0.67, 0.96, smoothstep(0.8, 2.6, ratio))
	var size := Vector2(width, width * _sprite.get_height() / float(_sprite.get_width()))
	var local_rect := Rect2(Vector2(-size.x * 0.50, -size.y * 0.87), size)
	shape_at_screen = Rect2(anchor + local_rect.position, local_rect.size)
	if size != _size or controlled != _controlled or selected != _selected:
		_size = size
		_controlled = controlled
		_selected = selected
		queue_redraw()


func _draw() -> void:
	if _sprite == null or _size == Vector2.ZERO:
		return
	var ground := Vector2(_size.x * 0.35, _size.y * 0.13)
	draw_set_transform(Vector2(3.0, 1.5), 0.0, Vector2(1.0, ground.y / ground.x))
	draw_circle(Vector2.ZERO, ground.x, Color(0.04, 0.06, 0.035, 0.53), true, -1.0, true)
	if _selected:
		draw_arc(Vector2.ZERO, ground.x + 5, 0, TAU, 44, Color("#eec775"), 2.25, true)
	draw_set_transform(Vector2.ZERO)
	var rect := Rect2(Vector2(-_size.x * 0.5, -_size.y * 0.87), _size)
	draw_texture_rect(_sprite, rect, false, Color.WHITE if _controlled or _selected else Color("#e3dfcc"))
	if _controlled:
		var height := clampf(_size.y * 0.38, 16.0, 42.0)
		var width := height * BANNER.get_width() / float(BANNER.get_height())
		draw_texture_rect(BANNER, Rect2(_size.x * 0.19, -_size.y * 0.78 - height * 0.28, width, height), false)
