class_name SyncAuthority
extends Node

const HELPER := "res://.godot/linked-authority.exe"

var vault_path: String
var pinned_key: String
var jwk: Dictionary = {}
var access := ""
var refresh := ""
var expires_at := 0


func verify(receipt: Dictionary) -> bool:
	return await verify_many([receipt])


func verify_many(receipts: Array) -> bool:
	if not SyncWire.valid_key(jwk, pinned_key) or receipts.is_empty() or receipts.size() > 8:
		return false
	var checks: Array[Dictionary] = []
	for receipt: Dictionary in receipts:
		if not (SyncWire.valid_receipt(receipt) or SyncWire.valid_compact_receipt(receipt)) or receipt["key_id"] != pinned_key:
			return false
		var fields := receipt.duplicate()
		fields.erase("signature")
		checks.append({"hash":Marshalls.raw_to_base64(SyncWire.canonical(fields).sha256_buffer()), "signature":receipt["signature"]})
	var result := await call_windows({"mode":"verify", "x":jwk["x"], "y":jwk["y"], "checks":JSON.stringify(checks)})
	return result.get("ok", false)


func load_vault() -> bool:
	var result := await call_windows({"mode":"load"})
	if result.get("ok", false) and SyncWire.matches(result.get("token"), SyncWire.TOKEN):
		refresh = result["token"]
	return result.get("ok", false)


func accept_tokens(reply: Dictionary) -> bool:
	if not SyncWire.matches(reply.get("refresh_token"), SyncWire.TOKEN) \
			or not SyncWire.matches(reply.get("access_token"), SyncWire.TOKEN) \
			or not SyncWire.integer(reply.get("expires_in"), 10, 900):
		return false
	var result := await call_windows({"mode":"save", "token":reply["refresh_token"]})
	if not result.get("ok", false):
		return false
	access = reply["access_token"]
	refresh = reply["refresh_token"]
	expires_at = Time.get_ticks_msec() + int(reply["expires_in"]) * 1000
	return true


func clear() -> bool:
	access = ""
	refresh = ""
	expires_at = 0
	var result := await call_windows({"mode":"clear"})
	return result.get("ok", false)


func call_windows(request: Dictionary, storage_path := "") -> Dictionary:
	if OS.get_name() != "Windows":
		return {}
	request["path"] = ProjectSettings.globalize_path(vault_path if storage_path.is_empty() else storage_path)
	var worker := Thread.new()
	if worker.start(_pipe.bind(JSON.stringify(request))) != OK:
		return {}
	while worker.is_alive():
		await get_tree().process_frame
	return worker.wait_to_finish()


static func _pipe(line: String) -> Dictionary:
	if not FileAccess.file_exists(HELPER):
		return {}
	var pipe := OS.execute_with_pipe(ProjectSettings.globalize_path(HELPER), [])
	if pipe.is_empty():
		return {}
	pipe["stdio"].store_line(line)
	pipe["stdio"].flush()
	var response: Variant = JSON.parse_string(pipe["stdio"].get_line())
	pipe["stdio"].close()
	pipe["stderr"].close()
	return response if response is Dictionary else {}
