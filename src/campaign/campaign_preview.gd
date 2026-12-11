class_name CampaignPreview
extends CampaignVisual
## Art review tool. Presets never read or write a campaign slot.

const STATES := [5, 40, 80, 160]
const RESOURCES := {
	5: [460, 780, 310, 120],
	40: [1280, 2160, 860, 390],
	80: [2980, 3980, 1670, 650],
	160: [6080, 7560, 3640, 1210],
}

var _order: Array[String] = []


func configure(order: Array[String]) -> void:
	_order = order
	duration = DURATION
	reset(_order.slice(0, STATES[0]))


func set_snapshot(next: int) -> void:
	if next not in STATES or next == count:
		return
	var affected := _order.slice(mini(count, next), maxi(count, next))
	if next < count:
		affected.reverse()
	present(_order.slice(0, next), affected)


func retreat() -> void:
	var index := STATES.find(count)
	if index > 0:
		set_snapshot(STATES[index - 1])
