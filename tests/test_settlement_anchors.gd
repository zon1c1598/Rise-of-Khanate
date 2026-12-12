extends SceneTree
## Compares the rendered foundation with the projected geographic point in screen pixels.

var atlas: Node
var worst := 0.0
var samples := 0
var seen: Dictionary = {}
var output := ""
var phase := "after"


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	phase = args[0] if not args.is_empty() else "after"
	output = args[1] if args.size() > 1 else ""
	change_scene_to_file("res://scenes/atlas_demo.tscn")
	await _tick(4)
	atlas = current_scene
	if atlas == null or not atlas.loaded:
		quit(1)
		return
	if phase == "record":
		await _record()
		return
	_audit()
	await _capture("overview")
	var capital: Dictionary = atlas.world.cities_by_id["kz_pvl_pavlodar"]
	var suburb: Dictionary = atlas.world.cities_by_id["kz_pvl_atameken"]
	atlas.camera.focus_on((capital["position"] + suburb["position"]) * 0.5, 2.15)
	await _tick(3)
	_audit()
	await _capture("close")
	for iteration in 4:
		for factor: float in [1.23, 1.23, 1.0 / 1.23, 1.0 / 1.23]:
			atlas.camera.zoom_at(atlas.camera.map_area().get_center(), factor)
			for frame in 7:
				await process_frame
				_audit()
		atlas.camera.pan(Vector2(53, -27) * (1 if iteration % 2 == 0 else -1))
		atlas.select_city(suburb if iteration % 2 == 0 else capital)
		await _tick(2)
		_audit()
	for town in atlas.world.cities:
		atlas.focus_city(town["id"])
		await _tick(2)
		_audit()
	if DisplayServer.get_name() != "headless":
		for size in [Vector2i(1366, 768), Vector2i(1920, 1080), Vector2i(1440, 900)]:
			if OS.get_name() == "Windows" and size == DisplayServer.screen_get_size(root.current_screen):
				root.mode = Window.MODE_FULLSCREEN
			else:
				root.mode = Window.MODE_WINDOWED
				root.size = size
			await _tick(5)
			atlas.camera.fit_region()
			await _tick(5)
			if root.size != size:
				push_error("Window resize was not applied.")
				quit(1)
				return
			_audit()
	var expected := worst > 1.0 if phase == "before" else worst <= 1.0
	print("VIS-001 %s | %d settlements | %d samples | max drift %.4f screen px" % [phase, seen.size(), samples, worst])
	quit(0 if seen.size() == 11 and expected else 1)


func _audit() -> void:
	var transform := root.get_canvas_transform()
	var screen := root.get_screen_transform()
	for city in atlas.world.cities:
		var marker: SettlementMarker = atlas.labels.markers[city["id"]]
		if not marker.visible:
			continue
		var at: Vector2 = transform * city["position"]
		# The 50% / 86% point in the actual artwork destination is its foundation.
		var foundation := marker.shape_at_screen.position + marker.shape_at_screen.size * Vector2(0.5, 0.86)
		worst = maxf(worst, (screen * at).distance_to(screen * foundation))
		seen[city["id"]] = true
		samples += 1


func _record() -> void:
	await RenderingServer.frame_post_draw
	print("ANCHOR WALKTHROUGH READY")
	await create_timer(1.3).timeout
	atlas.focus_city("kz_pvl_pavlodar")
	for iteration in 3:
		for factor: float in [1.23, 1.23, 1.0 / 1.23, 1.0 / 1.23]:
			atlas.camera.zoom_at(atlas.camera.map_area().get_center() + Vector2(20, 35), factor)
			await create_timer(0.47).timeout
		atlas.camera.pan(Vector2(60, -25) * (1 if iteration % 2 == 0 else -1))
		atlas.select_city(atlas.world.cities_by_id["kz_pvl_atameken" if iteration % 2 == 0 else "kz_pvl_pavlodar"])
		await create_timer(0.42).timeout
	await create_timer(2.0).timeout
	quit()


func _capture(label: String) -> void:
	if output.is_empty() or DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	if image.save_jpg(output.path_join("%s-%s.jpg" % [phase, label]), 0.91) != OK:
		push_error("Could not save VIS-001 capture.")
		quit(1)


func _tick(frames: int) -> void:
	for frame in frames:
		await process_frame
