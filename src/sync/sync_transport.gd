class_name SyncTransport
extends Node

signal access_lost

const GAME := "/v1/game"
var authority: SyncAuthority
var compact := false
var origin := SyncWire.ORIGIN
var local_tls: TLSOptions
var pairing: Dictionary = {}
var deadline := 0
var next_poll := 0
var interval := 2000


func raw(path: String, method := HTTPClient.METHOD_GET, value: Variant = null,
		id := "", token := "", digest := "") -> Dictionary:
	var request := HTTPRequest.new()
	request.timeout = 8.0
	request.max_redirects = 0
	request.body_size_limit = SyncWire.CHUNK
	if local_tls != null:
		request.set_tls_options(local_tls)
	add_child(request)
	var headers := PackedStringArray()
	var endpoint := origin
	if local_tls != null:
		endpoint = origin.replace("://localhost:", "://127.0.0.1:")
		headers.append("Host: " + origin.trim_prefix("https://"))
	if not id.is_empty():
		headers.append("Idempotency-Key: " + id)
	if not token.is_empty():
		headers.append("Authorization: Bearer " + token)
	var bytes := PackedByteArray()
	if value is PackedByteArray:
		bytes = value
		headers.append("Content-Type: application/octet-stream")
		headers.append("X-Chunk-SHA256: " + digest)
	elif value != null:
		bytes = SyncWire.canonical(value).to_utf8_buffer()
		headers.append("Content-Type: application/json")
	if request.request_raw(endpoint + path, headers, method, bytes) != OK:
		request.queue_free()
		return {"status":0, "body":{}, "bytes":PackedByteArray(), "code":"offline"}
	var outcome: Array = await request.request_completed
	request.queue_free()
	var status: int = outcome[1] if outcome[0] == HTTPRequest.RESULT_SUCCESS else 0
	var content: PackedByteArray = outcome[3]
	var filtered: PackedStringArray = outcome[2]
	var doc := {}
	for header: String in filtered:
		if header.to_lower().begins_with("content-type: application/json"):
			var parsed: Variant = JSON.parse_string(content.get_string_from_utf8())
			if parsed is Dictionary:
				doc = parsed
			break
	return {"status":status, "body":doc, "bytes":content, "result":outcome[0],
		"code":doc.get("code", "offline" if status == 0 else "")}


func game(path: String, method := HTTPClient.METHOD_GET, value: Variant = null, id := "", digest := "") -> Dictionary:
	if authority.access.is_empty() or Time.get_ticks_msec() + 5000 >= authority.expires_at:
		var refresh := await renew_access()
		if refresh["status"] != 200:
			return refresh
	var prefix := "/v2/game" if compact and path.get_slice("?", 0) not in ["/device", "/weeks"] else GAME
	var reply := await raw(prefix + path, method, value, id, authority.access, digest)
	if reply["status"] == 401:
		var refresh := await renew_access()
		if refresh["status"] != 200:
			return refresh
		reply = await raw(prefix + path, method, value, id, authority.access, digest)
	return reply


func renew_access() -> Dictionary:
	if authority.refresh.is_empty():
		return {"status":401, "code":"disconnected", "body":{}}
	var reply := await raw("/v1/tokens/refresh", HTTPClient.METHOD_POST, {"refresh_token":authority.refresh})
	if reply["status"] == 401:
		await authority.clear()
		access_lost.emit()
	elif reply["status"] == 200 and not await authority.accept_tokens(reply["body"]):
		await authority.clear()
		access_lost.emit()
		return {"status":0, "code":"vault", "body":{}}
	return reply


func start_pairing() -> Dictionary:
	var reply := await raw("/v1/pairing", HTTPClient.METHOD_POST, {"device_label":"Rise of Khanate · Windows"})
	var info: Dictionary = reply["body"]
	if reply["status"] != 201 or not SyncWire.matches(info.get("device_code"), SyncWire.TOKEN) \
			or not SyncWire.matches(info.get("user_code"), "^[A-Za-z0-9_-]{12}$") \
			or info.get("verification_uri_complete") != origin + "/pair?user_code=" + info["user_code"] \
			or not SyncWire.integer(info.get("expires_in"), 1, 600) or not SyncWire.integer(info.get("interval"), 1, 60) \
			or not info.get("qr_svg") is String or info["qr_svg"].length() > 30000:
		return {}
	pairing = info
	var now := Time.get_ticks_msec()
	interval = int(info["interval"]) * 1000
	next_poll = now + interval
	deadline = now + int(info["expires_in"]) * 1000
	return {"code":info["user_code"], "qr":info["qr_svg"]}


func poll() -> String:
	var now := Time.get_ticks_msec()
	if pairing.is_empty() or now >= deadline:
		pairing.clear()
		return "expired_token"
	if now < next_poll:
		return "authorization_pending"
	var reply := await raw("/v1/pairing/token", HTTPClient.METHOD_POST, {"device_code":pairing["device_code"]})
	var status: String = reply["body"].get("status", "authorization_pending")
	if status == "slow_down":
		interval += 1000
	next_poll = Time.get_ticks_msec() + interval
	if status in ["access_denied", "expired_token", "approved"]:
		pairing.clear()
	if status == "approved" and not await authority.accept_tokens(reply["body"]):
		await authority.clear()
		return "vault"
	return status


func disconnect_pc() -> bool:
	var reply := await game("/device", HTTPClient.METHOD_DELETE, null, SyncWire.uid())
	if reply["status"] in [200, 401]:
		var cleared := await authority.clear()
		access_lost.emit()
		return cleared
	return false
