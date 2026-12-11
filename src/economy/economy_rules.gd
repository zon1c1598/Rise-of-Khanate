class_name EconomyRules
extends RefCounted
## Immutable versions used both by current operations and historical replay.

const DEFAULT_VERSION := 2
const RESOURCES := ["gold", "provisions", "power", "logistics"]
const RESOURCE_NAMES := {
	"gold": "Золото", "provisions": "Провизия", "power": "Военная мощь", "logistics": "Логистика",
}

var _versions: Dictionary = {}


func get_version(version: int) -> Dictionary:
	if _versions.has(version):
		return _versions[version]
	if version not in [2, 3, 4, 5, 6, 7, 8]:
		return {}
	var file := FileAccess.open("res://data/economy/v%d.json" % version, FileAccess.READ)
	if file == null:
		return {}
	var config: Variant = JSON.parse_string(file.get_as_text())
	if not config is Dictionary or config.get("version") != version:
		return {}
	if config.has("inherits"):
		var parent: int = config["inherits"]
		if parent >= version:
			return {}
		var inherited := get_version(parent)
		if inherited.is_empty():
			return {}
		var merged := inherited.duplicate(true)
		merged.merge(config, true)
		config = merged
	_versions[version] = config
	return config


static func zero() -> Dictionary:
	return {"gold": 0, "provisions": 0, "power": 0, "logistics": 0}


static func describe(delta: Dictionary, signed := true) -> String:
	var parts: Array[String] = []
	for resource: String in RESOURCES:
		var quantity: int = delta.get(resource, 0)
		if quantity != 0:
			var amount := "%+d" % quantity if signed else str(absi(quantity))
			parts.append("%s %s" % [RESOURCE_NAMES[resource], amount])
	return " · ".join(parts) if not parts.is_empty() else "Без изменения"

static func is_integer(value: Variant, low: int, high: int) -> bool:
	return (value is int or value is float) and value >= low and value <= high and value == floorf(value)
