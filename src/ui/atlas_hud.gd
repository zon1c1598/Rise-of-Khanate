extends Control

signal layer_changed(layer_id: StringName, enabled: bool)
signal city_requested(id: String)
signal fit_requested
signal capital_requested

const HEADING := preload("res://assets/fonts/alegreya/Alegreya.ttf")
const BODY := preload("res://assets/fonts/manrope/Manrope.ttf")
const GOLD := Color("#d4b379")
const CREAM := Color("#f3e7cc")
const MUTED := Color("#bbc8bf")
const PANEL := Color("#132123")
const BACKGROUND := Color("#101c1e")
const EDGE := Color("#64583e")

var city_picker: OptionButton
var selection_name: Label
var selection_role: Label
var coordinates: Label
var selection_cell: Label
var selection_note: Label
var status: Label
var candidates: Array[String] = []
var layer_buttons: Dictionary = {}
var body_font: FontVariation


func configure(world: WorldDefinition) -> void:
	body_font = FontVariation.new()
	body_font.base_font = BODY
	body_font.variation_opentype = {"wght": 540}
	theme = _make_theme()
	_build_header()
	_build_layers(world.start_ids.size(), world.cells.size())
	_build_inspector(world.cities)
	_build_footer(String(world.manifest["attribution"]))


func show_error() -> void:
	var label := Label.new()
	label.text = "Данные атласа недоступны. См. docs/STAGE_01_RESULTS.md."
	label.position = Vector2(30, 30)
	add_child(label)


func show_selection(city: Dictionary, cell: Dictionary, expansion_step: int) -> void:
	if not city.is_empty():
		selection_name.text = city["name"]
		selection_role.text = "%s · %s" % [city["role"], city["rank"]]
		coordinates.text = "%.5f° с. ш.\n%.5f° в. д." % [city["latitude"], city["longitude"]]
		city_picker.select(candidates.find(city["id"]) + 1)
	elif not cell.is_empty():
		selection_name.text = "Территория"
		selection_role.text = "Игровая клетка"
		coordinates.text = "%.5f° с. ш.\n%.5f° в. д." % [cell["latitude"], cell["longitude"]]
		city_picker.select(0)
	else:
		selection_name.text = "Выберите объект"
		selection_role.text = "Поселение или клетка"
		coordinates.text = "—"
		city_picker.select(0)
	selection_cell.text = cell.get("id", "—")
	var step_text := "Очередь освоения · %d" % expansion_step if expansion_step > 0 else ""
	selection_note.text = ("Стартовая · " if cell.get("is_start", false) else "") + step_text


func show_cursor(world_position: Vector2, visible_on_map: bool) -> void:
	status.text = "X %7.1f   Y %7.1f" % [world_position.x, world_position.y] if visible_on_map else ""


func _build_header() -> void:
	var background := Panel.new()
	background.add_theme_stylebox_override("panel", _style(BACKGROUND, EDGE, 0))
	_mount(background, Rect2(0, 0, 1, 0), Rect2(0, 0, 0, 70))
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 16)
	_mount(bar, Rect2(0, 0, 1, 0), Rect2(24, 0, -48, 70))
	var title := _label("Rise of Khanate", 31, GOLD, true)
	bar.add_child(title)
	var separator := VSeparator.new()
	bar.add_child(separator)
	bar.add_child(_label("Атлас Павлодарской области", 18, CREAM))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(spacer)
	var fit := _button("Вся область", "Обзор границ области (Home)")
	fit.pressed.connect(func() -> void: fit_requested.emit())
	bar.add_child(fit)
	var capital := _button("К Павлодару", "Приблизить столицу")
	capital.pressed.connect(func() -> void: capital_requested.emit())
	bar.add_child(capital)


func _build_layers(start_count: int, cell_count: int) -> void:
	var content := _panel(Rect2(0, 0, 0, 0), Rect2(24, 96, 220, 339))
	content.add_child(_label("Слои карты", 24, GOLD, true))
	content.add_child(HSeparator.new())
	var layers := {
		&"boundary": "Граница области",
		&"water": "Реки и водоёмы",
		&"settlements": "Поселения",
		&"grid": "Игровая сетка",
		&"start": "Стартовые земли",
		&"order": "Порядок освоения",
	}
	for id: StringName in layers:
		var toggle := CheckButton.new()
		toggle.name = String(id)
		toggle.text = layers[id]
		toggle.set_pressed_no_signal(id != &"order")
		toggle.toggled.connect(func(enabled: bool) -> void: layer_changed.emit(id, enabled))
		toggle.focus_mode = Control.FOCUS_NONE
		layer_buttons[id] = toggle
		content.add_child(toggle)
	content.add_child(HSeparator.new())
	content.add_child(_label("%d стартовых из %d клеток" % [start_count, cell_count], 13, MUTED))

	var help := _panel(Rect2(0, 1, 0, 0), Rect2(24, -157, 225, 106))
	help.add_child(_label("Управление", 18, GOLD, true))
	help.add_child(_label("Колесо · масштаб\nПКМ / WASD · перемещение", 13, MUTED))


func _build_inspector(cities: Array[Dictionary]) -> void:
	var info := _panel(Rect2(1, 0, 0, 0), Rect2(-294, 96, 270, 333))
	info.add_child(_label("Поселения", 24, GOLD, true))
	city_picker = OptionButton.new()
	city_picker.name = "SettlementPicker"
	city_picker.custom_minimum_size.y = 36
	city_picker.fit_to_longest_item = false
	city_picker.add_item("Выбрать поселение")
	for city in cities:
		city_picker.add_item(city["display_name"])
		candidates.append(city["id"])
	city_picker.item_selected.connect(func(index: int) -> void:
		if index > 0:
			city_requested.emit(candidates[index - 1])
	)
	info.add_child(city_picker)
	info.add_child(HSeparator.new())
	selection_name = _label("", 35, CREAM, true)
	info.add_child(selection_name)
	selection_role = _label("", 14, GOLD)
	info.add_child(selection_role)
	info.add_child(_label("Координаты WGS 84", 13, MUTED))
	coordinates = _label("", 17, CREAM)
	info.add_child(coordinates)
	var cell_caption := _label("Игровая клетка", 13, MUTED)
	info.add_child(cell_caption)
	selection_cell = _label("", 14, CREAM)
	info.add_child(selection_cell)
	selection_note = _label("", 13, Color("#9ed1c8"))
	info.add_child(selection_note)


func _build_footer(attribution: String) -> void:
	var background := Panel.new()
	background.add_theme_stylebox_override("panel", _style(BACKGROUND, EDGE, 0))
	_mount(background, Rect2(0, 1, 1, 0), Rect2(0, -38, 0, 38))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 20)
	_mount(row, Rect2(0, 1, 1, 0), Rect2(24, -38, -48, 38))
	row.add_child(_label("Географическая основа", 13, GOLD))
	var credits := _label(attribution, 13, MUTED)
	credits.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(credits)
	status = _label("", 13, MUTED)
	row.add_child(status)


func _panel(anchors: Rect2, placement: Rect2) -> VBoxContainer:
	var shell := PanelContainer.new()
	shell.add_theme_stylebox_override("panel", _style(PANEL, EDGE))
	_mount(shell, anchors, placement)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 8)
	shell.add_child(body)
	return body


func _mount(control: Control, anchors: Rect2, placement: Rect2) -> void:
	add_child(control)
	control.anchor_left = anchors.position.x
	control.anchor_top = anchors.position.y
	control.anchor_right = anchors.end.x
	control.anchor_bottom = anchors.end.y
	control.offset_left = placement.position.x
	control.offset_top = placement.position.y
	control.offset_right = placement.end.x
	control.offset_bottom = placement.end.y


func _label(value: String, size: int, color: Color, serif := false) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_override("font", HEADING if serif else body_font)
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


func _button(title: String, tooltip: String) -> Button:
	var button := Button.new()
	button.text = title
	button.tooltip_text = tooltip
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	button.custom_minimum_size = Vector2(122, 38)
	return button


func _style(fill: Color, border: Color, margin := 13) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = fill
	box.border_color = border
	box.set_border_width_all(1)
	box.set_corner_radius_all(4 if margin > 0 else 0)
	box.content_margin_left = margin
	box.content_margin_right = margin
	box.content_margin_top = margin
	box.content_margin_bottom = margin
	return box


func _make_theme() -> Theme:
	var result := Theme.new()
	result.default_font = body_font
	result.default_font_size = 14
	for type in ["Button", "CheckButton", "OptionButton", "PopupMenu"]:
		result.set_color("font_color", type, CREAM)
		result.set_color("font_hover_color", type, CREAM)
		result.set_color("font_pressed_color", type, CREAM)
		result.set_color("font_hover_pressed_color", type, CREAM)
		result.set_color("font_focus_color", type, CREAM)
	for type in ["Button", "OptionButton"]:
		result.set_stylebox("normal", type, _style(Color("#233132"), EDGE, 8))
		result.set_stylebox("hover", type, _style(Color("#304344"), GOLD, 8))
		result.set_stylebox("pressed", type, _style(Color("#253d3d"), GOLD, 8))
	result.set_stylebox("panel", "PopupMenu", _style(PANEL, EDGE, 6))
	result.set_stylebox("hover", "PopupMenu", _style(Color("#304344"), EDGE, 5))
	return result
