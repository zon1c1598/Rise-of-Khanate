extends SceneTree

var atlas: Node
var out := ""
var checks := 0
var errors := 0

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if not args.is_empty():
		out = args[0]
	change_scene_to_file("res://scenes/atlas_sandbox.tscn")
	await frames()
	atlas = current_scene
	check(atlas.session.state["format_version"] == 4, "new sandbox uses active balance")
	var price: Dictionary = atlas.expansion_plan["price"]
	check(price["provisions"] > 0 and atlas.hud.plan_details.tooltip_text.contains("Предел скидки"),
		"preview explains the price calculation")
	await snap("01-quote")
	click(atlas.hud.treasury_button)
	await frames()
	var panel: EconomyPanel = atlas.hud.economy_panel
	check(panel.visible and root.get_visible_rect().encloses(panel.get_global_rect()), "treasury fits viewport")
	check(panel.forecast.text.contains("Провизия"), "forecast considers supply")
	await snap("02-treasury")
	panel._show_rules()
	await frames()
	check(panel.rules_dialog.visible and panel.rules_dialog.dialog_text.contains("логистика"), "readable rules are available")
	await snap("03-rules")
	panel.rules_dialog.confirmed.emit()
	panel.hide()
	await frames()
	click(atlas.hud.construction_button)
	await frames()
	var construction: ConstructionPanel = atlas.hud.construction_panel
	check(construction.visible and root.get_visible_rect().encloses(construction.get_global_rect()), "construction fits viewport")
	var offer: Dictionary = construction.cards["farm"]["offer"]
	check(offer["provisions"] > 0 and construction.cards["farm"]["button"].text.contains("пров."), "build card explains shared supply")
	check(construction.cards["palace"]["button"].tooltip_text.contains("Склад")
		and construction.cards["stable"]["button"].tooltip_text.contains("5 логистики"), "next effects explain the warehouse and convoy cap")
	click(construction.cards["farm"]["button"])
	click(construction.cards["farm"]["button"])
	await frames()
	var game: CampaignSession = atlas.session
	check(game.rules.construction.level(game.state, TerritoryCampaign.CAPITAL, "farm") == 1, "rapid build click cannot double debit")
	await snap("04-construction")
	print("Balance UI | %s | %d/%d checks passed" % [root.size, checks-errors, checks])
	quit(0 if errors==0 else 1)

func frames() -> void:
	for i in 5:
		await process_frame

func click(target: Control) -> void:
	for pressed in [true,false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = target.get_global_rect().get_center()
		event.global_position = event.position
		event.pressed = pressed
		root.push_input(event,true)

func snap(label: String) -> void:
	if out.is_empty():
		return
	await RenderingServer.frame_post_draw
	var file := out.path_join("%s-%dx%d.jpg" % [label,root.size.x,root.size.y])
	check(root.get_texture().get_image().save_jpg(file,0.91)==OK,"capture "+label)

func check(ok: bool, label: String) -> void:
	checks+=1
	if ok:
		print("PASS ",label)
	else:
		push_error(label)
		errors+=1
