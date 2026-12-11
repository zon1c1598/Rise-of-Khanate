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


func _init(world: WorldDefinition, test_mode := false, path := CampaignStore.PATH, with_economy := true, with_construction := true, with_balance := true) -> void:
	rules.configure(world)
	sandbox = test_mode
	economy_enabled = with_economy
	construction_enabled = with_economy and with_construction
	balance_enabled = construction_enabled and with_balance
	if not sandbox:
		store = CampaignStore.new(rules, path)


func begin(cost := TerritoryCampaign.DEFAULT_COST, confirmed := false) -> Dictionary:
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
	return _install(founded, slot["primary"]["token"], confirmed)


func resume() -> Dictionary:
	if sandbox:
		return _failure("Песочница не открывает рабочее сохранение.")
	var primary: Dictionary = store.inspect()["primary"]
	if not primary["ok"]:
		return _failure("Рабочее сохранение отсутствует, повреждено или несовместимо.")
	if _needs_migration(primary["state"]):
		return _migrate(primary, primary["token"])
	state = primary["state"]
	_token = primary["token"]
	return {"ok": true}


func restore_backup() -> Dictionary:
	if sandbox:
		return _failure("У песочницы нет резервной копии.")
	var slot := store.inspect()
	if slot["primary"]["ok"] or not slot["backup"]["ok"]:
		return _failure("Нет подходящей резервной копии для восстановления.")
	if _needs_migration(slot["backup"]["state"]):
		return _migrate(slot["backup"], slot["primary"]["token"], true)
	return _install(slot["backup"]["state"], slot["primary"]["token"], true)


func _migrate(source: Dictionary, expect: String, replace_invalid := false) -> Dictionary:
	if rules.economy.registry.get_version(EconomyRules.DEFAULT_VERSION).is_empty():
		return _failure("Конфигурация экономики недоступна. Сохранение осталось на диске.")
	if not store.archive_legacy(source):
		return _failure("Не удалось сохранить оригинал кампании. Миграция отменена.")
	var candidate: Dictionary = source["state"].duplicate(true)
	if candidate["format_version"] == 1:
		candidate = rules.upgrade_economy(candidate)
	if construction_enabled and not candidate.has("construction"):
		if rules.catalog_unavailable():
			return _failure("Каталог строительства недоступен.")
		rules.construction.activate(candidate)
	if balance_enabled:
		if not _balance_available():
			return _failure("Профиль баланса недоступен.")
		rules.activate_balance(candidate, TerritoryCampaign.BALANCE_VERSION, false)
	return _install(candidate, expect, replace_invalid)


func _needs_migration(saved: Dictionary) -> bool:
	return (economy_enabled and saved["format_version"] == 1) or (construction_enabled and saved["format_version"] == 2) \
		or (balance_enabled and saved["format_version"] == 3)


func _balance_available() -> bool:
	return not rules.construction.balanced_catalog.is_empty() and not rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION).is_empty()


func execute(command: Dictionary) -> Dictionary:
	if _busy or state.is_empty():
		return _failure("Сначала откройте кампанию и дождитесь завершения операции.")
	_busy = true
	var result := rules.apply(state, command)
	if result["ok"]:
		if sandbox:
			state = result["state"]
		else:
			var persisted := _install(result["state"], _token)
			if not persisted["ok"]:
				result = persisted
	_busy = false
	return result


func _install(candidate: Dictionary, expect: String, replace_invalid := false) -> Dictionary:
	var result := store.save(candidate, expect, replace_invalid)
	if result["ok"]:
		_token = result["token"]
		state = candidate
	return result


static func new_id() -> String:
	return Crypto.new().generate_random_bytes(16).hex_encode()


static func now() -> String:
	return Time.get_datetime_string_from_system(true) + "Z"


static func _failure(message: String) -> Dictionary:
	return {"ok": false, "code": "session", "message": message}
