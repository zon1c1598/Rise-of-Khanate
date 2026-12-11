extends SceneTree
## Capture the same scenario sequence in the reference and polished native builds.

var output := ""
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty() or DisplayServer.get_name() == "headless":
		push_error("Pass a capture directory and use a graphical display")
		quit(1)
		return
	output = args[0]
	change_scene_to_file("res://scenes/atlas_demo.tscn")
	await process_frame
	await process_frame
	var atlas := current_scene
	if atlas == null or not atlas.loaded:
		push_error("Atlas failed to load")
		quit(1)
		return
	await _capture("01-overview-5")
	atlas.focus_city("kz_pvl_pavlodar")
	await _capture("02-pavlodar")
	var capital: Vector2 = atlas.world.cities_by_id["kz_pvl_pavlodar"]["position"]
	var suburb: Vector2 = atlas.world.cities_by_id["kz_pvl_atameken"]["position"]
	atlas.camera.focus_on((capital + suburb) * .5, 3.75)
	await _capture("03-pavlodar-atameken")
	for pair in [["aksu", "04-aksu"], ["ekibastuz", "05-ekibastuz"], ["bayanaul", "06-bayanaul"]]:
		atlas.focus_city("kz_pvl_" + pair[0])
		await _capture(pair[1])
	atlas.camera.fit_region()
	atlas.select_city(atlas.world.cities_by_id["kz_pvl_pavlodar"])
	for count in [40, 80, 160]:
		atlas.campaign.set_snapshot(count)
		await create_timer(CampaignPreview.DURATION + 0.16).timeout
		await _capture("07-ownership-%d" % count)
	atlas.campaign.retreat()
	await create_timer(CampaignPreview.DURATION * 0.43).timeout
	await _capture("08-retreat")
	quit(0 if failures == 0 else 1)


func _capture(stem: String) -> void:
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var filename := "%s-%dx%d.jpg" % [stem, root.size.x, root.size.y]
	if image.get_size() != root.size or image.save_jpg(output.path_join(filename), 0.91) != OK:
		failures += 1
		push_error("Could not capture " + filename)
	else:
		print("CAPTURE ", filename)
