extends Control

signal layer_changed(layer_id: StringName, enabled: bool)
signal city_requested(id: String)
signal fit_requested
signal capital_requested
signal selection_focus_requested
signal snapshot_requested(count: int)
signal retreat_requested
signal motion_changed(reduced: bool)

const STYLES := preload("res://src/ui/visual_style.gd")
const PORTRAITS := {
	"capital": preload("res://assets/stage02/portraits/capital.webp"),
	"fortress": preload("res://assets/stage02/portraits/fortress.webp"),
	"outpost": preload("res://assets/stage02/portraits/outpost.webp"),
	"mountain": preload("res://assets/stage02/portraits/mountain.webp"),
	"aksu": preload("res://assets/polish/portraits/aksu.webp"),
	"ekibastuz": preload("res://assets/polish/portraits/ekibastuz.webp"),
	"atameken": preload("res://assets/polish/portraits/atameken.webp"),
	"watch": preload("res://assets/polish/portraits/watch.webp"),
}
const RESOURCE_ICONS := [
	preload("res://assets/stage02/ui/gold.png"), preload("res://assets/stage02/ui/grain.png"),
	preload("res://assets/stage02/ui/force.png"), preload("res://assets/stage02/ui/horse.png"),
]
const BANNER := preload("res://assets/stage02/ui/banner.png")
const CREST := preload("res://assets/stage02/ui/crest.png")

var world: WorldDefinition
var campaign: CampaignPreview
var city_picker: OptionButton
var coordinates: Label
var selected_name: Label
var card_kind: Label
var selected_role: Label
var selected_control: Label
var selected_id: Label
var portrait: TextureRect
var inspector_panel: PanelContainer
var layers_panel: PanelContainer
var progress_bar: ProgressBar
var progress_count: Label
var fortress_count: Label
var day_label: Label
var notice_panel: PanelContainer
var notice_title: Label
var notice_delta: Label
var notice_timer: Timer
var retreat_button: Button
var grid_button: Button
var options_button: Button
var fit_button: Button
var capital_button: Button
var close_card_button: Button
var focus_button: Button
var layer_buttons: Dictionary = {}
var snapshot_buttons: Dictionary = {}
var resource_values: Array[Label] = []
var goals: Array[Label] = []
var candidates: Array[String] = []
var last_city: Dictionary = {}
var last_cell: Dictionary = {}
var last_step := 0


func configure(data: WorldDefinition, preview: CampaignPreview) -> void:
	world = data
	campaign = preview
	theme = STYLES.make_theme()
	_build_header()
	_build_faction()
	_build_campaign_control()
	_build_inspector()
	_build_progress()
	_build_nav()
	_build_layer_picker()
	_build_notice()
	_build_credits()
	_refresh_campaign()
	campaign.changed.connect(_on_preview_changed)


func show_error() -> void:
	add_child(_label("Не удалось открыть данные области.", 25, STYLES.CREAM))


func show_selection(city: Dictionary, cell: Dictionary, expansion_step: int) -> void:
	last_city = city
	last_cell = cell
	last_step = expansion_step
	_update_card()
	inspector_panel.visible = not cell.is_empty()


func _update_card() -> void:
	var city := last_city
	var cell := last_cell
	var known_city := not city.is_empty()
	var owned := campaign.controls(cell.get("id", ""))
	portrait.visible = known_city
	portrait.texture = PORTRAITS.get(STYLES.castle_kind(city), PORTRAITS["outpost"]) if known_city else null
	selected_name.text = city.get("name", "Земли области")
	selected_role.text = "%s  ·  ранг %s" % [city.get("role", "Территория"), city.get("rank", "—")] if known_city else "Игровая территория"
	selected_control.text = "◆  Под знаменем ханства" if owned else "◇  Нейтральная крепость"
	if not known_city:
		selected_control.text = "◆  Земли ханства" if owned else "◇  Нейтральная территория"
	selected_control.add_theme_color_override("font_color", Color("#96e4d2") if owned else STYLES.GOLD)
	card_kind.text = "КРЕПОСТЬ" if known_city else "ТЕРРИТОРИЯ"
	selected_id.text = "Очередь освоения · %d" % last_step if last_step > 0 else ""
	var point_data := city if known_city else cell
	coordinates.text = "%.5f° с. ш.   %.5f° в. д." % [point_data["latitude"], point_data["longitude"]] if not point_data.is_empty() else "—"
	city_picker.select(candidates.find(city.get("id", "")) + 1)


func _build_header() -> void:
	var header := _shell(Rect2(0, 0, 1, 0), Rect2(10, 6, -20, 62), STYLES.PANEL, 6)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	header.add_child(row)
	var brand := HBoxContainer.new()
	brand.custom_minimum_size.x = 201
	brand.add_theme_constant_override("separation", 12)
	brand.add_child(_picture(CREST, Vector2(48, 48)))
	var title := _label("Rise of Khanate", 25, STYLES.GOLD, true)
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	brand.add_child(title)
	row.add_child(brand)

	var labels := ["Золото", "Провизия", "Военная мощь", "Логистика"]
	for index in labels.size():
		var block := PanelContainer.new()
		block.add_theme_stylebox_override("panel", STYLES.plate(STYLES.BUTTON, 5))
		block.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(block)
		var content := HBoxContainer.new()
		content.add_theme_constant_override("separation", 11)
		block.add_child(content)
		content.add_child(_picture(RESOURCE_ICONS[index], Vector2(43, 43)))
		var lines := VBoxContainer.new()
		lines.add_theme_constant_override("separation", -7)
		lines.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		content.add_child(lines)
		lines.add_child(_label(labels[index], 16, STYLES.GOLD, true))
		var value := _label("", 33, STYLES.CREAM, true)
		resource_values.append(value)
		lines.add_child(value)
	var calendar := VBoxContainer.new()
	calendar.custom_minimum_size.x = 117
	calendar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	calendar.add_theme_constant_override("separation", 0)
	day_label = _label("", 23, STYLES.CREAM, true)
	day_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var mode := _label("Демо кампании", 13, STYLES.MUTED)
	mode.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	calendar.add_child(day_label)
	calendar.add_child(mode)
	row.add_child(calendar)


func _build_faction() -> void:
	var faction := _column(_shell(Rect2(), Rect2(13, 83, 209, 107), STYLES.PANEL, 15), 4)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 10)
	head.add_child(_picture(BANNER, Vector2(47, 76)))
	var names := VBoxContainer.new()
	names.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	names.add_theme_constant_override("separation", 1)
	var name := _label("Павлодарское\nханство", 23, STYLES.CREAM, true)
	name.add_theme_constant_override("line_spacing", -4)
	names.add_child(name)
	names.add_child(_label("Прииртышье", 14, STYLES.MUTED))
	head.add_child(names)
	faction.add_child(head)

	var panel := _column(_shell(Rect2(), Rect2(13, 203, 209, 192), STYLES.PANEL, 15), 6)
	panel.add_child(_label("Цели кампании", 23, STYLES.GOLD, true))
	panel.add_child(HSeparator.new())
	for index in 4:
		var goal := _label("", 15, STYLES.CREAM)
		goal.custom_minimum_size.y = 23
		panel.add_child(goal)
		goals.append(goal)


func _build_campaign_control() -> void:
	var box := _column(_shell(Rect2(0, 1, 0, 0), Rect2(13, -228, 209, 140), STYLES.PANEL, 14), 6)
	box.add_child(_label("Ход кампании", 21, STYLES.GOLD, true))
	var chapters := HBoxContainer.new()
	chapters.add_theme_constant_override("separation", 4)
	var names := ["Начало кампании", "Раннее развитие", "Половина области", "Завершение кампании"]
	for index in CampaignPreview.STATES.size():
		var count: int = CampaignPreview.STATES[index]
		var button := _button(str(count), "%s · %d клеток" % [names[index], count], 35)
		button.toggle_mode = true
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(func() -> void: snapshot_requested.emit(count))
		snapshot_buttons[count] = button
		chapters.add_child(button)
	box.add_child(chapters)
	retreat_button = _button("Отступление", "Показать потерю земель до предыдущего состояния", 34)
	retreat_button.pressed.connect(func() -> void: retreat_requested.emit())
	box.add_child(retreat_button)

	var legend := _column(_shell(Rect2(0, 1, 0, 0), Rect2(13, -76, 209, 66), STYLES.PANEL, 12), 3)
	legend.add_child(_legend_entry("Владения ханства", Color("#398b90")))
	legend.add_child(_legend_entry("Нейтральные земли", Color("#947653")))


func _build_inspector() -> void:
	inspector_panel = _shell(Rect2(1, 0, 0, 0), Rect2(-273, 84, 260, 421), STYLES.PANEL, 15)
	var column := _column(inspector_panel, 6)
	var head := HBoxContainer.new()
	card_kind = _label("", 15, STYLES.GOLD)
	card_kind.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(card_kind)
	close_card_button = _button("×", "Свернуть карточку", 28)
	close_card_button.custom_minimum_size.x = 33
	close_card_button.pressed.connect(func() -> void: inspector_panel.hide())
	head.add_child(close_card_button)
	column.add_child(head)
	portrait = _picture(PORTRAITS["capital"], Vector2(227, 134))
	portrait.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	column.add_child(portrait)
	selected_name = _label("", 39, STYLES.CREAM, true)
	column.add_child(selected_name)
	selected_role = _label("", 17, STYLES.GOLD, true)
	column.add_child(selected_role)
	column.add_child(HSeparator.new())
	selected_control = _label("", 15, STYLES.CREAM)
	column.add_child(selected_control)
	coordinates = _label("", 14, STYLES.MUTED)
	column.add_child(coordinates)
	selected_id = _label("", 14, STYLES.MUTED)
	column.add_child(selected_id)
	focus_button = _button("Приблизить на карте", "Показать выбранную точку крупным планом", 37)
	focus_button.pressed.connect(func() -> void: selection_focus_requested.emit())
	column.add_child(focus_button)


func _build_progress() -> void:
	var panel := _column(_shell(Rect2(1, 1, 0, 0), Rect2(-273, -125, 260, 115), STYLES.PANEL, 15), 4)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.add_child(_picture(CREST, Vector2(33, 34)))
	row.add_child(_label("Освоение области", 23, STYLES.GOLD, true))
	panel.add_child(row)
	progress_bar = ProgressBar.new()
	progress_bar.max_value = world.cells.size()
	progress_bar.show_percentage = false
	progress_bar.custom_minimum_size.y = 11
	panel.add_child(progress_bar)
	var stats := HBoxContainer.new()
	progress_count = _label("", 14, STYLES.CREAM)
	progress_count.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fortress_count = _label("", 14, STYLES.MUTED)
	stats.add_child(progress_count)
	stats.add_child(fortress_count)
	panel.add_child(stats)


func _build_nav() -> void:
	var shell := _shell(Rect2(0.5, 1, 0, 0), Rect2(-292, -60, 584, 49), STYLES.PANEL, 6)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	shell.add_child(row)
	fit_button = _button("Вся область", "Обзор всей области · Home", 38)
	fit_button.pressed.connect(func() -> void: fit_requested.emit())
	row.add_child(fit_button)
	capital_button = _button("К столице", "Вернуться в Павлодар", 38)
	capital_button.pressed.connect(func() -> void: capital_requested.emit())
	row.add_child(capital_button)
	city_picker = OptionButton.new()
	city_picker.fit_to_longest_item = false
	city_picker.tooltip_text = "Перейти к выбранному поселению"
	city_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	city_picker.custom_minimum_size.x = 138
	city_picker.add_item("Крепости")
	for city in world.cities:
		city_picker.add_item(city["display_name"])
		candidates.append(city["id"])
	city_picker.item_selected.connect(func(index: int) -> void:
		if index > 0:
			city_requested.emit(candidates[index - 1]))
	row.add_child(city_picker)
	grid_button = _button("Сетка", "Показать границы игровых клеток", 38)
	grid_button.toggle_mode = true
	grid_button.toggled.connect(func(on: bool) -> void: layer_changed.emit(&"grid", on))
	row.add_child(grid_button)
	options_button = _button("Слои", "Видимость слоёв и режим движения", 38)
	options_button.pressed.connect(func() -> void: layers_panel.visible = not layers_panel.visible)
	row.add_child(options_button)


func _build_layer_picker() -> void:
	layers_panel = _shell(Rect2(0.5, 1, 0, 0), Rect2(40, -368, 255, 300), STYLES.PANEL, 15)
	var box := _column(layers_panel, 3)
	box.add_child(_label("Слои и движение", 21, STYLES.GOLD, true))
	layer_buttons[&"grid"] = grid_button
	var titles := {
		&"water": "Водоёмы", &"roads": "Дороги и переправы", &"settlements": "Крепости",
		&"boundary": "Контур области", &"start": "Владения", &"order": "Номера освоения",
	}
	for id: StringName in titles:
		var toggle := CheckButton.new()
		toggle.text = titles[id]
		toggle.set_pressed_no_signal(id != &"order")
		toggle.toggled.connect(func(on: bool) -> void: layer_changed.emit(id, on))
		box.add_child(toggle)
		layer_buttons[id] = toggle
	var motion := CheckButton.new()
	motion.text = "Уменьшить движение"
	motion.toggled.connect(func(on: bool) -> void: motion_changed.emit(on))
	box.add_child(motion)
	layer_buttons[&"motion"] = motion
	layers_panel.hide()


func _build_notice() -> void:
	notice_panel = _shell(Rect2(0.5, 0, 0, 0), Rect2(-155, 75, 310, 72), STYLES.PANEL, 9)
	notice_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var box := _column(notice_panel, 1)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	notice_title = _label("", 22, STYLES.GOLD, true)
	notice_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	notice_delta = _label("", 14, STYLES.CREAM)
	notice_delta.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(notice_title)
	box.add_child(notice_delta)
	notice_timer = Timer.new()
	notice_timer.one_shot = true
	notice_timer.timeout.connect(notice_panel.hide)
	add_child(notice_timer)
	notice_panel.hide()


func _build_credits() -> void:
	var credits := _label(world.manifest["attribution"], 10, Color("#c7c9ac"))
	credits.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	credits.add_theme_color_override("font_outline_color", Color("#111a16"))
	credits.add_theme_constant_override("outline_size", 5)
	_mount(credits, Rect2(0, 1, 1, 0), Rect2(20, -80, -40, 19))


func _refresh_campaign() -> void:
	var count := campaign.count
	var values: Array = CampaignPreview.RESOURCES[count]
	for index in values.size():
		var n: int = values[index]
		resource_values[index].text = "%d %03d" % [n / 1000, n % 1000] if n >= 1000 else str(n)
	var castles := 0
	for city in world.cities:
		if campaign.controls(city["cell_id"]):
			castles += 1
	var non_capital := maxi(0, castles - 1)
	var current_goals := [
		["Удержать Павлодар", true],
		["Крепости  %d / 3" % mini(non_capital, 3), non_capital >= 3],
		["Земли  %d / 80" % mini(count, 80), count >= 80],
		["Объединить область", count == 160],
	]
	for index in goals.size():
		goals[index].text = ("✓   " if current_goals[index][1] else "◇   ") + current_goals[index][0]
		goals[index].add_theme_color_override("font_color", Color("#b9e2cd") if current_goals[index][1] else STYLES.CREAM)
	progress_bar.value = count
	progress_count.text = "%d / %d земель" % [count, world.cells.size()]
	fortress_count.text = "%d из %d крепостей" % [castles, world.cities.size()]
	day_label.text = "День %d" % [1, 12, 24, 50][CampaignPreview.STATES.find(count)]
	retreat_button.disabled = count == CampaignPreview.STATES[0]
	for size in snapshot_buttons:
		snapshot_buttons[size].set_pressed_no_signal(size == count)
	_update_card()


func _on_preview_changed(previous: int, current: int) -> void:
	_refresh_campaign()
	var acquisition := current > previous
	var color := STYLES.GOLD if acquisition else Color("#eea47f")
	notice_title.text = "Расширение владений" if acquisition else "Отступление"
	notice_title.add_theme_color_override("font_color", color)
	notice_delta.text = "%s%d клеток  ·  %d / 160" % ["+" if acquisition else "−", absi(current - previous), current]
	notice_panel.show()
	notice_timer.start(3.4)


func _legend_entry(text: String, tint: Color) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 7)
	var swatch := Panel.new()
	swatch.add_theme_stylebox_override("panel", STYLES.solid(tint, STYLES.GOLD))
	swatch.custom_minimum_size = Vector2(15, 13)
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(swatch)
	row.add_child(_label(text, 14, STYLES.CREAM))
	return row


func _picture(texture: Texture2D, size: Vector2) -> TextureRect:
	var picture := TextureRect.new()
	picture.texture = texture
	picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	picture.custom_minimum_size = size
	picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return picture


func _button(text: String, tooltip: String, height: float) -> Button:
	var button := Button.new()
	button.text = text
	button.add_theme_font_override("font", STYLES.HEADING)
	button.add_theme_font_size_override("font_size", 19)
	button.tooltip_text = tooltip
	button.custom_minimum_size = Vector2(30, height)
	return button


func _label(text: String, size: int, color: Color, heading := false) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", size)
	if heading:
		label.add_theme_font_override("font", STYLES.HEADING)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


func _column(parent: Control, spacing: int) -> VBoxContainer:
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", spacing)
	parent.add_child(content)
	return content


func _shell(anchor: Rect2, rect: Rect2, texture := STYLES.PANEL, margin := 12) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", STYLES.frame(texture, margin))
	_mount(panel, anchor, rect)
	return panel


func _mount(control: Control, anchor: Rect2, rect: Rect2) -> void:
	add_child(control)
	control.anchor_left = anchor.position.x
	control.anchor_top = anchor.position.y
	control.anchor_right = anchor.end.x
	control.anchor_bottom = anchor.end.y
	control.offset_left = rect.position.x
	control.offset_top = rect.position.y
	control.offset_right = rect.end.x
	control.offset_bottom = rect.end.y
