class_name VisualStyle
extends RefCounted

const HEADING := preload("res://assets/fonts/alegreya/Alegreya.ttf")
const BODY := preload("res://assets/fonts/manrope/Manrope.ttf")
const PANEL := preload("res://assets/polish/ui/panel.png")
const BUTTON := preload("res://assets/polish/ui/button.png")
const HOVER := preload("res://assets/polish/ui/hover.png")
const PRESSED := preload("res://assets/polish/ui/pressed.png")
const DISABLED := preload("res://assets/polish/ui/disabled.png")
const GOLD := Color("#efcb84")
const CREAM := Color("#fff1d3")
const MUTED := Color("#e0d9be")

static func frame(texture: Texture2D, margin := 12.0) -> StyleBoxTexture:
	var style := StyleBoxTexture.new()
	style.texture = texture
	for side: Side in [SIDE_LEFT, SIDE_RIGHT, SIDE_TOP, SIDE_BOTTOM]:
		style.set_texture_margin(side, 26)
		style.set_content_margin(side, margin)
	return style


static func plate(texture: Texture2D, margin := 12.0) -> StyleBoxTexture:
	# Horizontal controls use compressed corners; the taller panels use the full ornament.
	var style := frame(texture, margin)
	style.texture_margin_left = 16
	style.texture_margin_right = 16
	style.texture_margin_top = 10
	style.texture_margin_bottom = 10
	return style


static func solid(color: Color, edge: Color = Color.TRANSPARENT) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.border_color = edge
	style.set_border_width_all(1)
	return style


static func make_theme() -> Theme:
	var result := Theme.new()
	var body := FontVariation.new()
	body.base_font = BODY
	body.variation_opentype = {"wght": 670}
	result.default_font = body
	result.default_font_size = 16
	for type: StringName in [&"Button", &"OptionButton", &"CheckButton", &"PopupMenu"]:
		result.set_color(&"font_color", type, CREAM)
		result.set_color(&"font_hover_color", type, CREAM)
		result.set_color(&"font_pressed_color", type, Color("#fff2cc"))
		result.set_color(&"font_hover_pressed_color", type, Color("#fff2cc"))
		result.set_color(&"font_focus_color", type, Color("#fff0bd"))
		result.set_color(&"font_disabled_color", type, Color("#c0b49a"))
	for type: StringName in [&"Button", &"OptionButton"]:
		result.set_stylebox(&"normal", type, plate(BUTTON, 7))
		result.set_stylebox(&"hover", type, plate(HOVER, 7))
		result.set_stylebox(&"pressed", type, plate(PRESSED, 7))
		result.set_stylebox(&"hover_pressed", type, plate(PRESSED, 7))
		result.set_stylebox(&"disabled", type, plate(DISABLED, 7))
		result.set_stylebox(&"focus", type, solid(Color.TRANSPARENT, GOLD))
	result.set_stylebox(&"panel", &"PopupMenu", frame(PANEL, 10))
	result.set_stylebox(&"hover", &"PopupMenu", solid(Color("#354b42"), Color("#8b7249")))
	result.set_stylebox(&"background", &"ProgressBar", solid(Color("#1c2925"), Color("#8b7249")))
	result.set_stylebox(&"fill", &"ProgressBar", solid(Color("#3a9992"), GOLD))
	return result


static func castle_kind(city: Dictionary) -> String:
	match String(city.get("id", "")):
		"kz_pvl_pavlodar":
			return "capital"
		"kz_pvl_bayanaul":
			return "mountain"
		"kz_pvl_aksu":
			return "aksu"
		"kz_pvl_ekibastuz":
			return "ekibastuz"
		"kz_pvl_atameken":
			return "atameken"
		"kz_pvl_irtyshsk":
			return "watch"
		"kz_pvl_aktogay", "kz_pvl_sharbakty":
			return "granary"
		"kz_pvl_akku":
			return "palisade"
		"kz_pvl_terenkol":
			return "outpost"
		_:
			return "fortress"
