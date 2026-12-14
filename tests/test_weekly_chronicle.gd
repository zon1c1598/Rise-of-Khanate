extends SceneTree

const ATLAS := preload("res://scenes/atlas.tscn")
const SCREEN := preload("res://scenes/weekly_chronicle.tscn")
const Demo := preload("res://src/ui/chronicle/weekly_demo.gd")

var _checks := 0
var _failures := 0
var _ui: Control
var _output := ""
var _native := false


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	_native = DisplayServer.get_name() != "headless"
	if args.size() == 3:
		root.size = Vector2i(int(args[0]), int(args[1]))
		_output = args[2]
	_ui = SCREEN.instantiate()
	root.add_child(_ui)
	await _frames()
	var demo: Demo = _ui.demo
	_check(demo.archive.size() > 12 and demo.snapshot["reports"].size() == 12, "archive outlives rolling window")
	_check(demo.archive.front()["week"] == 1 and demo.archive.back()["week"] == demo.snapshot["last_week"], "complete demo chronology")
	_check(demo.archive.any(func(row: Dictionary): return row["status"] == "frozen")
		and demo.archive.any(func(row: Dictionary): return row["lost_count"] > 0), "actual loss and neutral reports")
	var returns := 0
	for event: Dictionary in demo.snapshot["campaign"]["history"]:
		if event["kind"] == "reclaimed":
			returns += event["cells"].size()
	_check(returns > 0 and returns == demo.returned_total, "actual reclaimed cell count")
	_check(demo.snapshot["campaign"]["historical_max"] >= demo.snapshot["campaign"]["holdings"].size(), "historical peak from engine")
	_check(_reconciled(demo), "four resources reconcile across every archived report")
	_check(demo.archive.any(func(row: Dictionary): return row["resource_rows"]["gold"]["building"] > 0)
		and demo.archive.any(func(row: Dictionary): return row["resource_rows"]["gold"]["passive"] > 0)
		and demo.archive.any(func(row: Dictionary): return row["resource_rows"]["power"]["damage"] > 0), "actual ledger categories rendered")
	_check(_has_label("Движение ресурсов") and _has_label("Начислено"), "ledger rendered")
	await _screen("01-weekly-report")

	_ui._tabs[2].pressed.emit()
	await _frames()
	_check(_ui._view_history.size() == 12 and _ui._chart.series().size() == 2, "default graph and last twelve weeks")
	_ui._choose_range(1)
	await _frames()
	_check(_ui._history.item_count == demo.archive.size() and _ui._view_history.front()["week"] == 1, "all-history listing")
	await _screen("02-history")
	_ui._choose_metric(1)
	_check(_ui._chart.series()[0][0] == "Крепости", "fortress series")
	_ui._choose_metric(2)
	_check(_ui._chart.series()[1][1].min() < 0, "negative loss series")
	var loss_index := demo.archive.find_custom(func(row: Dictionary): return row["lost_count"] > 0)
	_ui._history.select(loss_index)
	_ui._open_selected_history()
	await _frames()
	_check(_has_label("Расчёт завершён · Территориальные потери"), "loss week review")
	await _screen("03-losses")
	var frozen_index := demo.archive.find_custom(func(row: Dictionary): return row["status"] == "frozen")
	_ui.show_tab(1, frozen_index + 1)
	await _frames()
	_check(_has_label("Расчёт завершён · Нейтральная неделя"), "neutral week review")
	await _screen("04-neutral")

	_ui._tabs[3].pressed.emit()
	await _frames()
	_check(_ui._chart.series().size() == 4 and _has_label("Возвращено территорий всего"), "statistics and resource graph")
	_ui._choose_range(0)
	_ui._choose_metric(1)
	_ui._choose_range(1)
	_check(_ui._chart.series()[0][0] == "Крепости", "metric survives changing graph period")
	_ui._choose_metric(3)
	await _screen("05-statistics")
	_ui._reset_demo(2)
	await _frames()
	_check(_has_label("Ожидание данных") and _ui._buy.disabled, "waiting is nonnegative and gates acquisition")
	_ui.show_tab(2)
	await _frames()
	_check(_has_label("История пока пуста"), "no-history graph state")
	await _screen("06-empty-history")
	_ui._reset_demo(1)
	_check(_has_label("Неделя в процессе") and _ui._buy.disabled, "open week before first calculation")
	_ui._close_week()
	_ui.show_tab(0)
	await _frames()
	_check(not _ui._buy.disabled, "calculation grants an actionable purchase")
	var quote := demo.quote(1)
	_check(quote["ok"] and quote["price"]["gold"] == 2 and quote["price"]["provisions"] == 7
		and quote["price"]["base"] == 24 and quote["price"]["power"] < 24, "fixed capture price and existing logistics discount")
	_ui._buy.pressed.emit()
	await _frames()
	var closed: Dictionary = demo.archive.back()
	_check(closed["acquired_count"] == 1 and closed["quota_remaining"] == closed["quota_granted"] - 1, "button commits genuine capture")
	_check(not demo.buy(quote) and demo.archive.back() == closed, "stale engine quote cannot be reused")
	await _screen("07-permission")
	_ui._reset_demo(3)
	_ui.show_tab(0)
	await _frames()
	_check(demo.snapshot["campaign"]["holdings"].size() == 160 and _ui._buy.disabled
		and _has_label("Вся область освоена."), "full control disables capture")
	_check(_ui._amount(123456789) == "123 456 789", "large integer formatting")
	await _screen("08-complete")
	await _verify_large_number()
	await _verify_menu_entry()
	print("Weekly chronicle | %s | %dx%d | %d/%d checks passed" % [
		DisplayServer.get_name(), root.size.x, root.size.y, _checks - _failures, _checks])
	quit(1 if _failures else 0)


func _verify_large_number() -> void:
	var report: Dictionary = _ui.demo.archive.back()
	report["resource_rows"]["gold"]["overflow"] = 123456789
	_ui.show_tab(1)
	await _frames()
	_check(_has_label("123 456 789"), "large number displayed in the resource ledger")
	if _native:
		var failures: Array[String] = []
		_verify_layout(_ui, root.get_visible_rect(), failures)
		_check(failures.is_empty(), "large number fits the resource ledger at the target resolution")


func _verify_menu_entry() -> void:
	_ui.queue_free()
	await process_frame
	var atlas := ATLAS.instantiate()
	var slot := "user://test_stage063_" + CampaignSession.new_id() + "/active.json"
	atlas.slot_path = slot
	root.add_child(atlas)
	current_scene = atlas
	var deadline := Time.get_ticks_msec() + 8000
	while atlas._save_menu_thread != null and Time.get_ticks_msec() < deadline:
		await process_frame
	var button: Button = atlas.hud.weekly_reports_button
	_check(button.is_visible_in_tree() and not button.disabled, "chronicle is accessible from the startup menu")
	if _native:
		_check(root.get_visible_rect().encloses(button.get_global_rect()), "startup menu contains the chronicle button")
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = button.get_global_rect().get_center()
		event.global_position = event.position
		event.pressed = pressed
		root.push_input(event, true)
	await _frames()
	_check(current_scene != null and current_scene.scene_file_path == SCREEN.resource_path, "startup button opens the demo scene")
	_check(not FileAccess.file_exists(slot), "opening the demo leaves the campaign slot untouched")


func _reconciled(demo: Demo) -> bool:
	for report: Dictionary in demo.archive:
		for resource: String in EconomyRules.RESOURCES:
			var row: Dictionary = report["resource_rows"][resource]
			if (row["start"] + row["earned"] + row["passive"] - row["building"] - row["capture"]
					- row["damage"] - row["other"] != row["end"]):
				return false
			if row["overflow"] != report["overflow"][resource] or row["earned"] + row["passive"] != report["earned"][resource]:
				return false
	return true


func _has_label(title: String) -> bool:
	return _find_label(_ui, title)


func _find_label(node: Node, title: String) -> bool:
	if node is Label and node.text == title:
		return true
	for child in node.get_children():
		if _find_label(child, title):
			return true
	return false


func _screen(name: String) -> void:
	await _frames()
	if not _native:
		return
	var failures: Array[String] = []
	_verify_layout(_ui, root.get_visible_rect(), failures)
	_check(failures.is_empty(), "%s layout %s" % [name, ", ".join(failures)])
	if not _output.is_empty():
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		_check(image.save_jpg(_output.path_join("%s-%dx%d.jpg" % [name, root.size.x, root.size.y]), 0.91) == OK,
			"native screenshot " + name)


func _verify_layout(node: Node, viewport: Rect2, failures: Array[String]) -> void:
	if node is Control and not node.is_visible_in_tree():
		return
	if node is Control and (node is Label or node is Button or node is OptionButton):
		var box: Rect2 = node.get_global_rect()
		var minimum: Vector2 = node.get_combined_minimum_size()
		if box.position.x < viewport.position.x - 1 or box.end.x > viewport.end.x + 1 or box.size.x + 1 < minimum.x or box.size.y + 1 < minimum.y:
			failures.append(node.text if node is Label else node.name)
	for child in node.get_children():
		_verify_layout(child, viewport, failures)


func _frames() -> void:
	for i in 4:
		await process_frame


func _check(valid: bool, message: String) -> void:
	_checks += 1
	if not valid:
		_failures += 1
		push_error(message)
