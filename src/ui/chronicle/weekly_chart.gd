extends Control

const PALETTE := [Color("#67d4c4"), Color("#e9bb75"), Color("#8dafff"), Color("#df8d84")]
const GRID := Color("#344747")
const INK := Color("#e0d9be")

var rows: Array = []
var metric := 0
var hover := -1


func _ready() -> void:
	custom_minimum_size.y = 344
	mouse_exited.connect(_clear_hover)
	resized.connect(queue_redraw)


func show_series(reports: Array, selection: int) -> void:
	rows = reports
	metric = selection
	_clear_hover()


func series() -> Array:
	match metric:
		0: return [["Владения", rows.map(func(r): return r["end"]["territories"])],
			["Предел K", rows.map(func(r): return r["K"])]]
		1: return [["Крепости", rows.map(func(r): return r["end"]["fortresses"].size())]]
		2: return [["Завоёвано", rows.map(func(r): return r["acquired_count"])],
			["Потеряно", rows.map(func(r): return -r["lost_count"])]]
		_:
			var result := []
			var names := ["Золото", "Провизия", "Мощь", "Логистика"]
			for i in EconomyRules.RESOURCES.size():
				var resource: String = EconomyRules.RESOURCES[i]
				result.append([names[i], rows.map(func(r): return r["end"]["resources"][resource])])
			return result


func _clear_hover() -> void:
	hover = -1
	tooltip_text = ""
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and not rows.is_empty():
		var ratio := clampf((event.position.x - 57.0) / maxf(size.x - 81.0, 1.0), 0.0, 1.0)
		hover = roundi(ratio * (rows.size() - 1))
		var parts := PackedStringArray(["Неделя %d" % rows[hover]["week"]])
		for item in series():
			parts.append("%s %d" % [item[0], item[1][hover]])
		tooltip_text = "\n".join(parts)
		queue_redraw()


func _draw() -> void:
	if rows.is_empty():
		return
	var data := series()
	var floor_value := 0.0
	var ceiling := 1.0
	for item in data:
		floor_value = minf(floor_value, item[1].min())
		ceiling = maxf(ceiling, item[1].max())
	var step := maxf(ceilf((ceiling - floor_value) / 4.0), 1.0)
	ceiling = floor_value + step * 4.0
	var plot := Rect2(57, 40, maxf(1.0, size.x - 81.0), maxf(1.0, size.y - 67.0))
	var font := VisualStyle.BODY
	for i in 5:
		var y := plot.end.y - plot.size.y * i / 4.0
		draw_line(Vector2(plot.position.x, y), Vector2(plot.end.x, y), GRID)
		draw_string(font, Vector2(5, y + 4), str(roundi(floor_value + step * i)), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, INK)
	var labels := mini(rows.size(), 7)
	for i in labels:
		var index := roundi(i * (rows.size() - 1.0) / maxi(1, labels - 1))
		var x := _x(plot, index)
		draw_string(font, Vector2(x - 11, plot.end.y + 20), str(rows[index]["week"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, INK)
	if hover >= 0:
		var x := _x(plot, hover)
		draw_line(Vector2(x, plot.position.y), Vector2(x, plot.end.y), VisualStyle.GOLD.darkened(0.35))
	var caption_x := plot.position.x
	for i in data.size():
		var item: Array = data[i]
		var color: Color = PALETTE[3] if metric == 2 and i == 1 else PALETTE[i]
		draw_circle(Vector2(caption_x, 17), 4, color)
		draw_string(font, Vector2(caption_x + 10, 22), item[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 14, INK)
		caption_x += font.get_string_size(item[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x + 32
		var points := PackedVector2Array()
		for j in rows.size():
			var y := plot.end.y - (float(item[1][j]) - floor_value) / (ceiling - floor_value) * plot.size.y
			points.append(Vector2(_x(plot, j), y))
		if points.size() > 1:
			draw_polyline(points, color, 2.0, true)
		for j in points.size():
			draw_circle(points[j], 4.5 if j == hover else 2.8, color, true, -1, true)


func _x(plot: Rect2, index: int) -> float:
	return plot.position.x + plot.size.x * index / maxi(1, rows.size() - 1)
