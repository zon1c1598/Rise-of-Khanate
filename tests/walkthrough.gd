extends SceneTree
## Graphical walkthrough for recording the actual stage 02 window.

func _initialize() -> void:
	call_deferred("_play")


func _play() -> void:
	change_scene_to_file("res://scenes/atlas_demo.tscn")
	await process_frame
	await process_frame
	var atlas := current_scene
	if atlas == null or not atlas.loaded:
		push_error("Stage 02 scene did not load")
		quit(1)
		return
	await RenderingServer.frame_post_draw
	print("WALKTHROUGH READY")
	await create_timer(2.1).timeout
	atlas.focus_city("kz_pvl_pavlodar")
	await create_timer(2.0).timeout
	atlas.focus_city("kz_pvl_atameken")
	await create_timer(1.6).timeout
	atlas.focus_city("kz_pvl_aksu")
	await create_timer(1.6).timeout
	atlas.focus_city("kz_pvl_bayanaul")
	await create_timer(2.7).timeout
	atlas.camera.fit_region()
	atlas.select_city(atlas.world.cities_by_id["kz_pvl_pavlodar"])
	for count in [40, 80, 160]:
		atlas.campaign.set_snapshot(count)
		await create_timer(1.95).timeout
	atlas.campaign.retreat()
	await create_timer(5.2).timeout
	quit()
