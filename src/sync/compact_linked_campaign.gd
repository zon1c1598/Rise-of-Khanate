class_name CompactLinkedCampaign
extends LinkedCampaign
## The desktop previews locally and commits only intentions. Workspace files are isolated from v1.

const ROOT_V2 := "user://linked-compact-synthetic"
const SLOT_V2 := ROOT_V2 + "/active.json"
const JOURNAL_V2 := ROOT_V2 + "/pending.json"
const KEY_V2 := ROOT_V2 + "/public-key.json"
const LAST_HEAD := ROOT_V2 + "/last-head.json"
const LOCAL_PROOF := ROOT_V2 + "/checkpoint.dpapi"
const RECOVERY := ROOT_V2 + "/recovery-"

var _receipt: Dictionary = {}
var _last_result: Dictionary = {}
var _floor_receipt: Dictionary = {}
var _cache_sha := ""
var _recovery_slot := -1


func initialize(linked_session: CampaignSession, pinned: String) -> void:
	session = linked_session
	authority.pinned_key = pinned
	authority.vault_path = ROOT_V2.path_join("authority-" + transport.origin.sha256_text() + ".dpapi")
	transport.authority = authority
	transport.compact = true
	add_child(authority)
	add_child(transport)
	transport.access_lost.connect(func() -> void: online = false)
	if _instance.listen(48185, "127.0.0.1") != OK \
			or DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT_V2)) != OK:
		_note("Компактный слот уже открыт или недоступен.")
		return
	transport.compact_retry_path = ROOT_V2 + "/retry.json"
	transport.load_compact_retry()
	var saved := _read_json(KEY_V2)
	_floor_receipt = _read_json(LAST_HEAD)
	if pinned.is_empty():
		authority.pinned_key = saved.get("kid", "")
	if FileAccess.file_exists(SLOT_V2) and saved.has("kid") and saved["kid"] != authority.pinned_key:
		_note("Откройте кампанию с исходным ключом сервера.")
		return
	var floor_valid := false
	if SyncWire.valid_key(saved, authority.pinned_key):
		authority.jwk = saved
		floor_valid = SyncWire.valid_compact_receipt(_floor_receipt) and await authority.verify(_floor_receipt)
	_floor_receipt = _floor_receipt if floor_valid else {}
	available = true
	if floor_valid and await _load_local_checkpoint():
		installed.emit({})
	if not await authority.load_vault():
		_note("Хранилище полномочий Windows недоступно.")
	elif authority.refresh.is_empty():
		_note("Подключите компьютер в Workout RPG.")
	else:
		await synchronize()


func _load_local_checkpoint() -> bool:
	if not FileAccess.file_exists(SLOT_V2):
		return false
	var sealed := await authority.call_windows({"mode":"load"}, LOCAL_PROOF)
	var local: Variant = JSON.parse_string(sealed.get("token", "null") if not sealed.get("token", "").is_empty() else "null")
	var sha := FileAccess.get_sha256(SLOT_V2)
	if not local is Dictionary or local.get("origin") != transport.origin or local.get("head") != _floor_receipt["head"] \
			or local.get("sha256") != sha or not session.resume().get("ok", false):
		return false
	_cache_sha = sha
	_receipt = _floor_receipt
	last_sync = str(local.get("at", ""))
	active = {"commit_id":_receipt["head"], "world_id":_receipt["world_id"], "checkpoint_sha256":sha, "issued_at":last_sync}
	generation = int(session.store.primary().get("generation", 0))
	return true


func trusted_key() -> bool:
	if SyncWire.valid_key(authority.jwk, authority.pinned_key):
		return true
	if not available or not SyncWire.matches(authority.pinned_key, SyncWire.KID):
		return false
	var reply := await transport.raw("/v1/keys")
	if reply["status"] != 200 or not reply["body"].get("keys") is Array:
		return false
	for item: Variant in reply["body"]["keys"]:
		if SyncWire.valid_key(item, authority.pinned_key) and _write_json(KEY_V2, item):
			authority.jwk = item
			return true
	return false


func can_write() -> bool:
	return online and not busy and _recovery_slot < 0 and not FileAccess.file_exists(JOURNAL_V2) and not _receipt.is_empty() \
		and not session.weekly["archive"].is_empty() and session.weekly["archive"].back()["status"] == "active"


func _synchronize(first_week: String) -> void:
	if not await trusted_key():
		_fail("Ключ компактного сервера недоступен.")
		return
	var response := await transport.game("/head")
	if response["status"] != 200:
		_problem(response)
		return
	var server: Dictionary = response["body"]
	var pending := _read_json(JOURNAL_V2)
	if FileAccess.file_exists(JOURNAL_V2) and (not pending.get("input") is Dictionary \
			or not SyncWire.matches(pending.get("id"), SyncWire.UUID) or pending.get("endpoint") not in ["/operations", "/enrollment"]):
		_fail("Журнал ожидания повреждён. Подтверждённый слот сохранён.")
		return
	if not pending.is_empty():
		var retry := await transport.game(pending["endpoint"], HTTPClient.METHOD_POST, pending["input"], pending["id"])
		if retry["status"] == 200:
			if not _remove(JOURNAL_V2):
				_fail("Подтверждение получено. Журнал ожидания недоступен для записи.")
				return
		elif retry["status"] in [409, 422] and retry["code"] in ["stale_head", "invalid_source_revision", "week_not_ready",
				"writer_epoch_mismatch", "compact_rules_rejected", "compact_enrollment_exists"]:
			# Rebuild from the signed head. A rejected optimistic intention is never installed locally.
			if not _remove(JOURNAL_V2):
				return
		else:
			_problem(retry)
			return
	elif server.get("status") == "empty":
		online = true
		if first_week.is_empty():
			_note("Укажите понедельник и нажмите «Создать».")
			return
		if not SyncWire.monday(first_week):
			_fail("Укажите дату понедельника.")
			return
		var input := {"world_id":SyncWire.uid(), "first_week":first_week, "writer_epoch":server["writer_epoch"]}
		if not await _send_intent("/enrollment", input):
			return
	for attempt in 8:
		if server.get("status") not in ["recovery_hold", "pending_witness"]:
			break
		var repaired := await transport.game("/recover", HTTPClient.METHOD_POST, {})
		if repaired["status"] != 200:
			_problem(repaired)
			return
		server = repaired["body"]
	if server.get("status") == "recovery_hold":
		_note("Восстановление журнала продолжается. Повторите сверку.")
		return
	if not await _refresh_head():
		return
	if device_name.is_empty():
		var device := await transport.game("/device")
		if device["status"] == 200:
			device_name = device["body"].get("label", "")
	# The publisher's v1 feed stays compatible. Only the next week is read by the
	# compact server, and the desktop sends its revision and event ID.
	while true:
		var packet := await transport.game("/next-week")
		if packet["status"] != 200:
			_problem(packet)
			return
		var item: Variant = packet["body"].get("item")
		if item == null or (item is Dictionary and item.get("result", {}).get("status") == "pending"):
			waiting_weeks = 0
			_note("Состояние подтверждено. Ожидаем следующую неделю.")
			return
		if not SyncWire.valid_event(item, 0):
			_fail("Недельные данные повреждены.")
			return
		var result := await _prepare_and_send(SyncWire.weekly_command(item["result"], session.weekly_period()["week"]),
			int(item["result"]["revision"]), session.presentation)
		if not result.get("ok", false):
			return


func _send_intent(endpoint: String, input: Dictionary) -> bool:
	var id := SyncWire.uid()
	if not _write_json(JOURNAL_V2, {"endpoint":endpoint,"input":input,"id":id}):
		_fail("Не удалось сохранить журнал ожидания.")
		return false
	var reply := await transport.game(endpoint, HTTPClient.METHOD_POST, input, id)
	if reply["status"] != 200:
		_problem(reply)
		if reply["code"] in ["stale_head", "week_not_ready", "compact_rules_rejected"] and not _remove(JOURNAL_V2):
			_fail("Не удалось освободить журнал отклонённой операции.")
		return false
	if not _remove(JOURNAL_V2):
		_fail("Ответ получен. Освободите журнал при повторной сверке.")
		return false
	return true


func _prepare_and_send(command: Dictionary, revision: int, view: Dictionary) -> Dictionary:
	var local := session.prepare_linked_operation(command)
	if not local["ok"]:
		return _fail(local["message"])
	var kind: String = command["kind"]
	var intent := {"kind":kind}
	if kind == "capture":
		intent.merge({"quantity":command["quantity"],"use_logistics":command["use_logistics"]})
	elif kind == "construction":
		intent.merge({"city_id":command["city"],"building":command["building"],"target_level":command["target_level"]})
	var input := {"world_id":_receipt["world_id"],"expected_head":_receipt["head"],"writer_epoch":head["writer_epoch"],
		"operation_id":command["id"],"intent":intent}
	if kind == "week_close":
		input["source_revision"] = revision
	if not await _send_intent("/operations", input) or not await _read_head(view):
		return _fail(status)
	return _last_result if _receipt["operation_id"] == command["id"] else _fail("Открыта более поздняя подтверждённая операция.")


func _refresh_head() -> bool:
	return await _read_head(session.presentation)


func _restore_progress(replay: CompactJournal, target: Dictionary) -> void:
	var best := int(replay.receipt.get("sequence", -1))
	for slot in range(2):
		var path := RECOVERY + str(slot)
		var sha := CampaignStore._file_token(path + ".json")
		if not SyncWire.matches(sha, SyncWire.HEX):
			continue
		var sealed := await authority.call_windows({"mode":"load"}, path + ".dpapi")
		var binding: Variant = CampaignStore._parse(sealed.get("token", ""))
		if not binding is Dictionary or binding.get("sha") != sha or binding.get("origin") != transport.origin \
				or binding.get("base") != replay.base_head:
			continue
		var content := FileAccess.get_file_as_string(path + ".json")
		if content.sha256_text() != sha:
			continue
		var data: Variant = CampaignStore._parse(content)
		if not data is Dictionary or not data.get("state") is Dictionary or not data.get("weekly") is Dictionary:
			continue
		var receipt: Variant = data.get("receipt")
		if not SyncWire.valid_compact_receipt(receipt) or receipt["sequence"] <= best \
				or receipt["sequence"] > target["sequence"] or receipt["world_id"] != target["world_id"] \
				or receipt["account_ref"] != target["account_ref"] \
				or (receipt["sequence"] == target["sequence"] and receipt["head"] != target["head"]) \
				or not await authority.verify(receipt):
			continue
		best = int(receipt["sequence"])
		replay.receipt = receipt
		replay.session.state = CampaignStore._normalize_numbers(data["state"])
		replay.session.weekly = CampaignStore._normalize_numbers(data["weekly"])
		_recovery_slot = slot


func _save_progress(replay: CompactJournal) -> bool:
	var slot := 1 if _recovery_slot == 0 else 0
	var path := RECOVERY + str(slot)
	if not _write_json(path + ".json", {"state":replay.session.state, "weekly":replay.session.weekly, "receipt":replay.receipt}):
		return false
	var sha := CampaignStore._file_token(path + ".json")
	if not SyncWire.matches(sha, SyncWire.HEX):
		return false
	var seal := await authority.call_windows({"mode":"save", "token":JSON.stringify({
		"origin":transport.origin, "base":replay.base_head, "sha":sha})}, path + ".dpapi")
	if not seal.get("ok", false):
		return false
	_recovery_slot = slot
	return true


func _clear_progress() -> void:
	_recovery_slot = -1
	for slot in range(2):
		var path := RECOVERY + str(slot)
		_remove(path + ".json")
		_remove(path + ".dpapi")


func _read_head(view: Dictionary) -> bool:
	var reply := await transport.game("/head")
	if reply["status"] != 200:
		_problem(reply)
		return false
	var server: Dictionary = reply["body"]
	var proof: Variant = server.get("receipt")
	if server.get("status") != "ready" or not SyncWire.valid_compact_receipt(proof) or not await authority.verify(proof):
		online = false
		_fail("Сервер ещё не подтвердил кампанию. Повторите сверку.")
		return false
	var known := _receipt if not _receipt.is_empty() else _floor_receipt
	if not known.is_empty() and (known["world_id"] != proof["world_id"] or known["account_ref"] != proof["account_ref"] \
			or known["sequence"] > proof["sequence"] or (known["sequence"] == proof["sequence"] and known["head"] != proof["head"])):
		_fail("Серверная точка относится к другому миру или более ранней операции.")
		return false
	if not _receipt.is_empty() and CampaignStore._file_token(SLOT_V2) != _cache_sha:
		_receipt = {}
	if _receipt.get("head") != proof["head"]:
		var replay := CompactJournal.new(session, _receipt)
		_last_result = {}
		await _restore_progress(replay, proof)
		var sequence := int(replay.receipt.get("sequence", -1))
		while sequence < int(proof["sequence"]):
			var page := await transport.game("/history?limit=8&after=%d" % sequence)
			if page["status"] != 200:
				_problem(page)
				return false
			var items: Variant = page["body"].get("items")
			if not items is Array or items.is_empty() or items.size() > 8:
				_fail("Подписанная история неполна.")
				return false
			var proofs: Array[Dictionary] = []
			for item: Variant in items:
				if not item is Dictionary or not SyncWire.valid_compact_receipt(item.get("receipt")):
					_fail("Квитанция в летописи повреждена.")
					return false
				proofs.append(item["receipt"])
			if not await authority.verify_many(proofs):
				_fail("Подпись записи летописи не прошла проверку.")
				return false
			for item: Dictionary in items:
				if sequence >= int(proof["sequence"]):
					break
				_last_result = replay.replay(item)
				if _last_result.is_empty():
					_fail("Godot не смог воспроизвести подписанную операцию.")
					return false
				sequence += 1
			if not await _save_progress(replay):
				_fail("Не удалось сохранить ход восстановления. Подтверждённая кампания сохранена.")
				return false
		if replay.receipt["head"] != proof["head"] or not replay.matches_state(server.get("state_json")):
			_clear_progress()
			_fail("Состояние сервера расходится с воспроизведением Godot.")
			return false
		var saved := replay.save(session, view)
		if not saved.get("ok", false):
			_fail(saved.get("message", "Не удалось сохранить подтверждённый v6."))
			return false
		if not _write_json(LAST_HEAD, proof):
			_fail("Не удалось закрепить подтверждённую квитанцию.")
			return false
		_cache_sha = FileAccess.get_sha256(SLOT_V2)
		var at := CampaignSession.now()
		var seal := await authority.call_windows({"mode":"save","token":JSON.stringify({
			"origin":transport.origin,"head":proof["head"],"sha256":_cache_sha,"at":at})}, LOCAL_PROOF)
		if not seal.get("ok", false):
			_fail("Подтверждённый файл записан, но Windows не удалось закрепить точку для офлайн-открытия.")
			return false
		_receipt = proof
		_floor_receipt = proof
		_clear_progress()
		active = {"commit_id":proof["head"],"issued_at":at,"world_id":proof["world_id"],"checkpoint_sha256":_cache_sha}
		generation = int(session.store.primary().get("generation", 0))
		installed.emit(_last_result)
	head = server
	online = true
	last_sync = CampaignSession.now()
	return true


func save_confirmed() -> void:
	if busy or _receipt.is_empty():
		return
	busy = true
	if await _refresh_head():
		_note("Сохранение v6 соответствует подтверждённой летописи.")
	busy = false
