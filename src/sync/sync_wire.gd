class_name SyncWire
extends RefCounted

const ORIGIN := "http://localhost:48184"
const CHUNK := 256 * 1024
const CAP := 32 * CHUNK
const UUID := "^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"
const HEX := "^[a-f0-9]{64}$"
const KID := "^[a-f0-9]{32}$"
const TOKEN := "^[A-Za-z0-9_-]{43}$"


static func matches(value: Variant, pattern: String) -> bool:
	return value is String and RegEx.create_from_string(pattern).search(value) != null


static func integer(value: Variant, minimum: int, maximum: int) -> bool:
	return TerritoryCampaign.bounded_integer(value, minimum, maximum)


static func uid() -> String:
	var bytes := Crypto.new().generate_random_bytes(16)
	assert(bytes.size() == 16)
	bytes[6] = (bytes[6] & 15) | 64
	bytes[8] = (bytes[8] & 63) | 128
	var hex := bytes.hex_encode()
	return "%s-%s-%s-%s-%s" % [hex.left(8), hex.substr(8, 4), hex.substr(12, 4), hex.substr(16, 4), hex.substr(20)]


## v1 only signs and hashes bounded integer JSON. Save bytes have a separate digest.
static func canonical(value: Variant) -> String:
	if value is Dictionary:
		var keys: Array = value.keys()
		keys.sort()
		var fields := PackedStringArray()
		for key: String in keys:
			fields.append(JSON.stringify(key) + ":" + canonical(value[key]))
		return "{" + ",".join(fields) + "}"
	if value is Array:
		var items := PackedStringArray()
		for item: Variant in value:
			items.append(canonical(item))
		return "[" + ",".join(items) + "]"
	if integer(value, -9007199254740991, 9007199254740991):
		return str(int(value))
	return JSON.stringify(value)


static func sha(bytes: PackedByteArray) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():
		hashing.update(bytes)
	return hashing.finish().hex_encode()


static func monday(value: Variant) -> bool:
	if not value is String or value.length() != 10 or not TerritoryCampaign.valid_date(value + "T00:00:00Z"):
		return false
	return Time.get_datetime_dict_from_unix_time(day(value) * WeeklyModel.DAY_SECONDS)["weekday"] == 1


static func day(date: String) -> int:
	return Time.get_unix_time_from_datetime_string(date + "T00:00:00Z") / WeeklyModel.DAY_SECONDS


static func manifest(bytes: PackedByteArray, world_id: String) -> Dictionary:
	var parts: Array[Dictionary] = []
	for offset in range(0, bytes.size(), CHUNK):
		var part := bytes.slice(offset, offset + CHUNK)
		parts.append({"index":parts.size(), "octets":part.size(), "sha256":sha(part)})
	return {"save_version":6, "world_id":world_id, "sha256":sha(bytes), "octets":bytes.size(), "parts":parts}


static func valid_manifest(doc: Dictionary, receipt: Dictionary) -> bool:
	if doc.get("save_version") != 6 or doc.get("world_id") != receipt.get("world_id") \
			or doc.get("sha256") != receipt.get("checkpoint_sha256") or not integer(doc.get("octets"), 1, CAP) \
			or not doc.get("parts") is Array or not doc["parts"].size() in range(1, 33):
		return false
	var offset := 0
	for i in doc["parts"].size():
		var part: Variant = doc["parts"][i]
		if not part is Dictionary or part.get("index") != i or not integer(part.get("octets"), 1, CHUNK) \
				or not matches(part.get("sha256"), HEX):
			return false
		offset += int(part["octets"])
	return offset == doc["octets"] and canonical(doc).sha256_text() == receipt.get("manifest_sha256")


static func valid_receipt(receipt: Variant) -> bool:
	if not receipt is Dictionary or receipt.get("contract_version") != 1 or not integer(receipt.get("writer_epoch"), 1, 2147483647):
		return false
	for name in ["account_ref", "world_id", "commit_id", "request_id", "operation_id", "checkpoint_id"]:
		if not matches(receipt.get(name), UUID):
			return false
	var parent: Variant = receipt.get("parent_head")
	if not monday(receipt.get("week_start")) or not monday(receipt.get("next_week")) \
			or not matches(receipt.get("checkpoint_sha256"), HEX) or not matches(receipt.get("manifest_sha256"), HEX) \
			or not matches(receipt.get("key_id"), KID) or not matches(receipt.get("signature"), "^[A-Za-z0-9_-]{86}$") \
			or not receipt.get("issued_at") is String:
		return false
	if parent == null:
		return receipt["commit_id"] == receipt["operation_id"] and receipt["week_start"] == receipt["next_week"]
	return matches(parent, UUID) and parent != receipt["commit_id"] \
		and day(receipt["next_week"]) - day(receipt["week_start"]) == 7


static func valid_compact_receipt(receipt: Variant) -> bool:
	if not receipt is Dictionary or receipt.get("contract_version") != 2 \
			or not integer(receipt.get("sequence"), 0, 9000000000):
		return false
	for field in ["account_ref", "world_id", "head", "request_id", "operation_id"]:
		if not matches(receipt.get(field), UUID):
			return false
	var parent: Variant = receipt.get("parent_head")
	return (parent == null if receipt["sequence"] == 0 else matches(parent, UUID)) \
		and matches(receipt.get("record_sha256"), HEX) and matches(receipt.get("state_sha256"), HEX) \
		and matches(receipt.get("key_id"), KID) and matches(receipt.get("signature"), "^[A-Za-z0-9_-]{86}$")


static func valid_key(jwk: Variant, pinned: String) -> bool:
	return jwk is Dictionary and matches(pinned, KID) and jwk.get("kid") == pinned \
		and jwk.get("alg") == "ES256" and jwk.get("use") == "sig" and jwk.get("kty") == "EC" \
		and jwk.get("crv") == "P-256" and matches(jwk.get("x"), TOKEN) and matches(jwk.get("y"), TOKEN) \
		and canonical({"crv":jwk["crv"], "kty":jwk["kty"], "x":jwk["x"], "y":jwk["y"]}).sha256_text().left(32) == pinned


static func valid_event(item: Variant, sequence: int) -> bool:
	if not item is Dictionary or not integer(item.get("feed_seq"), sequence + 1, 9007199254740990) \
			or not matches(item.get("event_hash"), HEX) or not item.get("result") is Dictionary:
		return false
	var packet: Dictionary = item["result"]
	if packet.get("contract_version") != 1 or packet.get("policy") != "synthetic-82-v1" \
			or packet.get("timezone") != "Asia/Almaty" or not monday(packet.get("week_start")) \
			or not matches(packet.get("event_id"), UUID) or not integer(packet.get("revision"), 1, 2147483647) \
			or canonical(packet).sha256_text() != item["event_hash"]:
		return false
	match packet.get("status"):
		"pending":
			return not packet.has("rating") and packet.get("origin_check") in ["clear", "review"] \
				and packet.get("reason") in ["coverage", "source_conflict", "classifier_pending", "revision_review"]
		"frozen":
			return not packet.has("rating") and packet.get("origin_check") == "clear" and packet.get("reason") == "explicit_freeze"
		"rated":
			return packet.get("origin_check") == "clear" and not packet.has("reason") \
				and _valid_rating(packet.get("rating"), day(packet["week_start"]))
	return false


static func _valid_rating(rating: Variant, start: int) -> bool:
	if not rating is Dictionary or not rating.get("days") is Array or rating["days"].size() != 7 \
			or not rating.get("valid_sets") is Dictionary or rating["valid_sets"].size() != WeeklyModel.GROUP_PLAN.size() \
			or not integer(rating.get("t_bp"), -10000, 10000) or not rating.get("cardio_credited") is bool \
			or not rating.get("nutrition_threshold_exceeded") is bool:
		return false
	for group: String in WeeklyModel.GROUP_PLAN:
		if not integer(rating["valid_sets"].get(group), 0, WeeklyModel.GROUP_PLAN[group]):
			return false
	var flex := 0
	for offset in 7:
		var row: Variant = rating["days"][offset]
		if not row is Dictionary or row.get("date") != WeeklyModel.date(start + offset):
			return false
		match row.get("mode"):
			"ordinary":
				if not integer(row.get("s_bp"), -10000, 10000):
					return false
			"flex_rated", "flex_neutral":
				if flex > 0 or (row.has("s_bp") if row["mode"] == "flex_neutral" else not integer(row.get("s_bp"), -10000, -1)):
					return false
				flex += 1
			_:
				return false
	return true


static func weekly_command(packet: Dictionary, ordinal: int) -> Dictionary:
	var command := {"kind":"week_close", "id":packet["event_id"], "source_event":packet["event_id"], "week":ordinal,
		"monday":packet["week_start"], "synthetic":true, "status":"frozen" if packet["status"] == "frozen" else "active"}
	if packet["status"] == "rated":
		var rating: Dictionary = packet["rating"]
		var days: Array[Dictionary] = []
		for row: Dictionary in rating["days"]:
			var entry := {"flex":row["mode"] != "ordinary", "neutral":row["mode"] == "flex_neutral"}
			if row.has("s_bp"):
				entry["score"] = float(row["s_bp"]) / 10000.0
			days.append(entry)
		command.merge({"days":days, "training_score":float(rating["t_bp"]) / 10000.0,
			"validated_sets":rating["valid_sets"], "cardio":rating["cardio_credited"],
			"nutrition_threshold_exceeded":rating["nutrition_threshold_exceeded"]})
	return command
