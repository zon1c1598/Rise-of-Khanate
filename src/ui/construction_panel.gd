class_name ConstructionPanel
extends PanelContainer

signal purchase(offer: Dictionary)

const ART := {
	"palace": preload("res://assets/construction/palace.webp"),
	"barracks": preload("res://assets/construction/barracks.webp"),
	"farm": preload("res://assets/construction/farm.webp"),
	"market": preload("res://assets/construction/market.webp"),
	"walls": preload("res://assets/construction/walls.webp"),
	"stable": preload("res://assets/construction/stable.webp"),
}
const ORDER := ["palace", "farm", "barracks", "market", "walls", "stable"]

var city_id := ""
var title: Label
var summary: Label
var status: Label
var portrait: TextureRect
var cards: Dictionary = {}
var close_button: Button
var feedback: Tween


func configure() -> void:
	add_theme_stylebox_override("panel", VisualStyle.frame(VisualStyle.PANEL, 17))
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 7)
	add_child(column)
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 15)
	portrait = _image(null, Vector2(144, 78))
	header.add_child(portrait)
	var names := VBoxContainer.new()
	names.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(names)
	title = _text("", 29, VisualStyle.GOLD, true)
	names.add_child(title)
	summary = _text("", 15, VisualStyle.CREAM)
	names.add_child(summary)
	close_button = _button("Закрыть")
	close_button.pressed.connect(hide)
	header.add_child(close_button)
	column.add_child(header)
	var grid := GridContainer.new()
	grid.columns = 3
	grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 9)
	grid.add_theme_constant_override("v_separation", 7)
	column.add_child(grid)
	for type: String in ORDER:
		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.size_flags_vertical = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", VisualStyle.frame(VisualStyle.BUTTON, 8))
		var body := VBoxContainer.new()
		body.add_theme_constant_override("separation", 2)
		card.add_child(body)
		var art := _image(ART[type], Vector2(290, 92))
		art.size_flags_vertical = Control.SIZE_EXPAND_FILL
		body.add_child(art)
		var heading := _text("", 21, VisualStyle.GOLD, true)
		var effect := _text("", 13, VisualStyle.CREAM)
		var reason := _text("", 13, VisualStyle.MUTED)
		body.add_child(heading)
		body.add_child(effect)
		body.add_child(reason)
		var button := _button("")
		body.add_child(button)
		cards[type] = {"heading": heading, "effect": effect, "reason": reason, "button": button, "offer": {}, "art": art}
		button.pressed.connect(func() -> void: purchase.emit(cards[type]["offer"].duplicate()))
		grid.add_child(card)
	status = _text("", 15, Color("#f7cf8a"))
	status.custom_minimum_size.y = 23
	column.add_child(status)
	hide()


func display(state: Dictionary, engine: ConstructionEngine, specialty: String, locked: bool, policy := {}) -> void:
	if not visible:
		return
	var city: Dictionary = engine.world.cities_by_id[city_id]
	var owned := engine.owns(state, city_id)
	var highest := 0
	var catalog := engine.catalog_for(state)
	for type: String in ORDER:
		var spec: Dictionary = catalog["buildings"][type]
		var card: Dictionary = cards[type]
		var offer := engine.quote(state, city_id, type, policy)
		card["offer"] = offer
		var current: int = offer["level"]
		highest = maxi(highest, current)
		card["heading"].text = "%s  ·  %d/%d" % [spec["name"], current, offer["max"]]
		var next := " → %d" % offer["next_effect"] if current < offer["max"] else ""
		card["effect"].text = "%s  %d%s" % [spec["label"], offer["current_effect"], next]
		card["reason"].text = offer["message"] if not offer["ok"] else ("Действует" if current > 0 else "Доступно к постройке")
		card["art"].modulate = Color.WHITE if owned else Color("#99918b")
		card["button"].text = "Уровень максимальный" if current >= offer["max"] else "%s  ·  %s" % [
			"Построить" if current == 0 else "Улучшить",
			("%d золота + %d пров." % [offer["gold"], offer["provisions"]]) if offer["provisions"] else "%d золота" % offer["gold"],
		]
		card["button"].disabled = locked or not offer["ok"]
		if state.has("balance"):
			card["button"].tooltip_text = _effect_details(type, current, offer["max"], catalog)
	title.text = city["name"] + "  ·  Развитие крепости"
	summary.text = "%s  ·  Ранг %s  ·  Развитие %d/5  ·  Казна %d золота  ·  %s" % [
		specialty, city["rank"], highest, state["resources"]["gold"], "Под контролем" if owned else "Эффекты приостановлены"]


static func _effect_details(type: String, level: int, maximum: int, catalog: Dictionary) -> String:
	match type:
		"palace":
			if level >= maximum:
				return "Доступны все улучшения и максимальный склад."
			var extra := EconomyRules.zero()
			for key: String in EconomyRules.RESOURCES:
				extra[key] = int(catalog["warehouses"][key][level + 1]) - int(catalog["warehouses"][key][level])
			return "Склад следующего уровня · " + EconomyRules.describe(extra)
		"walls":
			return "Действует самая сильная стена. За одно событие она защищает до двух клеток."
		"barracks":
			return "Вместе с Аксу и логистикой скидка достигает 6 мощи на клетку."
		"stable":
			return "Конюшни также добавляют до 5 логистики на обоз."
	return ""


func announce(text: String, type := "", animate := true) -> void:
	status.text = text
	if feedback != null:
		feedback.kill()
	if not type.is_empty() and animate:
		var art: TextureRect = cards[type]["art"]
		art.modulate = Color(1.32, 1.13, 0.82)
		feedback = create_tween()
		feedback.tween_property(art, "modulate", Color.WHITE, 0.55).set_trans(Tween.TRANS_CUBIC)


static func _image(texture: Texture2D, dimensions: Vector2) -> TextureRect:
	var picture := TextureRect.new()
	picture.texture = texture
	picture.custom_minimum_size = dimensions
	picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return picture


static func _button(label: String) -> Button:
	var button := Button.new()
	button.text = label
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	button.add_theme_font_override("font", VisualStyle.HEADING)
	button.add_theme_font_size_override("font_size", 18)
	return button


static func _text(label: String, size: int, color: Color, heading := false) -> Label:
	var node := Label.new()
	node.text = label
	node.add_theme_font_size_override("font_size", size)
	node.add_theme_color_override("font_color", color)
	if heading:
		node.add_theme_font_override("font", VisualStyle.HEADING)
	return node
