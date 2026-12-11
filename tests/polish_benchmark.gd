extends SceneTree
## Native X11 benchmark shared by the reference and polished builds.

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var arguments := OS.get_cmdline_user_args()
	var load_start := Time.get_ticks_usec()
	change_scene_to_file("res://scenes/atlas_demo.tscn")
	await process_frame
	await process_frame
	var atlas := current_scene
	if atlas == null or not atlas.loaded or DisplayServer.get_name() == "headless":
		push_error("Benchmark needs the graphical atlas")
		quit(1)
		return
	await RenderingServer.frame_post_draw
	print("FIRST_FRAME ", snappedf((Time.get_ticks_usec() - load_start) / 1000.0, 0.1))
	atlas.campaign.set_reduced_motion(true)
	atlas.campaign.set_snapshot(80)
	await _sample("overview_80", 48)
	if "--isolate" in arguments:
		# Every trial starts from the same settled state and hides only the named layers.
		await _isolate(atlas.layers, "without_terrain", ["SurroundingSteppe", "PaintedSteppe"])
		await _isolate(atlas.layers, "without_scenery", ["ReliefAndVegetation"])
		await _isolate(atlas.layers, "without_water", ["Water"])
	quit()


func _isolate(layers: Node, label: String, names: Array) -> void:
	var hidden: Array[CanvasItem] = []
	for child in layers.get_children():
		if String(child.name) in names and child.visible:
			child.hide()
			hidden.append(child)
	if hidden.is_empty():
		return
	await _sample(label, 24)
	for layer in hidden:
		layer.show()


func _sample(label: String, frames: int) -> void:
	for index in 12:
		await RenderingServer.frame_post_draw
	var elapsed: Array[float] = []
	var draw_calls := 0
	var objects := 0
	var primitives := 0
	var last := Time.get_ticks_usec()
	for index in frames:
		await RenderingServer.frame_post_draw
		var current := Time.get_ticks_usec()
		elapsed.append((current - last) / 1000.0)
		last = current
		draw_calls += root.get_render_info(Viewport.RENDER_INFO_TYPE_CANVAS, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)
		objects += root.get_render_info(Viewport.RENDER_INFO_TYPE_CANVAS, Viewport.RENDER_INFO_OBJECTS_IN_FRAME)
		primitives += root.get_render_info(Viewport.RENDER_INFO_TYPE_CANVAS, Viewport.RENDER_INFO_PRIMITIVES_IN_FRAME)
	var mean := 0.0
	for sample in elapsed:
		mean += sample / frames
	elapsed.sort()
	print("BENCH ", JSON.stringify({
		"scenario": label, "width": root.size.x, "height": root.size.y, "frames": frames,
		"mean_ms": snappedf(mean, 0.01), "fps": snappedf(1000.0 / mean, 0.1),
		"p95_ms": snappedf(elapsed[ceili(frames * 0.95) - 1], 0.01),
		"canvas_draw_calls": snappedf(float(draw_calls) / frames, 0.1),
		"canvas_objects": snappedf(float(objects) / frames, 0.1),
		"canvas_primitives": snappedf(float(primitives) / frames, 0.1),
	}))
