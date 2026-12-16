extends "res://src/map/atlas.gd"
## Entry point for the isolated linked synthetic campaign.

var _compact_protocol := "--sync-compact" in OS.get_cmdline_user_args()
var sync: LinkedCampaign = CompactLinkedCampaign.new() if _compact_protocol else LinkedCampaign.new()
var _notice_path := (CompactLinkedCampaign.ROOT_V2 if _compact_protocol else LinkedCampaign.ROOT) + "/shown-weeks.json"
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
var _sync_panel: PanelContainer
var _summary: PanelContainer
var _summary_body: Label
var _summary_title: Label
var _summary_week := 0
var _notices: Array[Dictionary] = []
var _notice_revisions := {}
var _details: Label
var _copy: Button
var _chronicle_button: Button
var _disconnect_confirm: ConfirmationDialog
var _expired := false


func _ready() -> void:
	slot_path = CompactLinkedCampaign.SLOT_V2 if _compact_protocol else LinkedCampaign.SLOT
	super._ready()
	if not loaded:
		return
	_build_sync_menu()
	_notice_revisions = LinkedCampaign._read_json(_notice_path)
	_open_menu()
	add_child(sync)
	sync.installed.connect(_installed)
	sync.status_changed.connect(_status)
	var pin := ""
	var local_https := ""
	var local_certificate := ""
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--sync-key-id="):
			pin = arg.trim_prefix("--sync-key-id=")
		elif arg.begins_with("--sync-origin="):
			var origin := arg.trim_prefix("--sync-origin=")
			if SyncWire.matches(origin, "^https://[a-z0-9][a-z0-9.-]*[.]workers[.]dev$") \
					or SyncWire.matches(origin, "^http://localhost:[1-9][0-9]{0,4}$"):
				sync.transport.origin = origin
			elif SyncWire.matches(origin, "^https://localhost:[1-9][0-9]{0,4}$"):
				local_https = origin
		elif arg.begins_with("--sync-ca="):
			local_certificate = arg.trim_prefix("--sync-ca=")
		if arg == "--sync-manual":
			_periodic = false
	if not local_https.is_empty():
		var certificate := X509Certificate.new()
		if not _compact_protocol or local_certificate.is_empty() or certificate.load(local_certificate) != OK:
			_status("Для локального HTTPS требуется сертификат этого стенда.")
			return
		sync.transport.origin = local_https
		sync.transport.local_tls = TLSOptions.client(certificate, "localhost")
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
	_sync_panel = _frame(center, 850)
	var stack := _stack(_sync_panel)
	_title(stack, "Синхронизация с Workout RPG")
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 24)
	stack.add_child(columns)
	var overview := _stack(columns)
	overview.custom_minimum_size.x = 350
	overview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var actions := _stack(columns)
	actions.custom_minimum_size.x = 360
	actions.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label = _caption(overview, "")
	status_label.add_theme_color_override("font_color", VisualStyle.GOLD)
	info_label = _caption(overview, "")
	_details = _caption(overview, "")
	pair_button = _link_button(actions, "Привязать компьютер", _pair)
	qr = TextureRect.new()
	qr.custom_minimum_size = Vector2(176, 176)
	qr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	qr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	qr.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	actions.add_child(qr)
	qr.hide()
	pairing_label = _caption(actions, "")
	pairing_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pairing_label.hide()
	_copy = _link_button(actions, "Скопировать код", _copy_pair_code)
	first_monday = LineEdit.new()
	first_monday.placeholder_text = "Первая неделя · ГГГГ-ММ-ДД"
	first_monday.text = WeeklyModel.date(LinkedCampaign.calendar_monday() - 7)
	first_monday.max_length = 10
	actions.add_child(first_monday)
	genesis_button = _link_button(actions, "Создать связанный мир", _enroll)
	sync_button = _link_button(actions, "Синхронизировать сейчас", _synchronize)
	_chronicle_button = _link_button(actions, "Открыть летопись", _open_weekly_chronicle)
	checkpoint_button = _link_button(actions, "Подтвердить контрольную точку", _checkpoint)
	disconnect_button = _link_button(actions, "Отключить компьютер", func() -> void:
		_disconnect_confirm.popup_centered())
	var footer := HBoxContainer.new()
	stack.add_child(footer)
	close_button = _link_button(footer, "На карту", hud.menu_overlay.hide)
	_link_button(footer, "Выйти из игры", _shutdown)
	_disconnect_confirm = ConfirmationDialog.new()
	_disconnect_confirm.title = "Отключение компьютера"
	_disconnect_confirm.dialog_text = "Подтверждённая карта останется доступна. Для следующей синхронизации потребуется код привязки."
	_disconnect_confirm.ok_button_text = "Отключить"
	_disconnect_confirm.cancel_button_text = "Назад"
	_disconnect_confirm.confirmed.connect(_disconnect)
	add_child(_disconnect_confirm)
	_build_summary(center)
	_status("Проверяем связанную кампанию…")


func _frame(parent: Control, width: float) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.custom_minimum_size.x = width
	panel.theme = VisualStyle.make_theme()
	panel.add_theme_stylebox_override("panel", VisualStyle.frame(VisualStyle.PANEL, 22))
	parent.add_child(panel)
	return panel


func _stack(parent: Control) -> VBoxContainer:
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 11)
	parent.add_child(stack)
	return stack


func _caption(parent: Control, value: String) -> Label:
	var label := Label.new()
	label.text = value
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label


func _title(parent: Control, value: String) -> Label:
	var label := _caption(parent, value)
	label.add_theme_font_override("font", VisualStyle.HEADING)
	label.add_theme_font_size_override("font_size", 36)
	label.add_theme_color_override("font_color", VisualStyle.CREAM)
	return label


func _build_summary(center: Control) -> void:
	_summary = _frame(center, 820)
	var stack := _stack(_summary)
	_summary_title = _title(stack, "")
	_summary_body = _caption(stack, "")
	_summary_body.custom_minimum_size.x = 755
	_summary_body.add_theme_constant_override("line_spacing", 8)
	var buttons := HBoxContainer.new()
	stack.add_child(buttons)
	_link_button(buttons, "Полный отчёт", _show_full_report)
	_link_button(buttons, "Продолжить", _dismiss_summary)
	_summary.hide()


func _copy_pair_code() -> void:
	if Time.get_ticks_msec() < sync.transport.deadline and not sync.transport.pairing.is_empty():
		DisplayServer.clipboard_set(sync.transport.pairing["user_code"])
		status_label.text = "Код скопирован. Вставьте его в Workout RPG."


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
	hud.menu_overlay.hide()
	if is_instance_valid(_chronicle):
		return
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
	var opening := _initial_map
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
	_queue_summaries(opening)


func _queue_summaries(opening: bool) -> void:
	var world_id: String = session.state["campaign_id"]
	var archive: Array = session.weekly["archive"]
	if opening and not _notice_revisions.has(world_id):
		_notice_revisions[world_id] = archive.size()
		LinkedCampaign._write_json(_notice_path, _notice_revisions)
		return
	var queued_through := int(_notice_revisions.get(world_id, 0))
	if not _notices.is_empty():
		queued_through = maxi(queued_through, _notices.back()["week"])
	for report: Dictionary in archive.slice(queued_through):
		_notices.append(report)
	if _summary_week == 0:
		_show_summary()


func _show_summary() -> void:
	if _notices.is_empty():
		return
	var report: Dictionary = _notices.pop_front()
	var world_id: String = session.state["campaign_id"]
	_notice_revisions[world_id] = report["week"]
	if not LinkedCampaign._write_json(_notice_path, _notice_revisions):
		return
	_summary_week = report["week"]
	_summary_title.text = "Итоги недели %d" % _summary_week
	var before: Dictionary = report["start"]
	var after: Dictionary = report["end"]
	var gained: Array = after["fortresses"].filter(func(id): return id not in before["fortresses"])
	var lost: Array = before["fortresses"].filter(func(id): return id not in after["fortresses"])
	_summary_body.text = "\n".join([
		"%s — %s" % [report["starts_on"], report["ends_on"]],
		"Территории  %d → %d     ·     Приобретено %d, потеряно %d" % [
			before["territories"], after["territories"], report["acquired_count"], report["lost_count"]],
		"Предел K  %d → %d     ·     Доступно завоеваний %d" % [
			report["previous_K"], report["K"], report["available_for_capture"]],
		"Начислено  " + _amounts(report["earned"]),
		"Списано  " + _amounts(report["spent"]),
		"Крепости  + %s   /   − %s" % [_fortress_names(gained), _fortress_names(lost)],
	])
	_sync_panel.hide()
	_summary.show()
	hud.menu_overlay.show()


func _dismiss_summary() -> void:
	_summary_week = 0
	_summary.hide()
	_sync_panel.show()
	hud.menu_overlay.hide()
	_show_summary()


func _show_full_report() -> void:
	var week := _summary_week
	_summary_week = 0
	_summary.hide()
	_sync_panel.show()
	_open_weekly_chronicle()
	_chronicle.show_tab(1, week)


func _close_weekly_chronicle() -> void:
	super._close_weekly_chronicle()
	_show_summary()


func _fortress_names(ids: Array) -> String:
	var names := PackedStringArray()
	for id: String in ids:
		names.append(str(world.cities_by_id.get(id, {}).get("name", id)))
	return "—" if names.is_empty() else ", ".join(names)


static func _amounts(resources: Dictionary) -> String:
	return "%d зол. · %d пров. · %d мощи · %d лог." % [
		resources["gold"], resources["provisions"], resources["power"], resources["logistics"]]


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
	if waiting:
		status_label.text = "Ожидаем подтверждение в Workout RPG."
	elif not linked and message.is_empty():
		status_label.text = "Компьютер не подключён."
	_details.text = "Компьютер  " + (sync.device_name if linked and not sync.device_name.is_empty() else "—")
	if linked and sync.online:
		_details.text += "\nСвязь установлена"
	_details.text += "\n\nОбработано недель  %d\nНедель в ожидании  %s" % [
		session.weekly.get("archive", []).size(),
		str(sync.waiting_weeks) if sync.waiting_weeks >= 0 else "—"]
	var monday := LinkedCampaign.calendar_monday()
	_details.text += "\n\nКалендарная неделя  %s — %s" % [WeeklyModel.date(monday), WeeklyModel.date(monday + 6)]
	if known:
		var period := session.weekly_period()
		var end := WeeklyModel.date(SyncWire.day(period["starts_on"]) + 7)
		_details.text += "\nСледующий в очереди  %s — %s\nРасчёт с %s, 00:00 (Алматы)\nПосле получения результата" % [
			period["starts_on"], period["ends_on"], end]
	if not sync.last_sync.is_empty():
		info_label.text = "Последняя сверка · " + _utc(sync.last_sync)
	elif known:
		info_label.text = "Подтверждённая точка · " + _utc(sync.active["issued_at"])
	else:
		info_label.text = "Связанный мир ещё не открыт"
	pair_button.visible = not linked and not waiting
	pair_button.text = "Создать новый код" if _expired else "Привязать компьютер"
	pair_button.disabled = running
	_copy.visible = waiting
	_copy.disabled = not waiting or Time.get_ticks_msec() >= sync.transport.deadline
	_chronicle_button.visible = known
	sync_button.visible = linked
	sync_button.disabled = running
	var uninitialized := linked and not known and sync.online and not FileAccess.file_exists(CompactLinkedCampaign.JOURNAL_V2 if _compact_protocol else LinkedCampaign.JOURNAL)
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
	_expired = false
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
	pairing_label.text = "%s\nКод действует ещё %02d:%02d" % [sync.transport.pairing["user_code"], seconds / 60, seconds % 60]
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
					_expired = true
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
