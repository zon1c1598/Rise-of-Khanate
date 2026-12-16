class_name LinkedCampaign
extends Node
## Local synthetic client. Pending proposals never become active campaign state.

signal status_changed(message: String)
signal installed(result: Dictionary)

const ROOT := "user://linked-synthetic"
const SLOT := ROOT + "/active.json"
const JOURNAL := ROOT + "/pending.json"
const KEY := ROOT + "/public-key.json"
const RECEIPTS := ROOT + "/receipts"
const LAST_SYNC := ROOT + "/last-sync.json"
const ALMATY_OFFSET := 5 * 3600

var authority := SyncAuthority.new()
var transport := SyncTransport.new()
var session: CampaignSession
var active: Dictionary = {}
var head: Dictionary = {}
var generation := 0
var online := false
var busy := false
var available := false
var status := ""
var last_sync := ""
var device_name := ""
var waiting_weeks := -1
var _instance := TCPServer.new()


func initialize(linked_session: CampaignSession, pinned: String) -> void:
	session = linked_session
	authority.pinned_key = pinned
	authority.vault_path = ROOT + "/authority.dpapi"
	transport.authority = authority
	add_child(authority)
	add_child(transport)
	transport.access_lost.connect(func() -> void: online = false)
	busy = true
	# One linked writer per Windows installation, including multiple game processes.
	if _instance.listen(48185, "127.0.0.1") != OK:
		busy = false
		_note("Закройте другой экземпляр связанной кампании.")
		return
	if DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(RECEIPTS)) != OK:
		busy = false
		_note("Папка связанной кампании недоступна.")
		return
	var saved := _read_json(KEY)
	if FileAccess.file_exists(SLOT) and not pinned.is_empty() and saved.has("kid") and saved["kid"] != pinned:
		busy = false
		_note("Укажите ключ исходного стенда или запустите новый стенд в отдельном профиле APPDATA.")
		return
	if pinned.is_empty() and saved.has("kid"):
		authority.pinned_key = saved["kid"]
	available = true
	if SyncWire.valid_key(saved, authority.pinned_key):
		authority.jwk = saved
		var disk := FileAccess.get_sha256(SLOT) if FileAccess.file_exists(SLOT) else ""
		var receipt := _read_json(RECEIPTS.path_join(disk + ".json"))
		if not disk.is_empty() and receipt.get("checkpoint_sha256") == disk and await authority.verify(receipt):
			if session.resume()["ok"] and _same_state_binding(session.state, session.weekly, receipt):
				active = receipt
				generation = int(session.store.primary()["generation"])
				var last := _read_json(LAST_SYNC)
				if last.get("commit_id") == active["commit_id"] and TerritoryCampaign.valid_date(last.get("at")):
					last_sync = last["at"]
				installed.emit({})
			else:
				session.state = {}
				session.weekly = {}
	var loaded := await authority.load_vault()
	busy = false
	if not loaded:
		_note("Хранилище полномочий Windows недоступно.")
	elif authority.pinned_key.is_empty():
		_note("Для первой связи укажите публичный идентификатор ключа Worker при запуске.")
	elif authority.refresh.is_empty():
		_note("Подключите компьютер в Workout RPG.")
	else:
		await synchronize()


func can_write() -> bool:
	return online and not busy and not FileAccess.file_exists(JOURNAL) and not active.is_empty() \
		and not session.weekly["archive"].is_empty() and session.weekly["archive"].back()["status"] == "active"


func _note(message: String) -> void:
	status = message
	status_changed.emit(message)


func _problem(reply: Dictionary) -> Dictionary:
	online = reply.get("status", 0) not in [0, 401, 403] and reply.get("status", 0) < 500
	var message := "Сервер временно недоступен. Сохранённое государство доступно для просмотра."
	match reply.get("status", 0):
		401, 403:
			message = "Сессия истекла. Привяжите компьютер снова."
			if reply.get("code") == "writer_revoked":
				message = "Доступ отозван. Подтверждённое государство доступно для просмотра."
			device_name = ""
		409:
			message = "Состояние кампании или редакция недели изменились. Синхронизируйте снова."
		404:
			message = "Данные пока недоступны."
		422:
			message = "Сервер не смог подтвердить эту операцию."
		429:
			message = "Достигнут лимит запросов синхронизации. Подтверждённое государство сохранено. Повторите сверку позже."
		0:
			message = "Нет связи со стендом. Карта и летопись доступны, игровой ход приостановлен."
	if reply.get("code") == "vault":
		message = "Не удалось сохранить полномочия Windows. Выполните привязку снова."
	return _fail(message)


func _fail(message: String) -> Dictionary:
	_note(message)
	return {"ok":false, "message":message, "cells":[], "events":[]}


func trusted_key() -> bool:
	if not available:
		return false
	if SyncWire.valid_key(authority.jwk, authority.pinned_key):
		return true
	if not SyncWire.matches(authority.pinned_key, SyncWire.KID):
		return false
	var reply := await transport.raw("/v1/keys")
	if reply["status"] != 200 or not reply["body"].get("keys") is Array:
		return false
	for key: Variant in reply["body"]["keys"]:
		if SyncWire.valid_key(key, authority.pinned_key) and _write_json(KEY, key):
			authority.jwk = key
			return true
	return false


func synchronize(first_week := "") -> void:
	if busy or not available:
		return
	busy = true
	online = false
	_note("Сверяем подтверждённое состояние…")
	await _synchronize(first_week)
	busy = false
	status_changed.emit(status)


func _synchronize(first_week: String) -> void:
	if not await trusted_key():
		_fail("Публичный ключ Worker недоступен или отличается от заданного.")
		return
	var local_pending := _read_json(JOURNAL)
	if FileAccess.file_exists(JOURNAL) and not _valid_journal(local_pending):
		_fail("Журнал незавершённой операции повреждён. Требуется восстановление.")
		return
	var response := await transport.game("/head")
	if response["status"] in [200, 404] and device_name.is_empty():
		var device := await transport.game("/device")
		if device["status"] == 200 and device["body"].get("label") is String:
			device_name = device["body"]["label"]
	if response["status"] == 404 and response["code"] == "no_enrollment" and active.is_empty():
		online = true
		if local_pending.is_empty() and first_week.is_empty():
			_note("Укажите понедельник первой синтетической недели и нажмите «Создать».")
			return
		if local_pending.is_empty():
			local_pending = await _new_world(first_week)
		if local_pending.get("kind") != "genesis":
			return
		if not await _finish_genesis(local_pending):
			return
	elif response["status"] != 200:
		_problem(response)
		return
	elif not local_pending.is_empty():
		if not await _recover_pending(local_pending, response["body"]):
			return
	if not await _refresh_head():
		return
	var feed := await _feed()
	if not feed["ok"]:
		return
	var entries: Dictionary = feed["entries"]
	while true:
		var next: String = head["next_week"]
		waiting_weeks = 0
		for monday: String in entries:
			if monday >= next:
				waiting_weeks += 1
		var packet: Dictionary = entries.get(next, {})
		if packet.is_empty() or packet["status"] == "pending":
			# Asia/Almaty has used UTC+05 since 2024. This display check is only
			# for the current period. The Worker validates every historical date.
			var closes := (SyncWire.day(next) + 7) * WeeklyModel.DAY_SECONDS - ALMATY_OFFSET
			if packet.is_empty() and waiting_weeks == 0 and Time.get_unix_time_from_system() < closes:
				_note("Все данные актуальны.")
			else:
				_note("Ожидаем данные за неделю с %s." % next)
			return
		var period := session.weekly_period()
		if period["starts_on"] != next:
			_fail("Локальный календарь не соответствует подтверждённой голове.")
			return
		var command := SyncWire.weekly_command(packet, period["week"])
		var result := await _prepare_and_send(command, int(packet["revision"]), session.presentation)
		if not result["ok"] or not await _refresh_head():
			return


static func calendar_monday() -> int:
	var local_seconds := int(Time.get_unix_time_from_system()) + ALMATY_OFFSET
	var weekday: int = Time.get_datetime_dict_from_unix_time(local_seconds)["weekday"]
	return local_seconds / WeeklyModel.DAY_SECONDS - posmod(weekday - 1, 7)


func perform(command: Dictionary, view: Dictionary) -> Dictionary:
	if not can_write():
		return _fail("Сначала восстановите связь и выполните сверку.")
	if FileAccess.file_exists(JOURNAL):
		return _fail("В журнале есть операция. Сначала повторите синхронизацию.")
	busy = true
	var seen_head: Variant = active.get("commit_id")
	var result: Dictionary
	if not await _refresh_head():
		result = {"ok":false, "message":status, "cells":[], "events":[]}
	elif seen_head != active.get("commit_id"):
		result = _fail("Государство обновлено с сервера. Проверьте смету снова.")
	else:
		command["id"] = SyncWire.uid()
		result = await _prepare_and_send(command, 0, view)
	busy = false
	status_changed.emit(status)
	return result


func save_confirmed() -> void:
	if busy or active.is_empty():
		return
	busy = true
	if await _refresh_head():
		var reply := await transport.game("/checkpoint/confirm", HTTPClient.METHOD_POST,
			{"world_id":head["world_id"], "expected_head":head["witnessed_head"], "writer_epoch":head["writer_epoch"],
			"checkpoint_id":head["checkpoint_id"]}, SyncWire.uid())
		if reply["status"] == 200 and _same_receipt(reply["body"].get("receipt"), active):
			_note("Контрольная точка сохранена и подтверждена сервером.")
		else:
			_problem(reply)
	busy = false
	status_changed.emit(status)


func _new_world(first_week: String) -> Dictionary:
	if not SyncWire.monday(first_week):
		_fail("Укажите понедельник в формате ГГГГ-ММ-ДД.")
		return {}
	var world := SyncWire.uid()
	var result := session.prepare_linked_world(world, first_week)
	if not result["ok"]:
		_fail(result["message"])
		return {}
	return _journal("genesis", world, first_week, result, {}, {})


func _prepare_and_send(command: Dictionary, revision: int, view: Dictionary) -> Dictionary:
	var result := session.prepare_linked_operation(command)
	if not result["ok"]:
		return _fail(result["message"])
	var kind: String = command["kind"]
	var intent := {"kind":kind}
	match kind:
		"capture":
			intent.merge({"quantity":command["quantity"], "use_logistics":command["use_logistics"]})
		"construction":
			intent.merge({"city_id":command["city"], "building":command["building"], "target_level":command["target_level"]})
		"convoy", "week_close":
			pass
		_:
			return _fail("Операция недоступна в связанной кампании.")
	var week: String = head["next_week"] if kind == "week_close" else WeeklyModel.date(SyncWire.day(head["next_week"]) - 7)
	var input := {"kind":kind, "intent":intent, "writer_epoch":head["writer_epoch"],
		"expected_head":head["witnessed_head"], "operation_id":command["id"]}
	if kind == "week_close":
		input["revision"] = revision
	var plan := _journal(kind, head["world_id"], week, result, view, input)
	if plan.is_empty() or not await _send_commit(plan, result):
		return {"ok":false, "message":status, "cells":[], "events":[]}
	return result


func _journal(kind: String, world: String, week: String, result: Dictionary, view: Dictionary, input: Dictionary) -> Dictionary:
	var payload := JSON.stringify(SaveDocument.create(result["state"], view, SaveDocument.empty_external(), CampaignSession.now(),
		generation + 1, result["weekly"]), "", true, true)
	var content := JSON.stringify({"sha256":payload.sha256_text(), "payload":payload})
	var bytes := content.to_utf8_buffer()
	if bytes.size() > SyncWire.CAP:
		_fail("Снимок превышает 8 МиБ и не был отправлен.")
		return {}
	var manifest := SyncWire.manifest(bytes, world)
	input.merge({"world_id":world, "week_start":week, "checkpoint_sha256":manifest["sha256"]})
	var plan := {"kind":kind, "input":input, "content":content, "manifest":manifest, "upload":SyncWire.uid(),
		"verify":SyncWire.uid(), "submit":SyncWire.uid(), "enroll":SyncWire.uid()}
	if not _write_json(JOURNAL, plan):
		_fail("Не удалось записать журнал операции.")
		return {}
	return plan


func _valid_journal(plan: Dictionary) -> bool:
	if not plan.get("content") is String or not plan.get("input") is Dictionary or not plan.get("manifest") is Dictionary \
			or plan.get("kind") not in ["genesis", "week_close", "capture", "construction", "convoy"]:
		return false
	var input: Dictionary = plan["input"]
	if not SyncWire.matches(input.get("world_id"), SyncWire.UUID) or not SyncWire.monday(input.get("week_start")):
		return false
	for field: String in ["submit", "upload", "verify", "enroll"]:
		if not SyncWire.matches(plan.get(field), SyncWire.UUID):
			return false
	var bytes: PackedByteArray = plan["content"].to_utf8_buffer()
	var manifest := SyncWire.manifest(bytes, input["world_id"])
	return bytes.size() in range(1, SyncWire.CAP + 1) and manifest["sha256"] == input.get("checkpoint_sha256") \
		and SyncWire.canonical(manifest) == SyncWire.canonical(plan["manifest"])


func _upload(plan: Dictionary) -> String:
	var staged := await transport.game("/checkpoints", HTTPClient.METHOD_POST, plan["manifest"], plan["upload"])
	var id: Variant = staged["body"].get("checkpoint_id")
	if staged["status"] != 201 or not SyncWire.matches(id, SyncWire.UUID):
		_problem(staged)
		return ""
	var prefix := "/checkpoints/" + str(id)
	var bytes: PackedByteArray = plan["content"].to_utf8_buffer()
	for part: Dictionary in plan["manifest"]["parts"]:
		var start: int = int(part["index"]) * SyncWire.CHUNK
		var reply := await transport.game(prefix + "/parts/" + str(part["index"]), HTTPClient.METHOD_PUT,
			bytes.slice(start, start + int(part["octets"])), "", part["sha256"])
		if reply["status"] != 200 or reply["body"].get("sha256") != part["sha256"]:
			_problem(reply)
			return ""
	var checked := await transport.game(prefix + "/verify", HTTPClient.METHOD_POST, null, plan["verify"])
	if checked["status"] != 200 or checked["body"].get("verified") != true:
		_problem(checked)
		return ""
	return id


func _finish_genesis(plan: Dictionary) -> bool:
	var started := await transport.game("/enrollment", HTTPClient.METHOD_POST, {"world_id":plan["input"]["world_id"],
		"first_week":plan["input"]["week_start"]}, plan["enroll"])
	var id: Variant = started["body"].get("genesis_id")
	if started["status"] != 200 or not SyncWire.matches(id, SyncWire.UUID):
		_problem(started)
		return false
	var checkpoint := await _upload(plan)
	if checkpoint.is_empty():
		return false
	var reply := await transport.game("/enrollment/complete", HTTPClient.METHOD_POST, {"genesis_id":id, "checkpoint_id":checkpoint}, plan["submit"])
	if reply["status"] != 200 or reply["body"].get("status") != "ready":
		_problem(reply)
		return false
	return await _accept_proposal(plan, reply["body"].get("receipt"), checkpoint, {})


func _send_commit(plan: Dictionary, result: Dictionary) -> bool:
	var checkpoint := await _upload(plan)
	if checkpoint.is_empty():
		return false
	var input: Dictionary = plan["input"].duplicate()
	input["checkpoint_id"] = checkpoint
	var reply := await transport.game("/commits", HTTPClient.METHOD_POST, input, plan["submit"])
	if reply["status"] != 200 or reply["body"].get("status") != "witnessed":
		online = false
		_fail("Подтверждение операции ещё не получено. Повторите синхронизацию для сверки.")
		return false
	return await _accept_proposal(plan, reply["body"].get("receipt"), checkpoint, result)


func _recover_pending(plan: Dictionary, candidate: Dictionary) -> bool:
	var input: Dictionary = plan["input"]
	if input["world_id"] != candidate.get("world_id"):
		_fail("Связанный мир отличается от мира незавершённой операции.")
		return false
	if plan["kind"] == "genesis":
		if candidate.get("receipt") == null:
			return await _finish_genesis(plan)
		var receipt: Variant = candidate["receipt"]
		if receipt is Dictionary and receipt.get("request_id") == plan["submit"]:
			return await _accept_proposal(plan, receipt, receipt.get("checkpoint_id", ""), {})
		return await _resolve_conflict(candidate)
	var reply := await transport.game("/commits/by-request/" + str(plan["submit"]))
	if reply["status"] == 200:
		var receipt: Variant = reply["body"].get("receipt")
		if not receipt is Dictionary or not _proposal_matches(plan, receipt, receipt.get("checkpoint_id", "")) \
				or not await authority.verify(receipt):
			_fail("Повторная квитанция не соответствует операции.")
			return false
		var now := await transport.game("/head")
		if now["status"] != 200:
			_problem(now)
			return false
		if now["body"].get("witnessed_head") != receipt["commit_id"]:
			return await _resolve_conflict(now["body"])
		return await _accept_proposal(plan, receipt, receipt["checkpoint_id"], {})
	if reply["status"] == 404 and reply["code"] == "unknown_request":
		if candidate.get("status") == "ready" and (candidate.get("witnessed_head") != input.get("expected_head") \
				or candidate.get("writer_epoch") != input.get("writer_epoch")):
			return await _resolve_conflict(candidate)
		if plan["kind"] == "week_close":
			var feed := await _feed()
			if not feed["ok"]:
				return false
			var latest: Dictionary = feed["entries"].get(input["week_start"], {})
			if latest.get("revision") != input.get("revision"):
				return await _resolve_conflict(candidate)
		return await _send_commit(plan, {})
	_problem(reply)
	return false


func _resolve_conflict(server: Dictionary) -> bool:
	if not await _use_head(server) or not _remove(JOURNAL):
		return false
	_note("Незавершённая операция закрыта после сверки. Проверьте карту и смету.")
	return true


func _proposal_matches(plan: Dictionary, receipt: Dictionary, checkpoint: String) -> bool:
	var input: Dictionary = plan["input"]
	if not SyncWire.valid_receipt(receipt) or receipt["world_id"] != input["world_id"] \
			or receipt["checkpoint_id"] != checkpoint or receipt["request_id"] != plan["submit"] \
			or receipt["week_start"] != input["week_start"] or receipt["checkpoint_sha256"] != plan["manifest"]["sha256"] \
			or receipt["manifest_sha256"] != SyncWire.canonical(plan["manifest"]).sha256_text():
		return false
	if plan["kind"] == "genesis":
		return receipt["parent_head"] == null
	return receipt["parent_head"] == input["expected_head"] and receipt["writer_epoch"] == input["writer_epoch"] \
		and receipt["operation_id"] == input["operation_id"]


func _accept_proposal(plan: Dictionary, receipt: Variant, checkpoint: String, result: Dictionary) -> bool:
	if not receipt is Dictionary or not _proposal_matches(plan, receipt, checkpoint) or not await authority.verify(receipt):
		online = false
		_fail("Квитанция не прошла проверку. Рабочее состояние сохранено.")
		return false
	if not await _install(plan["content"], receipt, result):
		return false
	if not _remove(JOURNAL):
		_fail("Снимок подтверждён. При следующей сверке будет закрыт журнал операции.")
		return false
	online = true
	_mark_synced()
	_note("Состояние подтверждено сервером.")
	return true


func _refresh_head() -> bool:
	var reply := await transport.game("/head")
	if reply["status"] != 200:
		_problem(reply)
		return false
	return await _use_head(reply["body"])


func _use_head(server: Dictionary) -> bool:
	if server.get("status") != "ready":
		online = false
		_fail("Сервер готовит подтверждение. Повторите сверку." if server.get("status") == "pending_witness" \
			else "Требуется восстановление кампании. Доступна последняя подтверждённая карта.")
		return false
	var receipt: Variant = server.get("receipt")
	if not SyncWire.valid_receipt(receipt) or receipt["world_id"] != server.get("world_id") \
			or receipt["commit_id"] != server.get("witnessed_head") or receipt["next_week"] != server.get("next_week") \
			or receipt["checkpoint_id"] != server.get("checkpoint_id") \
			or not SyncWire.integer(server.get("writer_epoch"), int(receipt["writer_epoch"]), 2147483647):
		online = false
		_fail("Серверная голова не соответствует квитанции.")
		return false
	if not _same_receipt(receipt, active) or FileAccess.get_sha256(SLOT) != receipt["checkpoint_sha256"]:
		online = false
		if not await authority.verify(receipt):
			_fail("Подпись квитанции серверной головы не прошла проверку.")
			return false
		if not await _download(receipt):
			return false
	head = server
	online = true
	_mark_synced()
	return true


func _mark_synced() -> void:
	last_sync = CampaignSession.now()
	_write_json(LAST_SYNC, {"commit_id":active["commit_id"], "at":last_sync})


func _download(receipt: Dictionary) -> bool:
	var prefix := "/checkpoints/" + str(receipt["checkpoint_id"])
	var manifest := await transport.game(prefix)
	if manifest["status"] != 200:
		_fail("Недоступен манифест подтверждённой контрольной точки (HTTP %d)." % manifest["status"])
		return false
	if not SyncWire.valid_manifest(manifest["body"], receipt):
		_fail("Манифест контрольной точки не соответствует подписанной квитанции.")
		return false
	var joining := PackedByteArray()
	for part: Dictionary in manifest["body"]["parts"]:
		var reply := await transport.game(prefix + "/parts/%d" % int(part["index"]))
		var bytes: PackedByteArray = reply["bytes"]
		if reply["status"] != 200:
			_fail("Недоступна часть контрольной точки (HTTP %d)." % reply["status"])
			return false
		if bytes.size() != part["octets"] or SyncWire.sha(bytes) != part["sha256"]:
			_fail("Хеш или размер части контрольной точки не совпал.")
			return false
		joining.append_array(bytes)
	if SyncWire.sha(joining) != receipt["checkpoint_sha256"]:
		_fail("Хеш собранной контрольной точки не совпал.")
		return false
	return await _install(joining.get_string_from_utf8(), receipt, {})


func _install(content: String, receipt: Dictionary, result: Dictionary) -> bool:
	if content.sha256_text() != receipt["checkpoint_sha256"] or (not active.is_empty() \
			and (active["world_id"] != receipt["world_id"] or active["account_ref"] != receipt["account_ref"])):
		_fail("Контрольная точка принадлежит другому миру или имеет неверный хеш.")
		return false
	var envelope: Variant = JSON.parse_string(content)
	var doc: Variant = JSON.parse_string(envelope["payload"]) if envelope is Dictionary and envelope.get("payload") is String else null
	if not doc is Dictionary or not _same_state_binding(doc.get("campaign"), doc.get("weekly"), receipt) \
			or not SyncWire.integer(doc.get("generation"), 1, 9000000000) \
			or (not _same_receipt(receipt, active) and doc["generation"] <= generation):
		_fail("Подписанный снимок содержит несовместимое или более раннее состояние.")
		return false
	if not _write_json(RECEIPTS.path_join(str(receipt["checkpoint_sha256"]) + ".json"), receipt):
		_fail("Не удалось сохранить подтверждающую квитанцию.")
		return false
	var disk := FileAccess.get_sha256(SLOT) if FileAccess.file_exists(SLOT) else ""
	if disk != receipt["checkpoint_sha256"] or session.state.is_empty():
		var saved := session.install_linked_checkpoint(content, disk)
		if not saved["ok"]:
			_fail(saved["message"])
			return false
	active = receipt
	generation = int(doc["generation"])
	installed.emit(result)
	return true


func _feed() -> Dictionary:
	var sequence := 0
	var cursor := ""
	var events := {}
	var weeks := {}
	for page in 100:
		var reply := await transport.game("/weeks?limit=50" + ("" if cursor.is_empty() else "&cursor=" + cursor.uri_encode()))
		var payload: Dictionary = reply["body"]
		if reply["status"] != 200:
			return _problem(reply)
		if not payload.get("items") is Array:
			return _fail("Лента недель повреждена.")
		for item: Variant in payload["items"]:
			if not SyncWire.valid_event(item, sequence):
				return _fail("Недельный результат не соответствует контракту v1.")
			var record: Dictionary = item["result"]
			var event_id: String = record["event_id"]
			var week: String = record["week_start"]
			var latest: Dictionary = weeks.get(week, {})
			if events.has(event_id) or int(record["revision"]) != int(latest.get("revision", 0)) + 1:
				return _fail("Нарушена последовательность событий или редакций.")
			events[event_id] = true
			weeks[week] = record
			sequence = int(item["feed_seq"])
		if payload["items"].size() < 50:
			return {"ok":true, "entries":weeks}
		var next: Variant = payload.get("next_cursor")
		if not SyncWire.matches(next, "^%d[.][a-f0-9]{64}$" % sequence) or next == cursor:
			return _fail("Недействительный курсор ленты недель.")
		cursor = next
	return _fail("Превышен размер тестовой ленты недель.")


static func _same_state_binding(state: Variant, weekly: Variant, receipt: Dictionary) -> bool:
	if not state is Dictionary or not WeeklyArchive.shape(weekly) or state.get("campaign_id") != receipt["world_id"] \
			or not SyncWire.monday(weekly["monday"]) or not SyncWire.integer(weekly["snapshot"].get("last_week"), 0, 100000):
		return false
	var count := int(weekly["snapshot"]["last_week"])
	if SyncWire.day(receipt["next_week"]) != SyncWire.day(weekly["monday"]) + count * 7:
		return false
	if receipt["parent_head"] == null:
		return count == 0 and weekly["actions"].is_empty() and weekly["archive"].is_empty()
	return not weekly["actions"].is_empty() and weekly["actions"].back() is Dictionary \
		and weekly["actions"].back().get("id") == receipt["operation_id"]


static func _same_receipt(candidate: Variant, known: Dictionary) -> bool:
	return candidate is Dictionary and not known.is_empty() and SyncWire.canonical(candidate) == SyncWire.canonical(known)


static func _read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_length() > SyncWire.CAP * 3:
		return {}
	var value: Variant = JSON.parse_string(file.get_as_text())
	return value if value is Dictionary else {}


static func _write_json(path: String, document: Dictionary) -> bool:
	var temporary := path + "." + SyncWire.uid() + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(document, "", true, true))
	file.flush()
	var ok := file.get_error() == OK
	file.close()
	if ok and DirAccess.rename_absolute(ProjectSettings.globalize_path(temporary), ProjectSettings.globalize_path(path)) == OK:
		return true
	_remove(temporary)
	return false


static func _remove(path: String) -> bool:
	return not FileAccess.file_exists(path) or DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) == OK
