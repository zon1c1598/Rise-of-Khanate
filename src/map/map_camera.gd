extends Camera2D
## Positions the map inside the free screen area while keeping cursor-anchored zoom.

const MAP_GUTTER := Vector2(207, 88)
const MAP_TRAILING := Vector2(273, 55)
const ZOOM_RESPONSE := 16.0

var world_bounds: Rect2
var fit_zoom := 1.0
var desired_zoom := 1.0
var zoom_pivot_screen: Vector2
var zoom_pivot_world: Vector2
var following_extent := true
var active := false
var reduced_motion := false


func configure(bounds: Rect2) -> void:
	world_bounds = bounds
	active = true
	get_viewport().size_changed.connect(_on_size_changed)
	fit_region()


func map_area() -> Rect2:
	var size := get_viewport_rect().size
	return Rect2(MAP_GUTTER, (size - MAP_GUTTER - MAP_TRAILING).max(Vector2(320, 250)))


func fit_region() -> void:
	_on_fit_scale_changed()
	following_extent = true
	_frame(world_bounds.get_center(), fit_zoom)


func focus_on(world_position: Vector2, ratio: float = 2.75) -> void:
	following_extent = false
	_frame(world_position, minf(fit_zoom * ratio, 4.1))


func save_view() -> Dictionary:
	var center := global_position + (map_area().get_center() - get_viewport_rect().size * 0.5) / zoom.x
	return {"x": snappedf(center.x, 0.01), "y": snappedf(center.y, 0.01),
		"zoom_ratio": snappedf(zoom.x / fit_zoom, 0.0001), "overview": following_extent}


func restore_view(view: Dictionary) -> void:
	if view["overview"]:
		fit_region()
		return
	following_extent = false
	var scale := clampf(fit_zoom * float(view["zoom_ratio"]), fit_zoom * 0.75, maxf(fit_zoom * 5.8, 3.0))
	_frame(Vector2(view["x"], view["y"]), scale)
	_clamp_position()
	force_update_scroll()


func _frame(world_position: Vector2, scale: float) -> void:
	zoom = Vector2.ONE * scale
	desired_zoom = scale
	global_position = world_position - (map_area().get_center() - get_viewport_rect().size * 0.5) / scale
	force_update_scroll()


func _on_fit_scale_changed() -> void:
	var ratio := (map_area().size - Vector2(31, 10)) / world_bounds.size
	fit_zoom = minf(ratio.x, ratio.y)


func _on_size_changed() -> void:
	if following_extent:
		fit_region()
	else:
		_on_fit_scale_changed()
		_clamp_position()


func pan(screen_delta: Vector2) -> void:
	following_extent = false
	desired_zoom = zoom.x
	global_position -= screen_delta / zoom
	_clamp_position()
	force_update_scroll()


func zoom_at(screen_point: Vector2, factor: float) -> void:
	following_extent = false
	zoom_pivot_screen = screen_point
	zoom_pivot_world = get_viewport().get_canvas_transform().affine_inverse() * screen_point
	desired_zoom = clampf(desired_zoom * factor, fit_zoom * 0.75, maxf(fit_zoom * 5.8, 3.0))
	if reduced_motion:
		_apply_zoom(desired_zoom)


func _process(delta: float) -> void:
	if not active or is_equal_approx(zoom.x, desired_zoom):
		return
	var scale := lerpf(zoom.x, desired_zoom, 1.0 - exp(-ZOOM_RESPONSE * delta))
	if absf(scale - desired_zoom) < 0.001:
		scale = desired_zoom
	_apply_zoom(scale)


func _apply_zoom(scale: float) -> void:
	zoom = Vector2.ONE * scale
	global_position = zoom_pivot_world - (zoom_pivot_screen - get_viewport_rect().size * 0.5) / scale
	_clamp_position()
	force_update_scroll()


func _clamp_position() -> void:
	var allowed := world_bounds.grow(140.0)
	global_position = global_position.clamp(allowed.position, allowed.end)
