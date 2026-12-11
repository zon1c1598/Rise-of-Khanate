extends Node2D

const CAPITAL := "kz_pvl_pavlodar"

@onready var layers := $MapLayers
@onready var camera := $Camera2D
@onready var labels := $MapAnnotations/Labels
@onready var hud := $Interface/HUD

var world := WorldDefinition.new()
var selected_city: Dictionary = {}
var selected_cell: Dictionary = {}
var loaded := false
var drag_button := MOUSE_BUTTON_NONE


func _ready() -> void:
	if not world.load_map():
		hud.show_error()
		return
	layers.configure(world)
	camera.configure(world.bounds)
	labels.configure(world, camera)
	hud.configure(world)
	hud.layer_changed.connect(_on_layer_changed)
	hud.city_requested.connect(focus_city)
	hud.fit_requested.connect(camera.fit_region)
	hud.capital_requested.connect(focus_city.bind(CAPITAL))
	select_city(world.cities_by_id[CAPITAL])
	loaded = true


func focus_city(id: String) -> void:
	if world.cities_by_id.has(id):
		var city: Dictionary = world.cities_by_id[id]
		select_city(city)
		camera.focus_on(city["position"])


func select_city(city: Dictionary) -> void:
	_apply_selection(city, world.cells_by_id[city["cell_id"]])


func _apply_selection(city: Dictionary, cell: Dictionary) -> void:
	selected_city = city
	selected_cell = cell
	labels.selected_id = city.get("id", "")
	layers.select_cell(cell)
	hud.show_selection(city, cell, world.expansion_order.find(cell.get("id", "")) + 1)


func select_at(screen_position: Vector2) -> void:
	var city: Dictionary = labels.label_at(screen_position)
	var position_at_cursor := get_viewport().get_canvas_transform().affine_inverse() * screen_position
	if city.is_empty() and labels.labels_enabled:
		city = world.city_at(position_at_cursor, 11.0 / camera.zoom.x)
	if city.is_empty():
		_apply_selection({}, world.cell_at(position_at_cursor))
	else:
		select_city(city)


func _on_layer_changed(id: StringName, enabled: bool) -> void:
	if id == &"settlements":
		labels.labels_enabled = enabled
	elif id == &"water":
		labels.water_enabled = enabled
	elif id == &"order":
		labels.order_enabled = enabled
	layers.set_layer(id, enabled)


func _process(delta: float) -> void:
	if not loaded:
		return
	var ui: Control = get_viewport().gui_get_hovered_control()
	hud.show_cursor(get_global_mouse_position(), ui == null)
	if not get_window().has_focus():
		drag_button = MOUSE_BUTTON_NONE
		return
	var movement := Vector2(
		float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
		float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W))
	)
	if movement != Vector2.ZERO and not get_window().gui_get_focus_owner() is OptionButton:
		camera.pan(-movement.normalized() * 410.0 * delta)


func _input(event: InputEvent) -> void:
	if loaded and drag_button != MOUSE_BUTTON_NONE:
		if event is InputEventMouseButton and event.button_index == drag_button and not event.pressed:
			drag_button = MOUSE_BUTTON_NONE
			get_viewport().set_input_as_handled()
		elif event is InputEventMouseMotion:
			camera.pan(event.relative)
			get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if not loaded:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_HOME:
		camera.fit_region()
		get_viewport().set_input_as_handled()
	if not event is InputEventMouseButton or not event.pressed:
		return
	match event.button_index:
		MOUSE_BUTTON_WHEEL_UP:
			camera.zoom_at(event.position, 1.23)
		MOUSE_BUTTON_WHEEL_DOWN:
			camera.zoom_at(event.position, 1.0 / 1.23)
		MOUSE_BUTTON_MIDDLE, MOUSE_BUTTON_RIGHT:
			drag_button = event.button_index
		MOUSE_BUTTON_LEFT:
			select_at(event.position)
		_:
			return
	get_viewport().set_input_as_handled()
