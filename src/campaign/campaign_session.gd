class_name CampaignSession
extends RefCounted
## Publishes a new state only after a successful durable slot replacement.

var rules := TerritoryCampaign.new()
var store: CampaignStore
var state: Dictionary = {}
var sandbox: bool
var economy_enabled: bool
var construction_enabled: bool
var balance_enabled: bool
var _token := ""
var _busy := false
var presentation: Dictionary = {}
var external := SaveDocument.empty_external()
var _worker: Thread


func _init(world: WorldDefinition, test_mode := false, path := CampaignStore.PATH, with_economy := true, with_construction := true, with_balance := true) -> void:
	rules.configure(world)
	sandbox = test_mode
	economy_enabled = with_economy
	construction_enabled = with_economy and with_construction
	balance_enabled = construction_enabled and with_balance
	if not sandbox:
		store = CampaignStore.new(rules, path, balance_enabled)


func begin(cost := TerritoryCampaign.DEFAULT_COST, confirmed := false) -> Dictionary:
	if _busy:
		return _failure("Дождитесь завершения записи.")
	if not TerritoryCampaign.bounded_integer(cost, 1, 10_000):
		return _failure("Некорректная стоимость освоения.")
	var founded := rules.found(new_id(), now(), cost, sandbox)
	if economy_enabled:
		if rules.economy.registry.get_version(EconomyRules.DEFAULT_VERSION).is_empty():
			return _failure("Конфигурация экономики недоступна.")
		founded = rules.upgrade_economy(founded)
	if construction_enabled:
		if rules.catalog_unavailable():
			return _failure("Каталог строительства недоступен.")
		rules.construction.activate(founded)
	if balance_enabled:
		if not _balance_available():
			return _failure("Профиль баланса недоступен.")
		rules.activate_balance(founded, TerritoryCampaign.BALANCE_VERSION, true)
	if sandbox:
		state = founded
		return {"ok": true}
	var slot := store.inspect()
	if (slot["primary"]["exists"] or slot["backup"]["exists"]) and not confirmed:
		return {"ok": false, "code": "confirm", "message": "Создать новую кампанию вместо сохранённой?"}
	return _install(founded, slot["primary"]["token"], confirmed, {}, SaveDocument.empty_external())


func resume() -> Dictionary:
	if sandbox or _busy:
		return _failure("Сейчас открыть рабочее сохранение нельзя.")
	var primary := store.primary()
	if not primary["ok"]:
		return _read_failure(primary)
	if _needs_migration(primary["state"]) or (balance_enabled and primary["save_version"] < SaveDocument.VERSION):
		return _replace_from(primary, primary["token"], false)
	_accept(primary["state"], primary["token"], primary["presentation"], primary["external"])
	return {"ok": true}


func restore_backup(location := "", seen_token := "", confirmed := false, expected_primary := "") -> Dictionary:
	if sandbox or _busy:
		return _failure("Сейчас восстановить резервную копию нельзя.")
	if location.is_empty():
		var slot := store.inspect()
		if slot["primary"]["ok"] or not slot["backup"]["ok"]:
			return _failure("Нет подходящей резервной копии для восстановления.")
		return _replace_from(slot["backup"], slot["primary"]["token"], true)
	if not confirmed:
		return _failure("Подтвердите восстановление выбранной копии.")
	var current := store.primary()
	var source := store.read_backup(location)
	if not source.get("ok", false) or source.get("token") != seen_token or current["token"] != expected_primary:
		return _failure("Копия или рабочее сохранение изменились. Проверьте их заново.")
	return _replace_from(source, expected_primary, true)


func backup_current() -> Dictionary:
	if sandbox or _busy:
		return _failure("Сейчас создать резервную копию нельзя.")
	return store.manual_backup(store.primary())


func export_current(destination: String) -> Dictionary:
	if sandbox or _busy:
		return _failure("Сейчас экспортировать сохранение нельзя.")
	return store.export_file(store.primary(), destination)


func preview_import(location: String) -> Dictionary:
	if sandbox or _busy:
		return _failure("Сейчас импортировать сохранение нельзя.")
	var source := store.read_import(location)
	if not source["ok"]:
		return _read_failure(source)
	source["expected_primary"] = store.primary()["token"]
	return source


func import_save(location: String, token: String, expected_primary: String, confirmed: bool) -> Dictionary:
	if sandbox or _busy or not confirmed:
		return _failure("Для импорта нужно подтверждение.")
	var source := store.read_import(location)
	if not source["ok"]:
		return _read_failure(source)
	var current := store.primary()
	if source["token"] != token or current["token"] != expected_primary:
		return _failure("Файл или рабочее сохранение изменились. Повторите предпросмотр.")
	if current["ok"] and not store.manual_backup(current)["ok"]:
		return _failure("Не удалось создать копию перед импортом. Импорт отменён.")
	return _replace_from(source, expected_primary, true)


func _replace_from(source: Dictionary, expect: String, replace_invalid: bool) -> Dictionary:
	var candidate: Dictionary = source["state"]
	var needs_rules := _needs_migration(candidate)
	if needs_rules or (balance_enabled and source["save_version"] < SaveDocument.VERSION):
		if not store.archive_legacy(source):
			printerr("Save migration: unable to archive source schema ", source["save_version"], " (", source["token"].left(12), ")")
			return _failure("Не удалось сохранить оригинал кампании. Миграция отменена.")
	if needs_rules:
		if rules.economy.registry.get_version(EconomyRules.DEFAULT_VERSION).is_empty() \
				or (construction_enabled and rules.catalog_unavailable()) \
				or (balance_enabled and not _balance_available()):
			printerr("Save migration: incompatible rule data for campaign schema ", candidate["format_version"])
			return _failure("Конфигурация правил недоступна. Оригинал кампании сохранён.")
		candidate = candidate.duplicate(true)
		if candidate["format_version"] == 1:
			candidate = rules.upgrade_economy(candidate)
		if construction_enabled and candidate["format_version"] == 2:
			rules.construction.activate(candidate)
		if balance_enabled and candidate["format_version"] == 3:
			rules.activate_balance(candidate, TerritoryCampaign.BALANCE_VERSION, false)
		if not rules.validate(candidate):
			printerr("Save migration: replay validation failed for source schema ", source["save_version"])
			return _failure("Обновление формата не прошло проверку. Оригинал кампании сохранён.")
	return _install(candidate, expect, replace_invalid, source["presentation"], source["external"], source["generation"])


func _needs_migration(saved: Dictionary) -> bool:
	return (economy_enabled and saved["format_version"] == 1) or (construction_enabled and saved["format_version"] == 2) \
		or (balance_enabled and saved["format_version"] == 3)


func _balance_available() -> bool:
	return not rules.construction.balanced_catalog.is_empty() and not rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION).is_empty()


func execute(command: Dictionary, receipt := {}) -> Dictionary:
	var result := _prepare_operation(command)
	if not result["ok"]:
		return result
	var receipts := _with_receipt(receipt, command["id"], result["state"])
	if receipts.is_empty():
		return _failure("Внешнее событие уже обработано или его данные недопустимы.")
	if sandbox:
		state = result["state"]
		return result
	var persisted := _install(result["state"], _token, false, presentation, receipts)
	return result if persisted["ok"] else persisted


func execute_background(command: Dictionary, view: Dictionary, tree: SceneTree) -> Dictionary:
	var plan := _prepare_operation(command)
	if not plan["ok"]:
		return plan
	var persisted := await _background(plan["state"], view, external, tree)
	if persisted["ok"] and not persisted.get("warning", "").is_empty():
		plan["warning"] = persisted["warning"]
	return plan if persisted["ok"] else persisted


func save_progress(view: Dictionary, tree: SceneTree) -> Dictionary:
	if sandbox or state.is_empty() or _busy:
		return _failure("Сейчас сохранить игру нельзя.")
	if view == presentation:
		if CampaignStore._file_token(store.path) != _token:
			return _failure("Сохранение изменилось на диске. Откройте кампанию заново.")
		return {"ok": true, "unchanged": true}
	return await _background(state, view, external, tree)


func save_in_progress() -> bool:
	return _busy


func _prepare_operation(command: Dictionary) -> Dictionary:
	if _busy or state.is_empty():
		return _failure("Сначала откройте кампанию и дождитесь завершения записи.")
	return rules.apply(state, command)


func _with_receipt(receipt: Dictionary, operation_id: String, candidate: Dictionary) -> Dictionary:
	if receipt.is_empty():
		return external
	var id: Variant = receipt.get("id")
	var kind: Variant = receipt.get("kind")
	var received_at: Variant = receipt.get("received_at")
	if sandbox or not balance_enabled or not id is String or not kind is String or not received_at is String:
		return {}
	return SaveDocument.add_receipt(external, id, kind, operation_id, received_at, candidate)


func _background(candidate: Dictionary, view: Dictionary, receipts: Dictionary, tree: SceneTree) -> Dictionary:
	_busy = true
	_worker = Thread.new()
	var job := store.save.bind(candidate, _token, false, view, receipts, true)
	if _worker.start(job) != OK:
		_worker = null
		_busy = false
		return _failure("Не удалось запустить запись сохранения.")
	while _worker.is_alive():
		await tree.process_frame
	var result: Dictionary = _worker.wait_to_finish()
	_worker = null
	_busy = false
	if result["ok"]:
		_accept(candidate, result["token"], view, receipts)
	return result


func _install(candidate: Dictionary, expect: String, replace_invalid: bool, view: Dictionary,
		receipts: Dictionary, generation := 0) -> Dictionary:
	var result := store.save(candidate, expect, replace_invalid, view, receipts, true, generation)
	if result["ok"]:
		_accept(candidate, result["token"], view, receipts)
	return result


func _accept(candidate: Dictionary, token: String, view: Dictionary, receipts: Dictionary) -> void:
	state = candidate
	_token = token
	presentation = view
	external = receipts


static func _read_failure(source: Dictionary) -> Dictionary:
	if source.get("code") == "future":
		return _failure("Сохранение создано в более новой версии игры. Обновите приложение.")
	return _failure("Сохранение отсутствует, повреждено или несовместимо.")


static func new_id() -> String:
	return Crypto.new().generate_random_bytes(16).hex_encode()


static func now() -> String:
	return Time.get_datetime_string_from_system(true) + "Z"


static func _failure(message: String) -> Dictionary:
	return {"ok": false, "code": "session", "message": message}
