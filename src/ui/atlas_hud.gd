extends Control

signal layer_changed(layer_id: StringName, enabled: bool)
signal city_requested(id: String)
signal fit_requested
signal capital_requested
signal selection_focus_requested
signal snapshot_requested(count: int)
signal retreat_requested
signal motion_changed(reduced: bool)
signal quantity_changed(quantity: int)
signal expansion_requested
signal supply_requested
signal menu_requested
signal menu_action(action: StringName)
signal economy_opened
signal economy_intent(action: String, payload: Dictionary)

signal construction_opened

var construction_panel: ConstructionPanel
var construction_button: Button
var _development_state: Dictionary = {}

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
var campaign: CampaignVisual
var mode_label: Label
var expand_button: Button
var supply_button: Button
var quantity_picker: OptionButton
var plan_details: Label
var plan_target: Label
var historical_max: Label
var menu_button: Button
var journal_button: Button
var journal_panel: PanelContainer
var journal_list: ItemList
var journal_detail: RichTextLabel
var _journal_events: Array = []
var _journal_cache_size := -1
var menu_overlay: ColorRect
var menu_status: Label
var menu_shell: PanelContainer
var saves_button: Button
var quit_button: Button
var save_panel: SavePanel
var save_notice: PanelContainer
var save_message: Label
var save_timer: Timer
var resume_button: Button
var new_button: Button
var recover_button: Button
var menu_close_button: Button
var weekly_reports_button: Button
var weekly_campaign_button: Button
var weekly_return_button: Button
var weekly_mode := false
var notice_image: TextureRect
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
var resource_deltas: Array[Label] = []
var treasury_button: Button
var economy_panel: EconomyPanel
var goals: Array[Label] = []
var candidates: Array[String] = []
var last_city: Dictionary = {}
var last_cell: Dictionary = {}
var last_step := 0


func configure(data: WorldDefinition, presentation: CampaignVisual, sandbox: bool) -> void:
	world = data
	campaign = presentation
	theme = STYLES.make_theme()
	_build_header()
	_build_faction()
	if campaign is CampaignPreview:
		_build_campaign_control()
	else:
		_build_territory_control(sandbox)
	_build_legend()
	_build_inspector()
	_build_progress()
	_build_nav()
	_build_layer_picker()
	_build_notice()
	_build_credits()
	if campaign is CampaignPreview:
		_refresh_campaign()
		campaign.changed.connect(_on_preview_changed)
	else:
		_build_journal()
		_build_economy(sandbox)
		_build_construction()
	_build_campaign_menu()


func show_error() -> void:
	add_child(_label("Не удалось открыть данные области.", 25, STYLES.CREAM))


func show_selection(city: Dictionary, cell: Dictionary, expansion_step: int) -> void:
	last_city = city
	_refresh_construction_button()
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
	selected_id.text = ""
	if campaign is CampaignPreview and last_step > 0:
		selected_id.text = "Очередь освоения · %d" % last_step
	elif cell.get("is_start", false):
		selected_id.text = "Защищённое стартовое ядро"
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
		if not campaign is CampaignPreview:
			block.tooltip_text = EconomyPanel.tool_hint(EconomyRules.RESOURCES[index])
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
		var figures := HBoxContainer.new()
		figures.add_theme_constant_override("separation", 8)
		figures.add_child(value)
		var delta := _label("", 13, STYLES.GOLD)
		delta.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		resource_deltas.append(delta)
		figures.add_child(delta)
		lines.add_child(figures)
	var calendar := VBoxContainer.new()
	calendar.custom_minimum_size.x = 117
	calendar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	calendar.add_theme_constant_override("separation", 0)
	day_label = _label("", 23, STYLES.CREAM, true)
	day_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	mode_label = _label("Снимки карты", 13, STYLES.MUTED)
	mode_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	calendar.add_child(day_label)
	calendar.add_child(mode_label)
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
	var actions := HBoxContainer.new()
	actions.add_child(retreat_button)
	_add_menu_button(actions)
	box.add_child(actions)


func _build_legend() -> void:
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
	if not campaign is CampaignPreview:
		construction_button = _button("Развитие крепости", "Управление постройками", 34)
		construction_button.pressed.connect(func() -> void: construction_opened.emit())
		column.add_child(construction_button)
		construction_button.hide()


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
	if not campaign is CampaignPreview:
		historical_max = _label("", 14, STYLES.GOLD)
		panel.add_child(historical_max)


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
		&"boundary": "Контур области", &"start": "Владения",
	}
	if campaign is CampaignPreview:
		titles[&"order"] = "Номера освоения"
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
	var frame := Rect2(-155, 75, 310, 72) if campaign is CampaignPreview else Rect2(-171, 88, 342, 72)
	notice_panel = _shell(Rect2(0.5, 0, 0, 0), frame, STYLES.PANEL, 9)
	notice_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 9)
	notice_panel.add_child(row)
	notice_image = _picture(null, Vector2(85, 51))
	notice_image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	notice_image.hide()
	row.add_child(notice_image)
	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(box)
	notice_title = _label("", 22, STYLES.GOLD, true)
	notice_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	notice_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	notice_delta = _label("", 14, STYLES.CREAM)
	notice_delta.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	notice_delta.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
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
	_refresh_totals(count, CampaignPreview.RESOURCES[count])
	day_label.text = "День %d" % [1, 12, 24, 50][CampaignPreview.STATES.find(count)]
	retreat_button.disabled = count == CampaignPreview.STATES[0]
	for size in snapshot_buttons:
		snapshot_buttons[size].set_pressed_no_signal(size == count)


func _refresh_totals(count: int, values: Array) -> void:
	for index in values.size():
		var n: Variant = values[index]
		resource_values[index].text = "%d %03d" % [int(n) / 1000, int(n) % 1000] if (n is int or n is float) and n >= 1000 else str(n)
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


func _build_territory_control(sandbox: bool) -> void:
	var shell := _shell(Rect2(0, 1, 0, 0), Rect2(13, -365, 209, 280), STYLES.PANEL, 14)
	var box := _column(shell, 4)
	var heading := HBoxContainer.new()
	var subtitle := _label("Кампания", 19, STYLES.GOLD, true)
	subtitle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading.add_child(subtitle)
	treasury_button = _button("Экономика", "Казна и экономический журнал", 27)
	treasury_button.add_theme_font_size_override("font_size", 16)
	treasury_button.pressed.connect(_toggle_economy)
	heading.add_child(treasury_button)
	box.add_child(heading)
	var quantity := HBoxContainer.new()
	var caption := _label("Клеток за ход", 14, STYLES.CREAM)
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	quantity.add_child(caption)
	quantity_picker = OptionButton.new()
	quantity_picker.custom_minimum_size = Vector2(70, 28)
	quantity_picker.tooltip_text = "Маршрут строится от границы ханства к ближайшим землям"
	for number in range(1, TerritoryCampaign.MAX_BATCH + 1):
		quantity_picker.add_item(str(number), number)
	quantity_picker.item_selected.connect(func(index: int) -> void: quantity_changed.emit(index + 1))
	quantity.add_child(quantity_picker)
	box.add_child(quantity)
	plan_details = _label("", 14, STYLES.CREAM)
	plan_details.mouse_filter = Control.MOUSE_FILTER_PASS
	box.add_child(plan_details)
	plan_target = _label("", 15, STYLES.GOLD, true)
	plan_target.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	plan_target.max_lines_visible = 2
	box.add_child(plan_target)
	expand_button = _button("Расширить владения", "Присоединить земли из предпросмотра", 33)
	expand_button.add_theme_font_size_override("font_size", 18)
	expand_button.pressed.connect(func() -> void: expansion_requested.emit())
	box.add_child(expand_button)
	var row := HBoxContainer.new()
	journal_button = _button("Летопись", "Открыть летопись ханства", 28)
	journal_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	journal_button.pressed.connect(func():
		if weekly_mode:
			menu_action.emit(&"chronicle")
		else:
			_open_journal())
	row.add_child(journal_button)
	_add_menu_button(row)
	box.add_child(row)
	if sandbox:
		var tools := HBoxContainer.new()
		supply_button = _button("+200 мощи", "Начислить синтетические ресурсы в песочнице", 28)
		supply_button.pressed.connect(func() -> void: supply_requested.emit())
		tools.add_child(supply_button)
		retreat_button = _button("Отступить", "Вызвать тестовое отступление на одну клетку", 28)
		retreat_button.pressed.connect(func() -> void: retreat_requested.emit())
		tools.add_child(retreat_button)
		for button: Button in [supply_button, retreat_button]:
			button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			button.add_theme_font_size_override("font_size", 15)
		box.add_child(tools)


func _add_menu_button(row: HBoxContainer) -> void:
	menu_button = _button("Меню", "Выбор кампании и режима проверки", 28)
	menu_button.add_theme_font_size_override("font_size", 16)
	menu_button.pressed.connect(func() -> void: menu_requested.emit())
	row.add_child(menu_button)


func refresh_live(state: Dictionary, plan: Dictionary, area: float, locked: bool, sandbox: bool) -> void:
	var count := campaign.count
	mode_label.text = "Недельный тест" if weekly_mode else ("Песочница" if sandbox else "Кампания")
	if state.is_empty():
		day_label.text = "Кампания"
		historical_max.text = "Площадь и рекорд после старта"
		plan_details.text = "Откройте кампанию."
		plan_target.text = ""
		_refresh_totals(count, ["—", "—", "—", "—"])
		expand_button.disabled = true
		quantity_picker.disabled = true
		journal_button.disabled = true
		treasury_button.disabled = true
		return
	var resources: Dictionary = state["resources"]
	_refresh_totals(count, [resources["gold"], resources["provisions"], resources["power"], resources["logistics"]])
	day_label.text = "Ход %d" % (state["operation_ids"].size() + 1)
	treasury_button.disabled = not state.has("economy")
	if state.has("economy"):
		mode_label.text = "%s · Д%d" % [mode_label.text, state["economy"]["day"]]
		var remaining := EconomyRules.RESOURCES.duplicate()
		for index in range(state["economy"]["ledger"].size() - 1, -1, -1):
			var delta: Dictionary = state["economy"]["ledger"][index]["delta"]
			for key: String in remaining.duplicate():
				if delta[key] != 0:
					var value: Label = resource_deltas[EconomyRules.RESOURCES.find(key)]
					value.text = "%+d" % delta[key]
					remaining.erase(key)
			if remaining.is_empty():
				break
	historical_max.text = "%.0f км²  ·  рекорд %d" % [area, state["historical_max"]]
	var expense := "%d мощ." % plan.get("cost", 0)
	if plan.get("logistics_cost", 0) > 0:
		expense += " · %d лог." % plan["logistics_cost"]
	var price: Dictionary = plan.get("price", {})
	if price.get("provisions", 0) > 0:
		expense += " · %d пров." % price["provisions"]
	if price.get("gold", 0) > 0:
		expense += " · %d зол." % price["gold"]
	plan_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	plan_details.tooltip_text = EconomyRules.describe(price, false)
	if price.has("base"):
		plan_details.tooltip_text += "\nМощь: база %d − здания и Аксу %d − логистика %d. Предел скидки %d на клетку." % [
			price["base"], price["standing_discount"], price["logistics_discount"], price["limit"]]
	plan_details.text = "Граница %d  ·  +%d → %d\n%s" % [
		plan.get("frontier", 0), plan.get("cells", []).size(), plan.get("result_count", count), expense,
	]
	if weekly_mode:
		var limits: Dictionary = plan["weekly_limits"]
		day_label.text = "Неделя %d · K %d" % [limits["week"], limits["hold"]]
		var quota_line := "Остаток допуска · %d" % limits["remaining"]
		plan_details.text = quota_line if price.is_empty() else quota_line + "\n" + plan_details.text
	var names := _fortress_names(plan.get("fortresses", []))
	plan_target.text = "Крепости · " + names if not names.is_empty() else "Предпросмотр на карте"
	plan_target.tooltip_text = plan_target.text
	plan_target.add_theme_color_override("font_color", STYLES.GOLD)
	set_operation_hint("Ход выполняется…" if locked else plan["message"])
	expand_button.disabled = locked or not plan["ok"]
	quantity_picker.disabled = locked
	menu_button.disabled = locked
	journal_button.disabled = false
	if sandbox:
		supply_button.disabled = locked
		retreat_button.disabled = locked or count == world.start_ids.size()
	_journal_events = state["history"]
	if journal_panel.visible:
		_sync_journal()


func set_operation_hint(message: String) -> void:
	if not message.is_empty():
		plan_target.text = message
		plan_target.add_theme_color_override("font_color", Color("#f0be99"))
		plan_target.tooltip_text = message
	expand_button.tooltip_text = message if not message.is_empty() else "Присоединить земли из предпросмотра"


func show_live_events(events: Array) -> void:
	if events.is_empty():
		return
	var primary: Dictionary = events[0]
	var fortress: Dictionary = {}
	var reclaimed := false
	for event: Dictionary in events:
		if event["kind"] in ["fortress_captured", "fortress_lost"]:
			fortress = event
		if event["kind"] == "reclaimed":
			reclaimed = true
	var acquisition: bool = primary["kind"] == "captured"
	var supply: bool = primary["kind"] == "test_supply"
	var color := Color("#eea47f") if not acquisition and not supply else STYLES.GOLD
	notice_title.add_theme_color_override("font_color", color)
	notice_title.text = "Земли возвращены" if reclaimed else ("Расширение владений" if acquisition else "Отступление")
	var number: int = primary["cells"].size()
	var unit := "клетка" if number == 1 else ("клетки" if number in [2, 3, 4] else "клеток")
	notice_delta.text = "%s%d %s  ·  %d / %d" % [
		"+" if acquisition else "−", number, unit, campaign.count, world.cells.size(),
	]
	notice_image.visible = not fortress.is_empty()
	if not fortress.is_empty():
		var city: Dictionary = world.cities_by_id[fortress["fortresses"][0]]
		notice_image.texture = PORTRAITS.get(STYLES.castle_kind(city), PORTRAITS["outpost"])
		notice_title.text = _fortress_names(fortress["fortresses"])
		notice_delta.text = ("Под знаменем ханства" if acquisition else "Крепость стала нейтральной") + "\n" + notice_delta.text
	if supply:
		notice_title.text = "Тестовое пополнение"
		notice_delta.text = "+%d военной мощи · песочница" % primary["value"]
	notice_panel.show()
	notice_timer.start(3.8)


func _build_journal() -> void:
	journal_panel = _shell(Rect2(0.5, 0.5, 0, 0), Rect2(-312, -223, 624, 446), STYLES.PANEL, 18)
	var box := _column(journal_panel, 7)
	var head := HBoxContainer.new()
	var title := _label("Летопись ханства", 30, STYLES.GOLD, true)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var close := _button("Закрыть", "Вернуться к карте", 32)
	close.pressed.connect(journal_panel.hide)
	head.add_child(close)
	box.add_child(head)
	journal_list = ItemList.new()
	journal_list.custom_minimum_size.y = 220
	journal_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	journal_list.add_theme_color_override("font_color", STYLES.CREAM)
	journal_list.add_theme_color_override("font_selected_color", Color("#fff1ce"))
	journal_list.add_theme_color_override("guide_color", Color("#59482d"))
	journal_list.add_theme_stylebox_override("selected", STYLES.solid(Color("#254344"), Color("#926a37")))
	journal_list.add_theme_stylebox_override("selected_focus", STYLES.solid(Color("#345b58"), STYLES.GOLD))
	journal_list.item_selected.connect(_journal_select)
	box.add_child(journal_list)
	journal_detail = RichTextLabel.new()
	journal_detail.custom_minimum_size.y = 115
	journal_detail.selection_enabled = true
	journal_detail.add_theme_color_override("default_color", STYLES.CREAM)
	box.add_child(journal_detail)
	journal_panel.hide()


func reset_journal() -> void:
	_journal_cache_size = -1


func _open_journal() -> void:
	journal_panel.visible = not journal_panel.visible
	if journal_panel.visible:
		if construction_panel != null:
			construction_panel.hide()
		if economy_panel != null:
			economy_panel.hide()
		notice_panel.hide()
		_sync_journal()


func _sync_journal() -> void:
	if _journal_cache_size == _journal_events.size():
		return
	_journal_cache_size = _journal_events.size()
	journal_list.clear()
	for index in range(_journal_events.size() - 1, -1, -1):
		var event: Dictionary = _journal_events[index]
		var row := "%s   ·   %s" % [String(event["date"]).left(10), _event_title(event)]
		var item := journal_list.add_item(row)
		journal_list.set_item_metadata(item, index)
	if journal_list.item_count > 0:
		journal_list.select(0)
		_journal_select(0)


func _journal_select(item: int) -> void:
	var event: Dictionary = _journal_events[journal_list.get_item_metadata(item)]
	journal_detail.text = "%s  ·  %s\n%s\nСобытие  %s\nКлетки  %s" % [
		_event_title(event), event["date"], event["reason"], event["id"],
		", ".join(event["cells"]) if not event["cells"].is_empty() else "—",
	]


func _event_title(event: Dictionary) -> String:
	match event["kind"]:
		"founded":
			return "Основание Павлодарского ханства"
		"captured":
			return "Присоединение  +%d · %d мощи" % [event["cells"].size(), event["value"]]
		"retreated":
			return "Отступление  −%d" % event["cells"].size()
		"fortress_captured":
			return "Захват крепости · " + _fortress_names(event["fortresses"])
		"fortress_lost":
			return "Потеря крепости · " + _fortress_names(event["fortresses"])
		"reclaimed":
			return "Возвращение земель  +%d" % event["cells"].size()
		"record":
			return "Исторический максимум · %d земель" % event["value"]
		"test_supply":
			return "Тестовое пополнение · +%d мощи" % event["value"]
	return ""


func _fortress_names(ids: Array) -> String:
	var names: Array[String] = []
	for id: String in ids:
		names.append(world.cities_by_id[id]["name"])
	return ", ".join(names)


func _build_campaign_menu() -> void:
	menu_overlay = ColorRect.new()
	menu_overlay.color = Color(0.03, 0.05, 0.05, 0.72)
	_mount(menu_overlay, Rect2(0, 0, 1, 1), Rect2())
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu_overlay.add_child(center)
	var shell := PanelContainer.new()
	menu_shell = shell
	shell.custom_minimum_size.x = 470
	shell.add_theme_stylebox_override("panel", STYLES.frame(STYLES.PANEL, 22))
	center.add_child(shell)
	var box := _column(shell, 8)
	var title := _label("Павлодарское ханство", 31, STYLES.GOLD, true)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	menu_status = _label("", 15, STYLES.CREAM)
	menu_status.custom_minimum_size = Vector2(380, 39)
	menu_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(menu_status)
	resume_button = _menu_action_button(box, "Продолжить кампанию", &"resume")
	new_button = _menu_action_button(box, "Новая кампания", &"new")
	recover_button = _menu_action_button(box, "Восстановить резервную копию", &"recover")
	saves_button = _menu_action_button(box, "Сохранения", &"saves")
	weekly_reports_button = _menu_action_button(box, "Летопись ханства · демо", &"weekly_reports")
	weekly_campaign_button = _menu_action_button(box, "Недельная тестовая кампания", &"weekly_campaign")
	weekly_return_button = _menu_action_button(box, "В обычную кампанию", &"weekly_return")
	box.add_child(HSeparator.new())
	if not campaign is CampaignPreview:
		_menu_action_button(box, "Снимки владений  ·  проверка графики", &"snapshots")
	if supply_button == null:
		_menu_action_button(box, "Песочница  ·  проверка правил", &"sandbox")
	if campaign is CampaignPreview or supply_button != null:
		_menu_action_button(box, "Вернуться к игровой кампании", &"live")
	menu_close_button = _menu_action_button(box, "Закрыть меню", &"close")
	quit_button = _menu_action_button(box, "Выйти из игры", &"quit")
	save_panel = SavePanel.new()
	center.add_child(save_panel)
	menu_overlay.hide()
	save_notice = _shell(Rect2(0.5, 1, 0, 0), Rect2(-248, -110, 496, 47), STYLES.PANEL, 9)
	save_notice.mouse_filter = Control.MOUSE_FILTER_IGNORE
	save_message = _label("", 15, STYLES.CREAM)
	save_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	save_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	save_notice.add_child(save_message)
	save_notice.hide()
	save_timer = Timer.new()
	save_timer.one_shot = true
	save_timer.timeout.connect(save_notice.hide)
	add_child(save_timer)


func _menu_action_button(box: VBoxContainer, title: String, action: StringName) -> Button:
	var button := _button(title, "", 35)
	button.pressed.connect(func() -> void: menu_action.emit(action))
	box.add_child(button)
	return button


func show_campaign_menu(can_resume: bool, can_recover: bool, active: bool, message: String,
		in_live: bool, confirming: bool, managed := false) -> void:
	if journal_panel != null:
		journal_panel.hide()
	if economy_panel != null:
		economy_panel.hide()
		construction_panel.hide()
	menu_status.text = message
	menu_shell.show()
	save_panel.hide()
	resume_button.visible = in_live and (can_resume or managed) and not confirming
	resume_button.disabled = not can_resume
	saves_button.visible = in_live and managed and not confirming
	weekly_reports_button.visible = in_live and not weekly_mode and not active and not confirming
	weekly_campaign_button.visible = in_live and not weekly_mode and not active and not confirming
	weekly_return_button.visible = in_live and weekly_mode and not confirming
	quit_button.visible = in_live and managed and not confirming
	new_button.visible = in_live
	new_button.text = "Подтвердить новую кампанию" if confirming else "Новая кампания"
	recover_button.visible = in_live and can_recover and not confirming
	menu_close_button.visible = active or confirming
	menu_close_button.text = "Отмена" if confirming else "Закрыть меню"
	menu_overlay.show()

func announce_save(text: String, error := false) -> void:
	save_message.text = text
	save_message.add_theme_color_override("font_color", Color("#ffbc9c") if error else STYLES.CREAM)
	save_notice.show()
	save_timer.start(6.0 if error else 2.8)


func _build_economy(sandbox: bool) -> void:
	economy_panel = EconomyPanel.new()
	_mount(economy_panel, Rect2(0.5, 0.5, 0, 0), Rect2(-496, -282, 992, 564))
	economy_panel.configure(world, sandbox)
	economy_panel.intent.connect(func(action: String, payload: Dictionary) -> void: economy_intent.emit(action, payload))


func _toggle_economy() -> void:
	economy_panel.visible = not economy_panel.visible
	if economy_panel.visible:
		construction_panel.hide()
		journal_panel.hide()
		notice_panel.hide()
		economy_opened.emit()

func _build_construction() -> void:
	construction_panel = ConstructionPanel.new()
	_mount(construction_panel, Rect2(0.5, 0.5, 0, 0), Rect2(-533, -300, 1066, 600))
	construction_panel.configure()


func open_construction(city: Dictionary) -> void:
	journal_panel.hide()
	economy_panel.hide()
	construction_panel.city_id = city["id"]
	construction_panel.portrait.texture = PORTRAITS.get(STYLES.castle_kind(city), PORTRAITS["outpost"])
	construction_panel.status.text = ""
	construction_panel.show()


func update_construction(state: Dictionary, engine: ConstructionEngine, economy: EconomyEngine, locked: bool) -> void:
	_development_state = state
	_refresh_construction_button()
	if construction_panel.visible and state.has("construction"):
		var config := economy.registry.get_version(state["economy"]["active_version"])
		var specialty: String = config["fortresses"][construction_panel.city_id]["specialty"]
		construction_panel.display(state, engine, specialty, locked, config)


func _refresh_construction_button() -> void:
	if construction_button == null:
		return
	var owned := not last_city.is_empty() and campaign.controls(last_city["cell_id"])
	var saved := false
	for building: Dictionary in _development_state.get("construction", {}).get("buildings", {}).values():
		saved = saved or building["city"] == last_city.get("id")
	construction_button.visible = _development_state.has("construction") and (owned or saved)
	construction_button.text = "Развитие крепости" if owned else "Постройки крепости"
