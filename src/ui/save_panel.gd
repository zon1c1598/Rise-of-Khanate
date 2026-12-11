class_name SavePanel
extends PanelContainer

signal intent(action: StringName, value: String)

var status: Label
var progress: Label
var copies: OptionButton
var restore: Button
var manager_buttons: Dictionary = {}
var back: Button
var confirm: Button
var cancel: Button
var dialog: FileDialog
var records: Array[Dictionary] = []
var pending := {}
var _action_row: HBoxContainer


func _ready() -> void:
	custom_minimum_size.x = 620
	add_theme_stylebox_override("panel", VisualStyle.frame(VisualStyle.PANEL, 24))
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 9)
	add_child(body)
	var title := _label("Сохранения ханства", 29, VisualStyle.GOLD)
	title.add_theme_font_override("font", VisualStyle.HEADING)
	body.add_child(title)
	progress = _label("", 15, VisualStyle.CREAM)
	body.add_child(progress)
	_add_actions(body, [
		[&"save", "Сохранить игру"], [&"load", "Загрузить игру"], [&"backup", "Создать копию"],
	])
	_add_actions(body, [
		[&"export", "Экспортировать"], [&"import", "Импортировать"], [&"folder", "Открыть папку"],
	])
	body.add_child(HSeparator.new())
	body.add_child(_label("Резервные копии", 19, VisualStyle.GOLD))
	copies = OptionButton.new()
	copies.fit_to_longest_item = false
	copies.custom_minimum_size.y = 36
	body.add_child(copies)
	restore = _button("Восстановить выбранную копию")
	restore.pressed.connect(func() -> void:
		if copies.selected >= 0 and copies.selected < records.size():
			intent.emit(&"choose_backup", records[copies.selected]["path"]))
	body.add_child(restore)
	status = _label("", 15, VisualStyle.CREAM)
	status.custom_minimum_size = Vector2(540, 47)
	body.add_child(status)
	_action_row = HBoxContainer.new()
	body.add_child(_action_row)
	back = _button("Назад")
	back.pressed.connect(func() -> void: intent.emit(&"back", ""))
	confirm = _button("Подтвердить")
	confirm.pressed.connect(func() -> void: intent.emit(&"confirm", ""))
	cancel = _button("Отмена")
	cancel.pressed.connect(func() -> void: intent.emit(&"cancel", ""))
	for button in [back, confirm, cancel]:
		_action_row.add_child(button)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dialog = FileDialog.new()
	dialog.access = FileDialog.ACCESS_FILESYSTEM
	dialog.use_native_dialog = true
	dialog.filters = PackedStringArray(["*.rok-save ; Сохранение Rise of Khanate"])
	dialog.file_selected.connect(func(file: String) -> void:
		intent.emit(&"export_path" if dialog.file_mode == FileDialog.FILE_MODE_SAVE_FILE else &"import_path", file))
	add_child(dialog)
	clear_confirmation()
	hide()


func display(primary: Dictionary, backups: Array[Dictionary], active: bool, message := "") -> void:
	progress.text = summary(primary) if primary["ok"] else (
		"Сохранение из более новой версии игры." if primary.get("code") == "future" else "Рабочее сохранение недоступно.")
	records = backups
	copies.clear()
	for copy in records:
		var name: String = copy["path"].get_file()
		var prefix := "До обновления"
		if name.ends_with(".bak"):
			prefix = "Последняя"
		elif name.begins_with("manual-"):
			prefix = "Ручная"
		elif name.begins_with("daily-"):
			prefix = "Ежедневная"
		elif name.begins_with("auto-"):
			prefix = "Автоматическая"
		copies.add_item(prefix + " · " + summary(copy, true))
	copies.disabled = records.is_empty()
	copies.tooltip_text = "" if records.is_empty() else "Выберите копию, затем проверьте её прогресс перед восстановлением."
	restore.disabled = records.is_empty()
	manager_buttons[&"save"].disabled = not active
	for action in [&"backup", &"export", &"load"]:
		manager_buttons[action].disabled = not primary["ok"]
	status.text = message


func show_confirmation(action: StringName, source: Dictionary, primary_token: String, message: String) -> void:
	pending = {"action": action, "path": source["path"], "token": source["token"], "primary": primary_token}
	status.text = message + "\n" + summary(source)
	confirm.show()
	cancel.show()
	back.hide()
	for button: Button in manager_buttons.values():
		button.hide()
	restore.hide()
	copies.hide()


func clear_confirmation() -> void:
	pending = {}
	confirm.hide()
	cancel.hide()
	back.show()
	for button: Button in manager_buttons.values():
		button.show()
	restore.show()
	copies.show()


func choose_file(exporting: bool) -> void:
	dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE if exporting else FileDialog.FILE_MODE_OPEN_FILE
	dialog.title = "Экспорт сохранения" if exporting else "Импорт сохранения"
	dialog.current_dir = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
	dialog.current_file = "Rise-of-Khanate.rok-save" if exporting else ""
	dialog.popup_centered_ratio(0.75)


static func summary(save: Dictionary, compact := false) -> String:
	var data: Dictionary = save["state"]
	var day: int = data.get("economy", {}).get("day", 0)
	var stamp := String(save["updated_at"]).trim_suffix("Z").replace("T", " ")
	var text := "%s UTC · земли %d/160 · день %d · формат %d" % [
		stamp, data["holdings"].size(), day, save["save_version"]]
	if not compact:
		text += "\nРекорд %d земель · построек %d" % [
			data["historical_max"], data.get("construction", {}).get("buildings", {}).size()]
	return text


func _add_actions(body: VBoxContainer, actions: Array) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	body.add_child(row)
	for pair in actions:
		var id: StringName = pair[0]
		var button := _button(pair[1])
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(func() -> void: intent.emit(id, ""))
		manager_buttons[id] = button
		row.add_child(button)


static func _button(text: String) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 36
	button.add_theme_font_override("font", VisualStyle.HEADING)
	button.add_theme_font_size_override("font_size", 17)
	return button


static func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	return label
