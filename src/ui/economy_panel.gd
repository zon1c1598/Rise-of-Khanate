class_name EconomyPanel
extends PanelContainer

signal intent(action: String, payload: Dictionary)

const PURPOSE := {
	"gold": "Здания, освоение и обозы",
	"provisions": "Освоение, здания и обозы",
	"power": "Освоение соседних клеток",
	"logistics": "Ограниченная скидка при освоении",
}
const SOURCES := {
	"gold": "Цели развития, казна недели, рынки и крепости",
	"provisions": "Цели развития, казна недели, фермы и крепости",
	"power": "Подтверждённые события и военные крепости",
	"logistics": "Цели развития, обозы, конюшни и крепости",
}
const SPENDING := {
	"gold": "Строительство, обозы и доля в смете освоения",
	"provisions": "Снабжение освоения, построек и обозов",
	"power": "Покупка территорий",
	"logistics": "Скидка на военную мощь при захвате",
}
const ENTRY_NAMES := {
	"legacy_founded": "Начальный капитал", "legacy_captured": "Прежнее приобретение",
	"legacy_test_supply": "Прежнее пополнение", "capture": "Расширение владений",
	"day": "Игровой день", "nutrition": "Синтетическое питание", "strength": "Недельный силовой план",
	"cardio": "Кардио недели", "passive": "Пассивный доход", "convoy": "Снаряжение обоза",
	"fortress_first": "Первый контроль", "fortress_weekly": "Действующая крепость",
	"construction": "Строительство", "building_weekly": "Доход зданий", "sandbox": "Начисление в песочнице", "version": "Версия правил",
}
const CONDITIONS := {
	"active": "активный день", "rest": "отдых", "illness": "болезнь", "leave": "отпуск",
	"missing": "нет данных", "pending": "ожидание", "goal": "цель выполнена",
	"protein": "цель и белок", "partial": "частично", "missed": "цель не выполнена",
	"flex": "гибкий день", "incomplete": "неполные данные", "below_range": "ниже диапазона",
	"above_range": "выше диапазона",
}

var world: WorldDefinition
var summary: Label
var forecast: Label
var list: ItemList
var detail: Label
var strongholds: RichTextLabel
var discount: CheckButton
var status: Label
var profile_selector: OptionButton
var resource_selector: OptionButton
var convoy_button: Button
var rules_dialog: AcceptDialog
var replay_button: Button
var grant_button: Button
var earlier_button: Button
var day_buttons: Array[Button] = []
var _cards: Dictionary = {}
var _turnover: Dictionary = {}
var _entries: Array = []
var _profile_keys := EconomyFixtures.PROFILES.keys()
var _ledger_page := 80


func configure(map: WorldDefinition, sandbox: bool) -> void:
	world = map
	add_theme_stylebox_override("panel", VisualStyle.frame(VisualStyle.PANEL, 19))
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 6)
	add_child(body)
	var heading := HBoxContainer.new()
	heading.add_child(_label("Экономика ханства", 29, VisualStyle.GOLD, true))
	heading.get_child(0).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var close := _button("Закрыть")
	close.pressed.connect(hide)
	var rules_button := _button("Справка")
	rules_button.pressed.connect(_show_rules)
	heading.add_child(rules_button)
	heading.add_child(close)
	body.add_child(heading)
	summary = _label("", 15)
	body.add_child(summary)
	var cards := HBoxContainer.new()
	cards.add_theme_constant_override("separation", 7)
	body.add_child(cards)
	for resource: String in EconomyRules.RESOURCES:
		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", VisualStyle.frame(VisualStyle.BUTTON, 9))
		card.tooltip_text = tool_hint(resource)
		var column := VBoxContainer.new()
		column.add_theme_constant_override("separation", 1)
		card.add_child(column)
		var name := _label(EconomyRules.RESOURCE_NAMES[resource], 19, VisualStyle.GOLD, true)
		column.add_child(name)
		var balance := _label("", 24, VisualStyle.CREAM, true)
		column.add_child(balance)
		var purpose := _label(PURPOSE[resource], 13, VisualStyle.MUTED)
		purpose.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		column.add_child(purpose)
		var turnover := _label("", 12, VisualStyle.GOLD)
		column.add_child(turnover)
		_turnover[resource] = turnover
		_cards[resource] = balance
		cards.add_child(card)
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 15)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(columns)
	var ledger := VBoxContainer.new()
	ledger.custom_minimum_size.x = 505
	ledger.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ledger.add_child(_label("Журнал поступлений и расходов", 21, VisualStyle.GOLD, true))
	list = ItemList.new()
	list.custom_minimum_size = Vector2(520, 145)
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list.add_theme_font_size_override("font_size", 13)
	list.add_theme_color_override("font_color", VisualStyle.CREAM)
	list.add_theme_stylebox_override("selected", VisualStyle.solid(Color("#244547"), Color("#926a37")))
	list.add_theme_stylebox_override("selected_focus", VisualStyle.solid(Color("#315a58"), VisualStyle.GOLD))
	list.item_selected.connect(_on_ledger_select)
	ledger.add_child(list)
	detail = _label("", 13)
	detail.custom_minimum_size.y = 37
	detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ledger.add_child(detail)
	earlier_button = _button("Ранние записи")
	earlier_button.pressed.connect(func() -> void:
		_ledger_page += 80
		_refresh_entries())
	ledger.add_child(earlier_button)
	columns.add_child(ledger)
	var sidebar := VBoxContainer.new()
	sidebar.custom_minimum_size.x = 348
	sidebar.add_child(_label("Возможности и крепости", 21, VisualStyle.GOLD, true))
	forecast = _label("", 14)
	forecast.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sidebar.add_child(forecast)
	discount = CheckButton.new()
	discount.text = "Использовать логистику при захвате"
	discount.add_theme_font_size_override("font_size", 14)
	discount.toggled.connect(func(enabled: bool) -> void: intent.emit("logistics", {"enabled": enabled}))
	sidebar.add_child(discount)
	strongholds = RichTextLabel.new()
	strongholds.custom_minimum_size = Vector2(0, 87)
	strongholds.size_flags_vertical = Control.SIZE_EXPAND_FILL
	strongholds.add_theme_font_size_override("normal_font_size", 13)
	strongholds.add_theme_color_override("default_color", VisualStyle.CREAM)
	sidebar.add_child(strongholds)
	convoy_button = _button("Снарядить обоз")
	convoy_button.pressed.connect(func() -> void: intent.emit("convoy", {}))
	sidebar.add_child(convoy_button)
	columns.add_child(sidebar)
	if sandbox:
		_build_sandbox(body)
	status = _label("", 14, Color("#eac390"))
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size.y = 21
	body.add_child(status)
	hide()


func _build_sandbox(body: VBoxContainer) -> void:
	body.add_child(HSeparator.new())
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.add_child(_label("Песочница", 18, VisualStyle.GOLD, true))
	profile_selector = OptionButton.new()
	profile_selector.custom_minimum_size.x = 179
	for id: String in _profile_keys:
		profile_selector.add_item(EconomyFixtures.PROFILES[id])
	row.add_child(profile_selector)
	for days in [1, 7, 30]:
		var button := _button({1: "День", 7: "Неделя", 30: "Месяц"}[days])
		button.tooltip_text = "%d игровых дней" % days
		button.pressed.connect(func() -> void:
			intent.emit("advance", {"days": days, "profile": _profile_keys[profile_selector.selected]}))
		day_buttons.append(button)
		row.add_child(button)
	replay_button = _button("Повторить событие")
	replay_button.pressed.connect(func() -> void: intent.emit("replay", {}))
	row.add_child(replay_button)
	body.add_child(row)
	var grants := HBoxContainer.new()
	resource_selector = OptionButton.new()
	resource_selector.custom_minimum_size.x = 136
	for resource: String in EconomyRules.RESOURCES:
		resource_selector.add_item(EconomyRules.RESOURCE_NAMES[resource])
	grants.add_child(resource_selector)
	grant_button = _button("Тестовое начисление")
	grant_button.pressed.connect(func() -> void:
		intent.emit("test_supply", {"resource": EconomyRules.RESOURCES[resource_selector.selected]}))
	grants.add_child(grant_button)
	body.add_child(grants)


func show_data(state: Dictionary, engine: EconomyEngine, locked: bool, use_logistics: bool, effects := {}, weekly := {}) -> void:
	if not visible or not state.has("economy"):
		return
	var economic: Dictionary = state["economy"]
	var rules := engine.registry.get_version(economic["active_version"])
	summary.text = "Игровой день %d  ·  правила v%d  ·  %d земель под знаменем" % [
		economic["day"], economic["active_version"], state["holdings"].size(),
	]
	var net := EconomyRules.zero()
	var earned := EconomyRules.zero()
	var spent := EconomyRules.zero()
	var overflow := EconomyRules.zero()
	for row: Dictionary in economic["ledger"]:
		for key: String in EconomyRules.RESOURCES:
			var delta: int = row["delta"][key]
			overflow[key] += int(row.get("overflow", {}).get(key, 0))
			if delta != 0:
				net[key] = delta
				earned[key] += maxi(0, delta)
				spent[key] -= mini(0, delta)
	var capacity := engine.caps(state)
	for key: String in EconomyRules.RESOURCES:
		_cards[key].text = "%d    ·    %+d" % [state["resources"][key], net[key]]
		_cards[key].get_parent().get_parent().tooltip_text = tool_hint(key) + "\nВместимость · %d\nСверх склада за кампанию · %d" % [
			capacity[key], overflow[key]]
		_turnover[key].text = "Приход %d  ·  Расход %d" % [earned[key], spent[key]]
	var remaining: int = world.cells.size() - state["holdings"].size()
	var reachable := 0
	for count in range(1, remaining + 1):
		if not engine.affordable(state["resources"], engine.capture_debit(engine.quote(state, count, use_logistics, effects))).is_empty():
			break
		reachable = count
	forecast.text = "Запасов хватит на %d из %d оставшихся клеток.\nСледующая: %s." % [
		reachable, remaining, EconomyRules.describe(engine.quote(state, 1, use_logistics, effects), false),
	] if remaining > 0 else "Павлодарская область полностью освоена."
	if not weekly.is_empty():
		forecast.text = "Недельное разрешение · осталось %d, предел K %d.\nФактическая смета доступна на карте." % [
			weekly["limits"]["remaining"], weekly["limits"]["hold"]]
		if weekly["reports"].is_empty() or weekly["reports"].back()["status"] != "active":
			locked = true
	discount.set_pressed_no_signal(use_logistics)
	discount.disabled = locked
	var texts: Array[String] = []
	for city in world.cities:
		var entry: Dictionary = rules["fortresses"][city["id"]]
		var owned: bool = city["cell_id"] in state["holdings"]
		if owned or state["fortress_records"].has(city["id"]):
			texts.append("%s · %s · %s\n%s" % ["Под контролем" if owned else "Приостановлено",
				city["name"], entry["specialty"], EconomyRules.describe(entry["weekly"])])
	strongholds.text = "\n\n".join(texts)
	var week: int = maxi(0, economic["day"] - 1) / 7 + 1
	var convoy_done: bool = economic["convoy_week"] == week
	var convoy := engine.convoy_delta(rules, effects)
	var shortfall := engine.affordable(state["resources"], convoy)
	var no_room: bool = state["resources"]["logistics"] + int(convoy["logistics"]) > int(engine.caps(state)["logistics"])
	convoy_button.disabled = locked or convoy_done or not shortfall.is_empty() or no_room
	convoy_button.text = "Обоз уже снаряжён" if convoy_done else "Снарядить обоз"
	convoy_button.tooltip_text = EconomyRules.describe(convoy)
	if not shortfall.is_empty():
		convoy_button.tooltip_text += "\nНе хватает: " + EconomyRules.describe(shortfall, false)
	elif no_room:
		convoy_button.tooltip_text += "\nДля полного груза не хватает места."
	for button in day_buttons:
		button.disabled = locked
	if grant_button != null:
		grant_button.disabled = locked
		replay_button.disabled = locked or economic["day"] == 0
	if _entries != economic["ledger"]:
		_entries = economic["ledger"]
		_refresh_entries()


func _refresh_entries() -> void:
	list.clear()
	var floor := maxi(0, _entries.size() - _ledger_page)
	earlier_button.disabled = floor == 0
	for index in range(_entries.size() - 1, floor - 1, -1):
		var row: Dictionary = _entries[index]
		var title: String = ENTRY_NAMES.get(row["kind"], row["kind"])
		var item := list.add_item("Д%02d · %s · %s" % [row["day"], title, EconomyRules.describe(row["delta"])])
		list.set_item_metadata(item, index)
	if list.item_count > 0:
		list.select(0)
		_on_ledger_select(0)


func _on_ledger_select(index: int) -> void:
	var row: Dictionary = _entries[list.get_item_metadata(index)]
	var description: String = row["detail"]
	if row["kind"].begins_with("fortress"):
		description = world.cities_by_id[row["detail"]]["name"]
	if row["kind"] in ["day", "nutrition"]:
		var translated: Array[String] = []
		for word in description.split(" / "):
			translated.append(CONDITIONS.get(word, word))
		description = " · ".join(translated)
	detail.text = "%s · v%d · %s\nОстатки: %s" % [
		description, row["version"], String(row["date"]).left(10), EconomyRules.describe(row["balance"], false),
	]
	detail.tooltip_text = "Операция %s" % row["operation_id"]


static func tool_hint(resource: String) -> String:
	return "%s\nИсточники · %s\nРасходы · %s" % [PURPOSE[resource], SOURCES[resource], SPENDING[resource]]


static func _button(title: String) -> Button:
	var button := Button.new()
	button.text = title
	button.custom_minimum_size.y = 29
	button.add_theme_font_override("font", VisualStyle.HEADING)
	button.add_theme_font_size_override("font_size", 16)
	return button


static func _label(title: String, size: int, color := VisualStyle.CREAM, heading := false) -> Label:
	var label := Label.new()
	label.text = title
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", size)
	if heading:
		label.add_theme_font_override("font", VisualStyle.HEADING)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label

func _show_rules() -> void:
	if is_instance_valid(rules_dialog):
		return
	var dialog := AcceptDialog.new()
	rules_dialog = dialog
	dialog.title = "Правила кампании"
	dialog.dialog_text = "Наведите на смету, чтобы увидеть базовую цену и скидки.\nКазармы, Аксу и логистика вместе экономят до 6 мощи на клетку.\nПровизия снабжает освоение и стройку, золото входит в обе сметы.\nДворец открывает улучшения и увеличивает склады.\nСтены смягчают независимые игровые отступления.\nПодтверждённое питание учитывается отдельно от тренировок.\nОтдых, болезнь и отсутствие данных сами по себе не вызывают потерь."
	var style := VisualStyle.make_theme()
	style.set_stylebox(&"panel", &"AcceptDialog", VisualStyle.frame(VisualStyle.PANEL, 26))
	var border := VisualStyle.frame(VisualStyle.PANEL, 7)
	border.set_expand_margin(SIDE_TOP, 34)
	style.set_stylebox(&"embedded_border", &"Window", border)
	style.set_font(&"title_font", &"Window", VisualStyle.HEADING)
	style.set_font_size(&"title_font_size", &"Window", 22)
	style.set_color(&"title_color", &"Window", VisualStyle.GOLD)
	dialog.theme = style
	dialog.get_label().add_theme_color_override("font_color", VisualStyle.CREAM)
	dialog.get_label().add_theme_constant_override("line_spacing", 7)
	dialog.get_ok_button().text = "Понятно"
	dialog.confirmed.connect(dialog.queue_free)
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered()
