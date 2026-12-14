extends Control

signal return_to_map
signal settlement_requested(profile: int)

const Demo := preload("res://src/ui/chronicle/weekly_demo.gd")
const Chart := preload("res://src/ui/chronicle/weekly_chart.gd")
const CREST := preload("res://assets/stage02/ui/crest.png")
const POSITIVE := Color("#80d9c6")
const NEGATIVE := Color("#f2a693")
const FINE := Color("#a8b7b0")
const RESOURCE_LABELS := ["Золото", "Провизия", "Военная мощь", "Логистика"]
const AMOUNT_LABELS := ["Начальный\nостаток", "Начислено", "Пассивный\nдоход", "Стройка", "Завоевание",
	"Игровые\nсписания", "Прочее", "Сверх\nсклада", "Конечный\nостаток"]

var demo: Demo
var saved_session: CampaignSession
var linked_campaign := false
var map_logistics := false
var _settling := false
var _profile := 0
var screen := 1
var selected_week := 0
var history_all := false
var history_metric := 0
var stats_metric := 3
var quantity := 1
var _tabs: Array[Button] = []
var _cases: OptionButton
var _content: VBoxContainer
var _scroll: ScrollContainer
var _chart: Control
var _history: ItemList
var _view_history: Array = []
var _buy: Button
var _notice := ""


func _ready() -> void:
	demo = Demo.new(saved_session)
	theme = VisualStyle.make_theme()
	var backdrop := ColorRect.new()
	backdrop.color = Color("#0e191b")
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)

	var margin := MarginContainer.new()
	add_child(margin)
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_margin(margin, 32, 20)
	var main := _column(margin, 12)
	var header := _row(main, 18)
	var crest := TextureRect.new()
	crest.texture = CREST
	crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	crest.custom_minimum_size = Vector2(62, 64)
	header.add_child(crest)
	var brand := _column(header, 0)
	brand.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label(brand, "Летопись ханства", 42, VisualStyle.CREAM, true)
	_label(brand, "Павлодарская область · " + ("сохраняемая тестовая кампания" if saved_session != null else "демонстрационная кампания"), 14, FINE)
	if saved_session == null:
		_cases = OptionButton.new()
		for title in Demo.CASES:
			_cases.add_item(title)
		header.add_child(_cases)
		_cases.custom_minimum_size.x = 247
		_cases.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_cases.item_selected.connect(_reset_demo)
	var back := _button(header, "На карту" if saved_session != null else "Назад в меню", _leave)
	back.size_flags_vertical = Control.SIZE_SHRINK_CENTER

	var navigation := _row(main, 10)
	var titles := ["Текущая неделя", "Последняя завершённая неделя", "История недель", "Статистика государства"]
	for index in titles.size():
		var tab := _button(navigation, titles[index], show_tab.bind(index))
		tab.toggle_mode = true
		tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_tabs.append(tab)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.add_child(_scroll)
	if saved_session == null:
		_reset_demo(0)
	else:
		show_tab(0 if demo.archive.is_empty() else 1)


func _leave() -> void:
	if _settling:
		return
	if saved_session != null:
		return_to_map.emit()
	else:
		get_tree().change_scene_to_file("res://scenes/atlas.tscn")


func settlement_finished(result: Dictionary) -> void:
	_settling = false
	demo.read_saved()
	_notice = "" if result["ok"] else result["message"]
	show_tab(1 if result["ok"] else 0)


func _reset_demo(case_id: int) -> void:
	_cases.select(case_id)
	_notice = ""
	if not demo.reset(case_id):
		_notice = "Не удалось подготовить демонстрационную кампанию."
		show_tab(0)
		return
	history_all = false
	history_metric = 0
	stats_metric = 3
	quantity = 1
	show_tab(0 if demo.archive.is_empty() else 1)


func show_tab(index: int, week := 0) -> void:
	screen = index
	selected_week = week
	for i in _tabs.size():
		_tabs[i].set_pressed_no_signal(i == index)
	_refresh()


func _refresh() -> void:
	if is_instance_valid(_content):
		_scroll.remove_child(_content)
		_content.queue_free()
	_chart = null
	_history = null
	_buy = null
	_content = _column(_scroll, 12)
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.scroll_vertical = 0
	if demo.snapshot.is_empty():
		_label(_content, _notice, 19, NEGATIVE)
		return
	match screen:
		0: _current()
		1: _completed()
		2: _timeline(false)
		3: _timeline(true)


func _current() -> void:
	var report := demo.current()
	var box := _panel(_content, 20)
	var section := _row(box, 12)
	var title := _column(section, 1)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label(title, "Неделя %d" % report["week"], 32, VisualStyle.CREAM, true)
	_label(title, _period(report), 15, FINE)
	_badge(section, "Ожидание данных" if demo.waiting else "Неделя в процессе", VisualStyle.GOLD)
	var text := "Расчёт откроется после получения игровых данных." if demo.waiting else "Следующее недельное начисление ещё не проведено."
	_label(box, text, 16, FINE)
	var actions := _row(box, 10)
	if linked_campaign:
		_label(actions, "Расчёт выполняется при синхронизации с Workout RPG.", 15, FINE)
	elif saved_session != null:
		var profiles := OptionButton.new()
		for caption in WeeklyFixtures.LABELS:
			profiles.add_item(caption)
		profiles.select(_profile)
		profiles.disabled = _settling
		profiles.item_selected.connect(func(index: int): _profile = index)
		actions.add_child(profiles)
	if not linked_campaign:
		var close := _button(actions, "Провести недельный расчёт", _close_week)
		close.disabled = demo.waiting or _settling
		close.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	if saved_session != null:
		_label(box, "Гибкий день доступен с %s" % WeeklyModel.date(demo.snapshot["flex"]["next_day"]), 14, FINE)
		if _settling or not _notice.is_empty():
			_label(box, "Записываем недельный расчёт…" if _settling else _notice, 14, FINE if _settling else NEGATIVE)
	var snapshot: Dictionary = demo.snapshot
	var state: Dictionary = snapshot["campaign"]
	_overview(_content, [["Под контролем", str(state["holdings"].size()), VisualStyle.CREAM],
		["Территориальный предел K", str(snapshot["limits"]["hold"]), VisualStyle.GOLD],
		["Исторический максимум", str(state["historical_max"]), POSITIVE],
		["Возвращено территорий", str(demo.returned_total), POSITIVE]])
	_permission()


func refresh_linked() -> void:
	if linked_campaign:
		demo = Demo.new(saved_session)
		_refresh()


func _completed() -> void:
	if demo.archive.is_empty():
		_empty("История пока пуста", "Первый отчёт появится после недельного расчёта.")
		_button(_content, "Открыть текущую неделю", show_tab.bind(0))
		return
	var report: Dictionary = demo.archive.back() if selected_week == 0 else demo.archive[selected_week - 1]
	var box := _panel(_content, 17)
	var toolbar := _row(box, 12)
	var left := _column(toolbar, 1)
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label(left, "Неделя %d" % report["week"], 31, VisualStyle.CREAM, true)
	_label(left, _period(report), 14, FINE)
	var outcome := _outcome(report)
	_badge(toolbar, "Расчёт завершён · " + outcome[0], outcome[1])
	if selected_week > 0:
		_button(toolbar, "К истории", show_tab.bind(2))
	var result: int = report["net_territories"]
	_overview(_content, [["Владения", "%d → %d" % [report["start"]["territories"], report["end"]["territories"]], VisualStyle.CREAM],
		["Чистое изменение", _signed(result), _tone(result)],
		["Территориальный предел K", "%d  (%s)" % [report["K"], _signed(report["K"] - report["previous_K"])], VisualStyle.GOLD],
		["Разрешено / использовано / осталось", "%d / %d / %d" % [report["quota_granted"], report["acquired_count"], report["quota_remaining"]], VisualStyle.CREAM]])
	var details := _panel(_content, 16)
	var line := _row(details, 24)
	_label(line, "Завоёвано  +%d" % report["acquired_count"], 16, POSITIVE if report["acquired_count"] else FINE)
	_label(line, "Потеряно  −%d" % report["lost_count"], 16, NEGATIVE if report["lost_count"] else FINE)
	_label(line, "Доступно по пределу  %d" % _available_cells(report), 16, VisualStyle.GOLD)
	_label(details, "Потерянные крепости · %s" % _fortress_names(report["lost_fortresses"]), 14, NEGATIVE if not report["lost_fortresses"].is_empty() else FINE)
	_label(details, "Возвращённые крепости · %s" % _fortress_names(report["returned_fortresses"]), 14, POSITIVE if not report["returned_fortresses"].is_empty() else FINE)
	_resources(report)


func _resources(report: Dictionary) -> void:
	var box := _panel(_content, 16)
	_label(box, "Движение ресурсов", 25, VisualStyle.CREAM, true)
	var grid := GridContainer.new()
	grid.columns = 10
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 8)
	box.add_child(grid)
	var first := _label(grid, "Ресурс", 14, VisualStyle.GOLD)
	first.custom_minimum_size.x = 130
	for title in AMOUNT_LABELS:
		_cell(grid, title, 14, VisualStyle.GOLD)
	for i in EconomyRules.RESOURCES.size():
		var values: Dictionary = report["resource_rows"][EconomyRules.RESOURCES[i]]
		_label(grid, RESOURCE_LABELS[i], 16, VisualStyle.CREAM)
		for key in Demo.RESOURCE_COLUMNS:
			var amount: int = values[key]
			var sign := ""
			var color := VisualStyle.CREAM
			if key not in ["start", "end"]:
				if amount == 0:
					color = FINE
				elif key in ["earned", "passive"]:
					sign = "+"
					color = POSITIVE
				else:
					sign = "−" if key != "overflow" else ""
					color = NEGATIVE if key != "overflow" else VisualStyle.GOLD
			_cell(grid, sign + _amount(amount), 16, color)
	_label(box, "Переполнение показывает начисления сверх вместимости склада. В конечный остаток они не входят.", 13, FINE)


func _permission() -> void:
	var box := _panel(_content, 20)
	_label(box, "Разрешение на завоевание", 24, VisualStyle.CREAM, true)
	var line := _row(box, 12)
	var last: Dictionary = {} if demo.archive.is_empty() else demo.archive.back()
	_label(line, "Выдано  %d" % last.get("quota_granted", 0), 16, VisualStyle.GOLD)
	_label(line, "Использовано  %d" % last.get("acquired_count", 0), 16)
	_label(line, "Остаток  %d" % last.get("quota_remaining", 0), 16)
	var affordable := 0
	for amount in range(TerritoryCampaign.MAX_BATCH, 0, -1):
		if _quote(amount).get("ok", false):
			affordable = amount
			break
	_label(line, "Свободно по K  %d" % _available_cells(last), 16, POSITIVE)
	_label(line, "Доступно за ход  %d" % affordable, 16, POSITIVE)
	if saved_session != null:
		var next := _quote(1)
		_label(box, demo.purchase_message(next), 14, POSITIVE if next.get("ok", false) else FINE)
		_label(box, "Смета и захват доступны на карте.", 14, FINE)
		return
	var controls := _row(box, 10)
	var choices := OptionButton.new()
	for amount in range(1, TerritoryCampaign.MAX_BATCH + 1):
		choices.add_item("%d %s" % [amount, "клетка" if amount == 1 else ("клетки" if amount < 5 else "клеток")])
	choices.select(quantity - 1)
	controls.add_child(choices)
	choices.item_selected.connect(_choose_quantity)
	var offer := demo.quote(quantity)
	_buy = _button(controls, "Завоевать", _buy_cells.bind(offer))
	_buy.disabled = not offer.get("ok", false)
	if not _buy.disabled:
		var price: Dictionary = offer["price"]
		var tooltip := "База мощи %d · скидка владений %d · логистика %d" % [
			price["base"], price["standing_discount"], price["logistics_discount"]]
		var cost := _label(controls, "Смета · %d мощи / %d провизии / %d золота / %d логистики" % [
			price["power"], price["provisions"], price["gold"], price["logistics"]], 15)
		cost.tooltip_text = tooltip
		_buy.tooltip_text = tooltip
	var message := _notice if not _notice.is_empty() else demo.purchase_message(offer)
	_label(box, message, 14, POSITIVE if offer.get("ok", false) else FINE)


func _timeline(stats: bool) -> void:
	if stats:
		var state: Dictionary = demo.snapshot["campaign"]
		_overview(_content, [["Исторический максимум", str(state["historical_max"]), POSITIVE],
			["Возвращено территорий всего", str(demo.returned_total), POSITIVE],
			["Завершённых недель", str(demo.archive.size()), VisualStyle.CREAM],
			["Сейчас под контролем", "%d / %d" % [state["holdings"].size(), demo.world.cells.size()], VisualStyle.GOLD]])
	if demo.archive.is_empty():
		_empty("История пока пуста", "Для графиков нужен хотя бы один недельный расчёт.")
		return
	var box := _panel(_content, 18)
	var header := _row(box, 10)
	var heading := _label(header, "Динамика государства" if stats else "История расчётов", 27, VisualStyle.CREAM, true)
	heading.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var periods := OptionButton.new()
	periods.add_item("Последние 12 недель")
	periods.add_item("Вся история · %d" % demo.archive.size())
	periods.select(int(history_all))
	periods.item_selected.connect(_choose_range)
	header.add_child(periods)
	var metrics := OptionButton.new()
	for label in ["Территории и предел K", "Крепости", "Завоевания и потери", "Ресурсы"]:
		metrics.add_item(label)
	var metric := stats_metric if stats else history_metric
	metrics.select(metric)
	metrics.item_selected.connect(_choose_metric)
	header.add_child(metrics)

	var layout := _row(box, 14)
	var cut := 0 if history_all else maxi(0, demo.archive.size() - 12)
	_view_history = demo.archive.slice(cut)
	_chart = Chart.new()
	_chart.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	layout.add_child(_chart)
	_chart.show_series(_view_history, metric)
	if not stats:
		var side := _column(layout, 8)
		side.custom_minimum_size.x = 320
		side.size_flags_vertical = Control.SIZE_FILL
		_history = ItemList.new()
		_history.size_flags_vertical = Control.SIZE_EXPAND_FILL
		_history.auto_height = false
		_history.add_theme_font_size_override("font_size", 14)
		side.add_child(_history)
		for report in _view_history:
			_history.add_item("Нед. %d · %d земель · %s" % [report["week"], report["end"]["territories"], _signed(report["net_territories"])])
			_history.set_item_custom_fg_color(_history.item_count - 1, _outcome(report)[1])
		_history.select(_history.item_count - 1)
		_history.ensure_current_is_visible()
		_history.item_activated.connect(_open_history_week)
		_button(side, "Открыть отчёт", _open_selected_history)
	_label(box, "Недели %d–%d · %d расчётов" % [_view_history.front()["week"], _view_history.back()["week"], _view_history.size()], 14, FINE)


func _empty(title: String, text: String) -> void:
	var panel := _panel(_content, 24)
	_label(panel, title, 28, VisualStyle.CREAM, true)
	_label(panel, text, 16, FINE)


func _available_cells(report: Dictionary) -> int:
	if report.is_empty() or report["status"] != "active":
		return 0
	return mini(report["available_for_capture"], demo.world.cells.size() - report["end"]["territories"])


func _quote(amount: int) -> Dictionary:
	return demo.quote(amount) if saved_session == null else saved_session.weekly_quote(amount, map_logistics)


func _close_week() -> void:
	if saved_session != null:
		if not _settling:
			_settling = true
			_refresh()
			settlement_requested.emit(_profile)
		return
	if demo.close_week():
		_notice = ""
		show_tab(1)
	else:
		_notice = "Не удалось провести расчёт. Проверьте состояние недели."
		_refresh()


func _choose_quantity(index: int) -> void:
	quantity = index + 1
	_notice = ""
	_refresh()


func _buy_cells(offer: Dictionary) -> void:
	_notice = "Захват внесён в недельный отчёт." if demo.buy(offer) else "Захват не проведён. Проверьте новую смету."
	_refresh()


func _choose_range(index: int) -> void:
	history_all = index == 1
	_refresh()


func _choose_metric(index: int) -> void:
	if screen == 3:
		stats_metric = index
	else:
		history_metric = index
	_chart.show_series(_view_history, index)


func _open_selected_history() -> void:
	var indices := _history.get_selected_items()
	if not indices.is_empty():
		_open_history_week(indices[0])


func _open_history_week(index: int) -> void:
	show_tab(1, _view_history[index]["week"])


func _fortress_names(ids: Array) -> String:
	var names := PackedStringArray()
	for id in ids:
		names.append(demo.world.cities_by_id[id]["name"])
	return "—" if names.is_empty() else ", ".join(names)


static func _period(report: Dictionary) -> String:
	return "%s — %s" % [report["starts_on"], report["ends_on"]]


static func _tone(value: int) -> Color:
	return POSITIVE if value > 0 else (NEGATIVE if value < 0 else FINE)


static func _outcome(report: Dictionary) -> Array:
	if report["status"] == "frozen":
		return ["Нейтральная неделя", FINE]
	if report["lost_count"] > 0:
		return ["Территориальные потери", NEGATIVE]
	if report["net_territories"] > 0:
		return ["Рост владений", POSITIVE]
	return ["Без изменения владений", FINE]


static func _signed(value: int) -> String:
	return "+%s" % _amount(value) if value > 0 else ("−%s" % _amount(-value) if value < 0 else "0")


static func _amount(value: int) -> String:
	var text := str(value)
	var chunks := PackedStringArray()
	while text.length() > 3:
		chunks.insert(0, text.right(3))
		text = text.left(-3)
	chunks.insert(0, text)
	return " ".join(chunks)


func _overview(parent: Control, items: Array) -> void:
	var row := _row(parent, 10)
	for card: Array in items:
		var panel := PanelContainer.new()
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		panel.add_theme_stylebox_override("panel", VisualStyle.solid(Color("#192828"), Color("#665736")))
		row.add_child(panel)
		var margin := MarginContainer.new()
		_margin(margin, 14, 9)
		panel.add_child(margin)
		var column := _column(margin, 0)
		_label(column, card[0], 13, FINE)
		_label(column, card[1], 29, card[2], true)


func _panel(parent: Control, padding: int) -> VBoxContainer:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", VisualStyle.frame(VisualStyle.PANEL, padding))
	parent.add_child(card)
	return _column(card, 7)


func _badge(parent: Control, caption: String, color: Color) -> void:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", VisualStyle.solid(Color("#222f2d"), color.darkened(0.48)))
	panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	parent.add_child(panel)
	var margin := MarginContainer.new()
	_margin(margin, 13, 7)
	panel.add_child(margin)
	_label(margin, caption, 14, color)


static func _margin(control: MarginContainer, horizontal: int, vertical: int) -> void:
	control.add_theme_constant_override("margin_left", horizontal)
	control.add_theme_constant_override("margin_right", horizontal)
	control.add_theme_constant_override("margin_top", vertical)
	control.add_theme_constant_override("margin_bottom", vertical)


static func _column(parent: Control, separation: int) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", separation)
	parent.add_child(box)
	return box


static func _row(parent: Control, separation: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", separation)
	parent.add_child(row)
	return row


static func _label(parent: Control, value: String, font_size: int, color := VisualStyle.CREAM, heading := false) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	if heading:
		label.add_theme_font_override("font", VisualStyle.HEADING)
	parent.add_child(label)
	return label


static func _cell(parent: Control, value: String, font_size: int, color: Color) -> void:
	var label := _label(parent, value, font_size, color)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.custom_minimum_size.x = 68


static func _button(parent: Control, title: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = title
	button.custom_minimum_size.y = 40
	button.pressed.connect(action)
	parent.add_child(button)
	return button
