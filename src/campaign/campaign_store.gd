class_name CampaignStore
extends RefCounted
## Single local slot with a verified previous version. All renames stay in one directory.

const PATH := "user://campaign/active.json"
const MAX_FILE_BYTES := 64 * 1024 * 1024

var path: String
var rules: TerritoryCampaign


func _init(engine: TerritoryCampaign, slot_path := PATH) -> void:
	rules = engine
	path = slot_path


func inspect() -> Dictionary:
	return {"primary": _read(path), "backup": _read(path + ".bak")}


func archive_legacy(source: Dictionary) -> bool:
	if not source["ok"] or source["state"]["format_version"] not in [1, 2, 3]:
		return false
	var destination := "%s.v%d-%s.json" % [path, source["state"]["format_version"], source["token"]]
	if FileAccess.file_exists(destination):
		return _file_token(destination) == source["token"]
	var temporary := destination + "." + Crypto.new().generate_random_bytes(8).hex_encode() + ".tmp"
	if _write_verified(temporary, source["content"], false) and _replace(temporary, destination):
		return true
	_remove(temporary)
	return false


func save(state: Dictionary, expected_token: String, allow_replacement := false) -> Dictionary:
	var primary := _read(path)
	if primary["token"] != expected_token:
		return _failure("Сохранение изменилось на диске. Откройте кампанию заново.")
	if primary["exists"] and not primary["ok"] and not allow_replacement:
		return _failure("Рабочее сохранение повреждено. Откройте меню восстановления.")
	var directory := ProjectSettings.globalize_path(path.get_base_dir())
	if DirAccess.make_dir_recursive_absolute(directory) != OK:
		return _failure("Не удалось открыть папку сохранений.")

	var payload := JSON.stringify(state)
	var content := JSON.stringify({"sha256": payload.sha256_text(), "payload": payload})
	var nonce := Crypto.new().generate_random_bytes(8).hex_encode()
	var temporary := path + "." + nonce + ".tmp"
	if not _write_verified(temporary, content):
		return _failure("Запись или проверка нового сохранения не удалась.")
	if primary["ok"]:
		var backup_temp := path + ".bak." + nonce + ".tmp"
		if not _write_verified(backup_temp, primary["content"], false) or not _replace(backup_temp, path + ".bak"):
			_remove(backup_temp)
			_remove(temporary)
			return _failure("Не удалось обновить резервную копию. Ход отменён.")
	# An already loaded instance must not overwrite a known newer disk revision.
	if _file_token(path) != expected_token or not _replace(temporary, path):
		_remove(temporary)
		return _failure("Рабочее сохранение изменилось или недоступно. Ход отменён.")
	return {"ok": true, "token": content.sha256_text()}


func _read(location: String) -> Dictionary:
	if not FileAccess.file_exists(location):
		return {"ok": false, "exists": false, "token": ""}
	var broken := {"ok": false, "exists": true, "token": "unreadable"}
	var file := FileAccess.open(location, FileAccess.READ)
	if file == null or file.get_length() > MAX_FILE_BYTES:
		return broken
	var content := file.get_as_text()
	broken["token"] = content.sha256_text()
	var wrapper: Variant = _parse(content)
	if not wrapper is Dictionary or not wrapper.get("payload") is String:
		return broken
	var body: String = wrapper["payload"]
	if wrapper.get("sha256") != body.sha256_text():
		return broken
	var state: Variant = _normalize_numbers(_parse(body))
	if not state is Dictionary or not rules.validate(state):
		return broken
	return {"ok": true, "exists": true, "token": broken["token"], "content": content, "state": state}


func _write_verified(location: String, contents: String, replay := true) -> bool:
	var file := FileAccess.open(location, FileAccess.WRITE)
	if file == null:
		return false
	var written := file.store_string(contents)
	file.flush()
	var error := file.get_error()
	file.close()
	if written and error == OK:
		if replay:
			var result := _read(location)
			if result["ok"] and result["token"] == contents.sha256_text():
				return true
		elif _file_token(location) == contents.sha256_text():
			return true
	_remove(location)
	return false


static func _file_token(location: String) -> String:
	if not FileAccess.file_exists(location):
		return ""
	var file := FileAccess.open(location, FileAccess.READ)
	if file == null or file.get_length() > MAX_FILE_BYTES:
		return "unreadable"
	return file.get_as_text().sha256_text()


static func _replace(source: String, destination: String) -> bool:
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(source),
		ProjectSettings.globalize_path(destination)) == OK


static func _parse(content: String) -> Variant:
	var json := JSON.new()
	return json.data if json.parse(content) == OK else null


static func _normalize_numbers(value: Variant) -> Variant:
	# JSON decodes integers as floats. The v1 payload contains integral numbers only.
	if value is float and TerritoryCampaign.bounded_integer(value, -9007199254740991, 9007199254740991):
		return int(value)
	if value is Dictionary or value is Array:
		var keys: Array = value.keys() if value is Dictionary else range(value.size())
		for key in keys:
			value[key] = _normalize_numbers(value[key])
	return value


static func _remove(location: String) -> void:
	if FileAccess.file_exists(location):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(location))


static func _failure(message: String) -> Dictionary:
	return {"ok": false, "code": "storage", "message": message}
