class_name BalanceEvents
extends RefCounted
## Independent campaign-event draw. Only calendar, configuration and RNG enter.

static func retreat_size(day: int, policy: Dictionary, rng: RandomNumberGenerator) -> int:
	if day % int(policy["interval"]) != 0:
		return 0
	if rng.randi_range(1, 100) > int(policy["chance_percent"]):
		return 0
	return rng.randi_range(int(policy["min_loss"]), int(policy["max_loss"]))
