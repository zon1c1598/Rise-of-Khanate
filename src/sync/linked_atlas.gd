extends "res://src/map/atlas.gd"
## Entry point for the isolated linked synthetic campaign.

var sync := LinkedCampaign.new()
var status_label: Label
var info_label: Label
var pairing_label: Label
var pair_button: Button
var sync_button: Button
var disconnect_button: Button
var checkpoint_button: Button
var genesis_button: Button
var close_button: Button
var first_monday: LineEdit
var qr: TextureRect
var ui_busy := false
var _init_finished := false
var _periodic := true
var _ticks := 0
var _initial_map := true


func _ready() -> void:
	slot_path = LinkedCampaign.SLOT
	super._ready()
	if not loaded:
		return
	_build_sync_menu()
	_open_menu()
	add_child(sync)
	sync.installed.connect(_installed)
	sync.status_changed.connect(_status)
	var pin := ""
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--sync-key-id="):
			pin = arg.trim_prefix("--sync-key-id=")
		if arg == "--sync-manual":
			_periodic = false
	await sync.initialize(session, pin)
	_init_finished = true
	_status(sync.status)
	var timer := Timer.new()
	timer.wait_time = 1.0
	timer.timeout.connect(_tick)
	add_child(timer)
	timer.start()


func _build_sync_menu() -> void:
	hud.menu_shell.hide()
	hud.menu_button.text = "Синхронизация"
	hud.menu_button.tooltip_text = "Связь с Workout RPG и контрольная точка"
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hud.menu_overlay.add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size.x = 490
	panel.theme = VisualStyle.make_theme()
	center.add_child(panel)
	var border := MarginContainer.new()
	for side: String in ["left", "right", "top", "bottom"]:
		border.add_theme_constant_override("margin_" + side, 24)
	panel.add_child(border)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 10)
	border.add_child(stack)
	var heading := Label.new()
	heading.text = "Workout RPG · тестовая связь"
	heading.add_theme_font_size_override("font_size", 26)
	stack.add_child(heading)
	status_label = Label.new()
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.custom_minimum_size.x = 442
	stack.add_child(status_label)
	info_label = Label.new()
	info_label.add_theme_color_override("font_color", VisualStyle.GOLD)
	stack.add_child(info_label)
	pair_button = _link_button(stack, "Привязать компьютер", _pair)
	qr = TextureRect.new()
	qr.custom_minimum_size = Vector2(180, 180)
	qr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	qr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	qr.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	stack.add_child(qr)
	qr.hide()
	pairing_label = Label.new()
	pairing_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	stack.add_child(pairing_label)
	pairing_label.hide()
	first_monday = LineEdit.new()
	first_monday.placeholder_text = "Понедельник первой недели · ГГГГ-ММ-ДД"
	first_monday.max_length = 10
	stack.add_child(first_monday)
	genesis_button = _link_button(stack, "Создать связанный мир", _enroll)
	sync_button = _link_button(stack, "Сверить с сервером", _synchronize)
	checkpoint_button = _link_button(stack, "Сохранить подтверждённую контрольную точку", _checkpoint)
	disconnect_button = _link_button(stack, "Отключить компьютер", _disconnect)
	close_button = _link_button(stack, "На карту", hud.menu_overlay.hide)
	_link_button(stack, "Выйти", _shutdown)
	_status("Открываем отдельный слот…")


func _link_button(parent: Control, caption: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = caption
	button.custom_minimum_size.y = 32
	button.pressed.connect(action)
	parent.add_child(button)
	return button


func _open_menu() -> void:
	if status_label == null:
		return
	hud.journal_panel.hide()
	hud.economy_panel.hide()
	hud.construction_panel.hide()
	hud.menu_overlay.show()
	_status(sync.status)


func _on_menu_action(action: StringName) -> void:
	if action == &"chronicle" and not session.state.is_empty() and not is_instance_valid(_chronicle):
		_open_weekly_chronicle()


func _open_weekly_chronicle() -> void:
	hud.journal_panel.hide()
	hud.economy_panel.hide()
	hud.construction_panel.hide()
	_chronicle = CHRONICLE_SCENE.instantiate()
	_chronicle.saved_session = session
	_chronicle.linked_campaign = true
	_chronicle.map_logistics = _use_logistics
	_chronicle.return_to_map.connect(_close_weekly_chronicle)
	$Interface.add_child(_chronicle)


func _installed(result: Dictionary) -> void:
	if _initial_map:
		_initial_map = false
		var open: bool = hud.menu_overlay.visible
		_activate_session()
		hud.menu_overlay.visible = open
	elif result.get("cells", []).is_empty():
		campaign.reset(session.state["holdings"])
	else:
		campaign.present(session.state["holdings"], result["cells"])
	if not result.get("events", []).is_empty():
		hud.show_live_events(result["events"])
	if is_instance_valid(_chronicle):
		_chronicle.refresh_linked()
	_refresh_campaign()


func _refresh_campaign() -> void:
	var locked := _input_locked
	_input_locked = _input_locked or not sync.can_write()
	super._refresh_campaign()
	_input_locked = locked
	if not session.state.is_empty() and not sync.can_write():
		hud.set_operation_hint("Операции требуют подтверждения Worker.")
	hud.menu_button.disabled = false


func _status(message: String) -> void:
	if status_label == null:
		return
	var linked := not sync.authority.refresh.is_empty()
	var waiting := not sync.transport.pairing.is_empty()
	var known := not sync.active.is_empty()
	var running := ui_busy or sync.busy or not _init_finished or not sync.available
	status_label.text = message
	if not sync.last_sync.is_empty():
		info_label.text = "Последняя сверка · " + _utc(sync.last_sync)
	elif known:
		info_label.text = "Подтверждённая точка · " + _utc(sync.active["issued_at"])
	else:
		info_label.text = "Связанный мир ещё не открыт"
	pair_button.visible = not linked and not waiting
	pair_button.disabled = running
	sync_button.visible = linked
	sync_button.disabled = running
	var uninitialized := linked and not known and sync.online and not FileAccess.file_exists(LinkedCampaign.JOURNAL)
	first_monday.visible = uninitialized
	genesis_button.visible = uninitialized
	genesis_button.disabled = running
	checkpoint_button.visible = linked and known
	checkpoint_button.disabled = running or not sync.online
	disconnect_button.visible = linked
	disconnect_button.disabled = running
	close_button.disabled = not known
	if not session.state.is_empty():
		_refresh_campaign()
		if not hud.menu_overlay.visible and not sync.online:
			hud.set_operation_hint("Доступна подтверждённая карта. " + info_label.text)


static func _utc(timestamp: String) -> String:
	return timestamp.left(19).replace("T", " ") + " UTC"


func _pair() -> void:
	if ui_busy or sync.busy:
		return
	ui_busy = true
	_status("Запрашиваем временный код…")
	if await sync.trusted_key():
		var reply := await sync.transport.start_pairing()
		if not reply.is_empty():
			var image := Image.new()
			if image.load_svg_from_string(reply["qr"], 4.0) == OK:
				qr.texture = ImageTexture.create_from_image(image)
				qr.show()
			_pairing_countdown()
			sync._note("Откройте подтверждение кода в настройках Workout RPG.")
		else:
			sync._note("Не удалось получить временный код.")
	else:
		sync._note("Нужен доступный Worker с заданным публичным ключом.")
	ui_busy = false
	_status(sync.status)


func _pairing_countdown() -> void:
	var seconds := maxi(0, ceili(float(sync.transport.deadline - Time.get_ticks_msec()) / 1000.0))
	pairing_label.text = "Код  %s   ·   %02d:%02d" % [sync.transport.pairing["user_code"], seconds / 60, seconds % 60]
	pairing_label.show()


func _tick() -> void:
	if ui_busy or sync.busy or _quitting:
		return
	if not sync.transport.pairing.is_empty():
		_pairing_countdown()
		ui_busy = true
		var reply := await sync.transport.poll()
		ui_busy = false
		if sync.transport.pairing.is_empty():
			qr.texture = null
			qr.hide()
			pairing_label.hide()
			pairing_label.text = ""
			match reply:
				"approved":
					await _synchronize()
				"access_denied":
					sync._note("Привязка отклонена в Workout RPG.")
				"vault":
					sync._note("Полномочия не сохранены. Повторите привязку.")
				_:
					sync._note("Код истёк. Запросите новый.")
		return
	_ticks += 1
	if _periodic and _ticks >= 15 and not sync.authority.refresh.is_empty() and not _input_locked:
		_ticks = 0
		await _synchronize()


func _synchronize() -> void:
	await sync.synchronize()


func _enroll() -> void:
	await sync.synchronize(first_monday.text.strip_edges())


func _checkpoint() -> void:
	await sync.save_confirmed()


func _disconnect() -> void:
	if ui_busy or sync.busy:
		return
	ui_busy = true
	_status("Отключаем компьютер…")
	var disconnected := await sync.transport.disconnect_pc()
	ui_busy = false
	sync._note("Компьютер отключён. Подтверждённый снимок доступен." if disconnected \
		else "Отзыв доступа не подтверждён. Попробуйте ещё раз при наличии связи.")


func _commit(command: Dictionary) -> Dictionary:
	return await sync.perform(command, _save_view())


func _autosave(now: int) -> void:
	# Presentation is included with the next confirmed game operation.
	_next_autosave = now + AUTOSAVE_MS


func _shutdown() -> void:
	if ui_busy or sync.busy:
		return
	_quitting = true
	get_tree().quit()
