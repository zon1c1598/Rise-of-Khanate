class_name CampaignStore
extends RefCounted
## The same-directory rename is the commit point. Verified copies precede it.

const PATH := "user://campaign/active.json"
const WEEKLY_PATH := "user://weekly-test/active.json"
const MAX_FILE_BYTES := 64 * 1024 * 1024
const ROLLING_ARCHIVES := 4 # active.json.bak is the fifth rotating copy.
const DAILY_ARCHIVES := 7
static var _writer := Mutex.new()

var path: String
var rules: TerritoryCampaign
var clock := Callable()
var versioned: bool
var weekly_engine: WeeklyCampaign
var _known: Dictionary = {}
var _daily_path := ""
var _daily_token := ""


func _init(engine: TerritoryCampaign, slot_path := PATH, use_new_format := true, weekly: WeeklyCampaign = null) -> void:
	rules = engine
	path = slot_path
	versioned = use_new_format
	weekly_engine = weekly


func inspect() -> Dictionary:
	var primary := _read(path)
	var backup := _read(path + ".bak")
	if not primary["ok"] and versioned:
		var available := backups()
		if not available.is_empty():
			backup = read_backup(available[0]["path"])
	return {"primary": primary, "backup": backup}


func primary() -> Dictionary:
	return _read(path)


func install_exact_weekly(content: String, expected_sha: String) -> Dictionary:
	if weekly_engine == null or not _make_directory(path.get_base_dir()):
		return _failure("Слот синхронизации недоступен.")
	var temporary := path + "." + _nonce() + ".tmp"
	if not _write_verified(temporary, content):
		return _failure("Не удалось записать контрольную точку.")
	var candidate := _read(temporary)
	_known.erase(temporary)
	var current := _read(path)
	var same_world: bool = not current["ok"] or current["state"]["campaign_id"] == candidate.get("state", {}).get("campaign_id")
	var protected: bool = candidate["ok"] and candidate["save_version"] == SaveDocument.WEEKLY_VERSION \
		and same_world and current["token"] == expected_sha
	if protected and current["token"] != candidate["token"] and current["exists"]:
		protected = _back_up_previous(current) if current["ok"] else _preserve_invalid(current)
	if not protected or _file_token(path) != expected_sha or not _replace(temporary, path):
		_remove(temporary)
		return _failure("Контрольная точка не прошла воспроизведение или слот изменился.")
	candidate["path"] = path
	_known[path] = candidate
	return candidate


func backups() -> Array[Dictionary]:
	var candidates: Array[Dictionary] = []
	var latest := _read(path + ".bak")
	if latest["ok"]:
		candidates.append(_backup_summary(latest))
	for label in _backup_files():
		var copy := _read(_backup_dir().path_join(label))
		if copy["ok"]:
			candidates.append(_backup_summary(copy))
	for archive in _migration_archives():
		var copy := _read(archive)
		if copy["ok"]:
			candidates.append(_backup_summary(copy))
	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a["generation"] > b["generation"] if a["generation"] != b["generation"] else a["updated_at"] > b["updated_at"])
	return candidates


static func _backup_summary(copy: Dictionary) -> Dictionary:
	var summary := copy.duplicate()
	var state: Dictionary = copy["state"]
	summary.erase("content")
	summary.erase("external")
	summary.erase("presentation")
	summary.erase("weekly")
	summary["state"] = {"holdings": state["holdings"], "historical_max": state["historical_max"],
		"economy": {"day": state.get("economy", {}).get("day", 0)},
		"construction": {"buildings": state.get("construction", {}).get("buildings", {})}}
	return summary


func read_backup(location: String) -> Dictionary:
	if location != path + ".bak" and location not in _migration_archives() \
			and (location.get_base_dir() != _backup_dir() or location.get_file() not in _backup_files()):
		return _failure("Неизвестная резервная копия.")
	return _read(location)


func read_import(location: String) -> Dictionary:
	return _read(location, weekly_engine != null)


func archive_legacy(source: Dictionary) -> bool:
	if not source.get("ok", false):
		return false
	var destination := "%s.v%d-%s.json" % [path, source["save_version"], source["token"]]
	if FileAccess.file_exists(destination):
		return _file_token(destination) == source["token"]
	return _make_directory(path.get_base_dir()) and _copy(source["content"], destination)


func manual_backup(source: Dictionary) -> Dictionary:
	if not source.get("ok", false):
		return _failure("Нет проверенного сохранения для копирования.")
	_writer.lock()
	var copied := _ensure_backup_dir() and _copy(source["content"], _backup_dir().path_join("manual-" + _nonce() + ".json"))
	_writer.unlock()
	return {"ok": true} if copied else _failure("Не удалось создать резервную копию.")


func export_file(source: Dictionary, destination: String) -> Dictionary:
	if not source.get("ok", false) or not destination.to_lower().ends_with(".rok-save"):
		return _failure("Для экспорта выберите файл с расширением .rok-save.")
	_writer.lock()
	var copied := _copy(source["content"], destination)
	_writer.unlock()
	return {"ok": true} if copied else _failure("Не удалось записать файл экспорта.")


func save(state: Dictionary, expected_token: String, allow_replacement := false,
		presentation := {}, external := {}, trusted := false, source_generation := 0, weekly := {}) -> Dictionary:
	_writer.lock()
	var result := _save(state, expected_token, allow_replacement, presentation, external, trusted, source_generation, weekly)
	_writer.unlock()
	return result


func _save(state: Dictionary, expected_token: String, allow_replacement: bool,
		presentation: Dictionary, external: Dictionary, trusted: bool, source_generation: int, weekly: Dictionary) -> Dictionary:
	var current := _read(path)
	if current["token"] != expected_token:
		return _failure("Сохранение изменилось на диске. Откройте кампанию заново.")
	if current["exists"] and not current["ok"] and not allow_replacement:
		return _failure("Рабочее сохранение повреждено. Откройте меню восстановления.")
	if not _make_directory(path.get_base_dir()):
		return _failure("Не удалось открыть папку сохранений.")
	if (weekly_engine != null) != (not weekly.is_empty()):
		return _failure("Сохранение относится к другому режиму кампании.")
	if not trusted and (not rules.validate(state) if weekly.is_empty() else WeeklyArchive.replay(weekly_engine, state, weekly).is_empty()):
		return _failure("Состояние кампании не прошло проверку.")

	var body := state
	if versioned:
		var timestamp: String = clock.call() if clock.is_valid() else CampaignSession.now()
		if external.is_empty():
			external = SaveDocument.empty_external()
		var generation := maxi(int(current.get("generation", 0)), source_generation) + 1
		body = SaveDocument.create(state, presentation, external, timestamp, generation, weekly)
		if not SaveDocument.valid(body, rules.world):
			return _failure("Параметры сохранения не прошли проверку.")
	var payload := JSON.stringify(body, "", true, true)
	var content := JSON.stringify({"sha256": payload.sha256_text(), "payload": payload})
	if content.to_utf8_buffer().size() > MAX_FILE_BYTES:
		return _failure("Сохранение превышает допустимый размер. Рабочий файл сохранён.")
	var temporary := path + "." + _nonce() + ".tmp"
	if not _write_verified(temporary, content):
		_remove(temporary)
		return _failure("Запись или проверка нового сохранения не удалась.")
	if current["ok"] and not _back_up_previous(current):
		_remove(temporary)
		return _failure("Не удалось обновить резервную копию. Изменение отменено.")
	if current["exists"] and not current["ok"] and versioned and not _preserve_invalid(current):
		_remove(temporary)
		return _failure("Не удалось сохранить исходный файл. Изменение отменено.")
	if _file_token(path) != expected_token or not _replace(temporary, path):
		_remove(temporary)
		return _failure("Рабочее сохранение изменилось или недоступно. Изменение отменено.")

	var saved := _accepted(path, content, state, body if versioned else {})
	_known[path] = saved
	var warning := ""
	if versioned and not _daily(saved):
		warning = "Игра сохранена. Ежедневную копию создать не удалось."
	return {"ok": true, "token": saved["token"], "warning": warning}


func _back_up_previous(current: Dictionary) -> bool:
	var latest_path := path + ".bak"
	if versioned:
		if not _ensure_backup_dir():
			return false
		var old := _read(latest_path)
		if old["ok"] and old["token"] != current["token"]:
			var archive := _backup_dir().path_join("auto-%010d-%s.json" % [old["generation"], old["token"].left(20)])
			if _file_token(archive) != old["token"] and not _copy(old["content"], archive):
				return false
	if not _copy(current["content"], latest_path):
		return false
	_known[latest_path] = current.duplicate()
	_known[latest_path]["path"] = latest_path
	if versioned:
		_prune("auto-", ROLLING_ARCHIVES)
	return true


func _preserve_invalid(current: Dictionary) -> bool:
	if current["token"] == "unreadable" or not _ensure_backup_dir():
		return false
	var quarantine := _backup_dir().path_join("damaged-" + current["token"] + ".original")
	if _file_token(quarantine) == current["token"]:
		return true
	var temporary := quarantine + "." + _nonce() + ".tmp"
	var copied := DirAccess.copy_absolute(ProjectSettings.globalize_path(path), ProjectSettings.globalize_path(temporary)) == OK
	if copied and _file_token(temporary) == current["token"] and _replace(temporary, quarantine):
		return true
	_remove(temporary)
	return false


func _daily(saved: Dictionary) -> bool:
	if not _ensure_backup_dir():
		return false
	var daily := _backup_dir().path_join("daily-" + String(saved["updated_at"]).left(10) + ".json")
	if daily == _daily_path and not _daily_token.is_empty() and _file_token(daily) == _daily_token:
		return true
	var previous := _read(daily)
	if not previous["ok"]:
		if not _copy(saved["content"], daily):
			return false
	_daily_path = daily
	_daily_token = previous["token"] if previous["ok"] else saved["token"]
	_prune("daily-", DAILY_ARCHIVES)
	return true


func _prune(prefix: String, limit: int) -> void:
	var files: Array[String] = []
	for label in _backup_files():
		if label.begins_with(prefix):
			files.append(label)
	files.sort()
	for index in maxi(0, files.size() - limit):
		_remove(_backup_dir().path_join(files[index]))


func _backup_dir() -> String:
	return path + ".backups"


func _ensure_backup_dir() -> bool:
	return _make_directory(_backup_dir())


func _backup_files() -> PackedStringArray:
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(_backup_dir())):
		return PackedStringArray()
	var files := DirAccess.get_files_at(_backup_dir())
	var result := PackedStringArray()
	for label in files:
		if label.ends_with(".json") and (label.begins_with("manual-") or label.begins_with("daily-") or label.begins_with("auto-")):
			result.append(label)
	return result


func _migration_archives() -> Array[String]:
	var directory := path.get_base_dir()
	var matches: Array[String] = []
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(directory)):
		return matches
	var prefix := path.get_file() + ".v"
	for name in DirAccess.get_files_at(directory):
		if name.begins_with(prefix) and name.ends_with(".json"):
			var suffix := name.trim_prefix(prefix).trim_suffix(".json")
			if suffix.length() == 66 and suffix[0] in "1234" and suffix[1] == "-" and suffix.substr(2).is_valid_hex_number():
				matches.append(directory.path_join(name))
	return matches


func _read(location: String, allow_d_import := false) -> Dictionary:
	var broken := {"ok": false, "exists": FileAccess.file_exists(location), "token": "", "path": location, "code": "missing"}
	if not broken["exists"]:
		return broken
	var file := FileAccess.open(location, FileAccess.READ)
	broken.merge({"token": "unreadable", "code": "unreadable"}, true)
	if file == null or file.get_length() > MAX_FILE_BYTES:
		return broken
	var length := file.get_length()
	var bytes := file.get_buffer(length)
	file.close()
	if bytes.size() != length:
		return broken
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():
		hash.update(bytes)
	broken.merge({"token": hash.finish().hex_encode(), "code": "corrupt"}, true)
	var cached: Dictionary = _known.get(location, {})
	if cached.get("token") == broken["token"]:
		return cached
	var content := bytes.get_string_from_utf8()
	var envelope: Variant = _parse(content)
	if not envelope is Dictionary or not envelope.get("payload") is String:
		return broken
	var body: String = envelope["payload"]
	if envelope.get("sha256") != body.sha256_text():
		return broken
	var decoded: Variant = _normalize_numbers(_parse(body))
	if not decoded is Dictionary:
		return broken
	var version: Variant = decoded.get("save_version", decoded.get("format_version", 0))
	if not TerritoryCampaign.bounded_integer(version, 1, 1_000_000_000):
		return broken
	if version > SaveDocument.WEEKLY_VERSION or (weekly_engine == null \
			and version == SaveDocument.WEEKLY_VERSION and not decoded.has("weekly")):
		broken["code"] = "future"
		broken["save_version"] = version
		return broken
	if (version == SaveDocument.WEEKLY_VERSION and weekly_engine == null) \
			or (version != SaveDocument.WEEKLY_VERSION and weekly_engine != null \
				and (not allow_d_import or version != SaveDocument.VERSION)):
		broken["code"] = "other_mode"
		return broken
	var wrapped: bool = decoded.has("save_version")
	if (version == SaveDocument.WEEKLY_VERSION and not wrapped) \
			or (wrapped and not SaveDocument.valid(decoded, rules.world)):
		return broken
	var state: Dictionary = decoded["campaign"] if wrapped else decoded
	if version == SaveDocument.WEEKLY_VERSION:
		var replayed := WeeklyArchive.replay(weekly_engine, state, decoded["weekly"])
		if replayed.is_empty():
			return broken
		state = replayed["state"]
		decoded["weekly"] = replayed["weekly"]
	elif not rules.validate(state):
		return broken
	var accepted := _accepted(location, content, state, decoded if wrapped else {})
	if location == path or location == path + ".bak":
		_known[location] = accepted
	return accepted


func _accepted(location: String, content: String, state: Dictionary, doc: Dictionary) -> Dictionary:
	var updated_at: String = doc.get("updated_at", "")
	if updated_at.is_empty():
		var unix := FileAccess.get_modified_time(location)
		updated_at = Time.get_datetime_string_from_unix_time(unix) + "Z" if unix > 0 else state["created_at"]
	return {"ok": true, "exists": true, "token": content.sha256_text(), "content": content,
		"path": location, "state": state, "save_version": doc.get("save_version", state["format_version"]),
		"updated_at": updated_at, "generation": doc.get("generation", 0),
		"presentation": doc.get("presentation", {}), "external": doc.get("external", SaveDocument.empty_external()), "weekly": doc.get("weekly", {})}


func _copy(contents: String, destination: String) -> bool:
	var temporary := destination + "." + _nonce() + ".tmp"
	if _write_verified(temporary, contents) and _replace(temporary, destination):
		return true
	_remove(temporary)
	return false


func _write_verified(location: String, contents: String) -> bool:
	var file := FileAccess.open(location, FileAccess.WRITE)
	if file == null:
		return false
	var written := file.store_string(contents)
	file.flush()
	var error := file.get_error()
	file.close()
	if written and error == OK and _file_token(location) == contents.sha256_text():
		return true
	_remove(location)
	return false


static func _file_token(location: String) -> String:
	if not FileAccess.file_exists(location):
		return ""
	var file := FileAccess.open(location, FileAccess.READ)
	if file == null or file.get_length() > MAX_FILE_BYTES:
		return "unreadable"
	file.close()
	return FileAccess.get_sha256(location)


func _replace(source: String, destination: String) -> bool:
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(source),
		ProjectSettings.globalize_path(destination)) == OK


static func _parse(content: String) -> Variant:
	var json := JSON.new()
	return json.data if json.parse(content) == OK else null


static func _normalize_numbers(value: Variant, depth := 0) -> Variant:
	if depth > 48:
		return null
	if value is float and TerritoryCampaign.bounded_integer(value, -9007199254740991, 9007199254740991):
		return int(value)
	if value is Dictionary or value is Array:
		var keys: Array = value.keys() if value is Dictionary else range(value.size())
		for key in keys:
			value[key] = _normalize_numbers(value[key], depth + 1)
	return value


static func _remove(location: String) -> void:
	if FileAccess.file_exists(location):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(location))


static func _nonce() -> String:
	return Crypto.new().generate_random_bytes(8).hex_encode()


static func _make_directory(location: String) -> bool:
	return DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(location)) == OK


static func _failure(message: String) -> Dictionary:
	return {"ok": false, "code": "storage", "message": message}
