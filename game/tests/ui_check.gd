extends SceneTree
## Drives the real game with pretend key presses and mouse clicks and checks what happens: the title screen,
## walking up to an instrument, its instruction card and input, the amps and their loop pedals, playing it, editing its pattern, the tempo and click, adding and removing instruments, the
## Speaker, the menu, the mixer and meter, the room's size and walls.
## Run: godot --headless --path game --script tests/ui_check.gd -- --silent
## (--silent keeps it from making a sound or touching saved settings; the exit code is the number of failures)

var main
var view: SubViewport  # headless runs only get a 64-pixel window, so the game runs in a full-size off-screen one
var failures := 0
var on_mac := OS.get_name() == "macOS"
var cmd := "⌘" if on_mac else "Ctrl+"  # how the screen names the Cmd shortcuts
# The plug-ins the checks use: Apple's Audio Units on a Mac, which every Mac has; elsewhere the checks' own VST3s
# (tests/vst3_test_plugin.cpp) stand in, the one instrument doing for both of Apple's.
var delay_name := "AUDelay" if on_mac else "SR Test Echo"
var reverb_name := "AUReverb2" if on_mac else "SR Test Gain"
var synth_name := "DLSMusicDevice" if on_mac else "SR Test Tone"
var sampler_name := "AUSampler" if on_mac else "SR Test Tone"
var plugin_maker := "Apple" if on_mac else "StudioSim checks"
var preset_extension := ".aupreset" if on_mac else ".vstpreset"
const TrackMenu := preload("res://scripts/track_menu.gd")
const KitMics := preload("res://scripts/kit_mics.gd")
const Avatar := preload("res://scripts/avatar.gd")
const Models := preload("res://scripts/instrument_models.gd")
const TogetherGuest := preload("res://tests/together_guest.gd")


func _initialize() -> void:
	view = SubViewport.new()
	view.size = Vector2i(1280, 760)
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(view)
	main = load("res://main.tscn").instantiate()
	view.add_child(main)
	view.notification(Node.NOTIFICATION_VP_MOUSE_ENTER)  # as a real window does when the mouse is over it
	create_timer(300.0).timeout.connect(_on_timeout)  # a script error would otherwise leave this running for ever (a run takes 2½ minutes on a Mac)
	_run()


func _on_timeout() -> void:
	print("TIMED OUT: the checks did not finish (look for a script error above)")
	quit(1)


func check(ok: bool, what: String, detail := "") -> void:
	print("  [%s] %s  (%s)" % ["pass" if ok else "FAIL", what, detail])
	if not ok:
		failures += 1


## (These two are functions of their own, not part of _run: that one is as long as a GDScript function can safely be,
## and a few more variables in it crashed Godot far further down. New checks with variables of their own go in
## functions like these.)
## The gap between two pedals, clicked: a pedal added there, in front of the amp or in its loop.
## A mic's panel sees it from just behind it, along its aim (its model in sight, its name over it not), and never from
## outside the room; V, or the button over the view, switches to its capsule and back, and is remembered.
func _check_mic_views(mp, mic) -> void:
	var aim: Vector3 = mic.mic_aim()
	var eye: Transform3D = mp._eye.global_transform
	var back: Vector3 = mic.global_position - eye.origin
	var model_seen: bool = mic._model.find_children("*", "MeshInstance3D", true, false).all(func(m): return m.layers & mp._eye.cull_mask != 0)
	var name_hidden: bool = mic._label.layers & mp._eye.cull_mask == 0
	var points: Dictionary = mp.axis_on_screen()
	var on_view: Rect2 = Rect2(Vector2.ZERO, mp._view.size)
	check(main.settings.mic_view == "behind" and not mp.from_capsule() and back.dot(aim) > 0.5 and back.length() < 1.0 and
		(-eye.basis.z).dot(aim) > 0.9 and eye.origin.y > mic.global_position.y and model_seen and name_hidden and
		points.capsule != null and points.cross != null and on_view.has_point(points.capsule) and on_view.has_point(points.cross) and
		mp._behind_button.button_pressed and not mp._capsule_button.button_pressed,
		"a mic's panel sees it from just behind and above, along its aim: the mic in sight (its name over it not), its axis drawn from its capsule to the cross",
		"%.2f m back, %.2f m up" % [back.dot(aim), eye.origin.y - mic.global_position.y])
	var spot: Vector3 = mic.global_position
	var half: Vector3 = main.room.size / 2.0
	var bearing: float = main.mic_bearing(mic)
	main.set_mic_spot(mic, spot.x, -half.z + 0.2)  # its back to the north wall, pointing away from it
	main.set_mic_bearing(mic, 180.0)
	await frames(2)
	var by_wall: Vector3 = mp._eye.global_position
	check(by_wall.z > -half.z and by_wall.z < mic.global_position.z,
		"backed up to a wall, the view from behind it stays in the room, nearer it", "%.2f m from the wall" % (by_wall.z + half.z))
	main.set_mic_bearing(mic, bearing)
	main.set_mic_spot(mic, spot.x, spot.z)
	await tap(KEY_V)
	var model_hidden: bool = mic._model.find_children("*", "MeshInstance3D", true, false).all(func(m): return m.layers & mp._eye.cull_mask == 0)
	var from_capsule: bool = (main.settings.mic_view == "capsule" and mp._eye.global_position.is_equal_approx(mic.global_position) and model_hidden and
		mp._capsule_button.button_pressed and mp.axis_on_screen().cross == mp._view.size / 2.0 and mp.guide_text().contains("V from behind it"))
	mp._behind_button.pressed.emit()
	await frames(2)
	check(from_capsule and main.settings.mic_view == "behind" and not mp._eye.global_position.is_equal_approx(mic.global_position),
		"V switches it to the view from its capsule (its model out of the way, the cross at the middle), and its button back")


## Each cabinet's speakers drawn where the audio core hears them: a speaker for each cone, its middle on the grille's
## plane over the cone's, its dust cap's top CONE_DEPTH behind it (Models.speakers); the grille and baffle there too.
func _check_cabinet_speakers() -> void:
	var wrong := []
	for cabinet in Models.CABINETS:
		var built: Dictionary = Models.build("guitar_combo", Color.WHITE, cabinet)
		var heard: Array = Models.speakers(cabinet, true).cones
		var drawn := []
		var cap_top := INF
		for child in built.node.get_children():
			if child is MeshInstance3D and child.mesh is ArrayMesh and child.mesh.get_surface_count() == 5:
				drawn.append(child.position - Vector3(0, 0, Models.CONE_DEPTH))
				var points: PackedVector3Array = child.mesh.surface_get_arrays(4)[Mesh.ARRAY_VERTEX]
				cap_top = -Array(points).map(func(v: Vector3) -> float: return v.z).max()
		var matched := drawn.size() == heard.size() and heard.all(func(c: Vector3) -> bool:
			return drawn.any(func(d: Vector3) -> bool: return d.distance_to(c) < 0.001))
		if not matched or absf(cap_top - Models.CONE_DEPTH) > 0.0005:
			wrong.append("%s (%d drawn, %d heard, cap %.3f m back)" % [cabinet, drawn.size(), heard.size(), cap_top])
		built.node.free()
	check(wrong.is_empty(), "every cabinet's speakers are drawn where they are heard, behind the grille, their dust caps 4 cm back",
		", ".join(wrong))


## An amp's input level (Instrument to begin with, +16 dB; Line, 0 dB; a trim), kept with its settings; and its input
## switch saying so when it is off but armed, and so still heard.
func _check_amp_input(panel, amp) -> void:
	var at_first: String = amp.amp_input
	var shown_first: int = panel._input_level.selected
	panel._input_level.item_selected.emit(1)
	panel._trim.value_changed.emit(3.0)
	await frames(2)
	var kept: Dictionary = main.library.instrument_settings(amp).amp
	check(at_first == "instrument" and shown_first == 0 and amp.amp_input == "line" and is_equal_approx(amp.amp_input_db(), 3.0) and
		str(kept.get("input", "")) == "line" and is_equal_approx(float(kept.get("trim_db", 0.0)), 3.0),
		"an amp's input level: Instrument (Hi-Z) to begin with, Line chosen, a trim on it, kept with its settings",
		"%s, %+.1f dB" % [amp.amp_input, amp.amp_input_db()])
	main.set_amp_input(amp, "instrument", 0.0)
	var was_on: bool = amp.input_on
	main.set_input(amp, false)
	main.timeline.set_armed(amp, true)
	await frames(2)
	var armed_text: String = panel._input_switch.text
	main.timeline.set_armed(amp, false)
	await frames(2)
	check(armed_text == "Input off (armed: still heard)" and panel._input_switch.text == "Input off",
		"an armed amp's input switch, off, says it is still heard; disarmed, it is off", armed_text)
	main.set_input(amp, was_on)


func _check_pedal_gaps(panel, amp, order: Array) -> void:
	var kinds_before: Array = amp.pedals.map(func(p): return p.kind)
	await click(panel._gaps[1].get_global_rect().get_center())
	var gap_menu: bool = panel._add_menu.visible
	panel._add_menu.id_pressed.emit(order.find("compressor"))
	panel._add_menu.hide()
	await frames(3)
	var between: bool = amp.pedals.size() == 5 and amp.pedals[1].kind == "compressor" and not amp.pedals[1].get("in_loop", false) and \
		panel.selected == 1 and main.audio.get_pedal_loop(amp.source_id) == 1
	await click(panel._gaps[4].get_global_rect().get_center())  # (before the delay, the loop's only pedal)
	panel._add_menu.id_pressed.emit(order.find("reverb"))
	panel._add_menu.hide()
	await frames(3)
	check(gap_menu and between and amp.pedals.size() == 6 and amp.pedals[4].kind == "reverb" and amp.pedals[4].get("in_loop", false) and
		amp.pedals[5].kind == "delay" and main.audio.get_pedal_loop(amp.source_id) == 2 and panel.front_count() == 4,
		"a click in the gap between two pedals adds one there: in front of the amp, and at the start of its loop",
		", ".join(amp.pedals.map(func(p): return p.kind)))
	main.remove_pedal(amp, 4)
	main.remove_pedal(amp, 1)
	panel.selected = 3
	panel._refresh()
	await frames(2)
	check(amp.pedals.map(func(p): return p.kind) == kinds_before and main.audio.get_pedal_loop(amp.source_id) == 1, "(and the board is as it was)")


## Which inputs are on and which tracks are record-ready are saved with a room, and put back when it is opened again;
## and the title screen says which build this is.
func _check_inputs_kept() -> void:
	print("Inputs and record-ready tracks kept with the room")
	var session = main.session
	var keys = main.add_instrument("keys", Vector3(1.0, 0.0, 0.0))
	var bass = main.add_instrument("bass", Vector3(-1.0, 0.0, 0.0))
	await frames(2)
	session.save()
	main.set_input(keys, true)
	main.timeline.set_armed(bass, true)
	var counted: bool = session.has_unsaved_changes()
	session.save()
	var kept: Array = main.library.read_room_file(session.path).instruments
	check(not counted and kept.size() == 2 and kept[0].get("input_on", false) and not kept[0].get("armed", false) and
		kept[1].get("armed", false) and not kept[1].get("input_on", false),
		"an input switched on and a track made record-ready are saved with the room (though not changes to it by themselves)")
	var problem: String = session.open(session.path)
	await frames(3)
	var back_keys = main.find_instrument("keys")
	var back_bass = main.find_instrument("bass")
	check(problem == "" and back_keys != null and back_keys.input_on and not back_keys.armed and back_bass != null and back_bass.armed and
		not back_bass.input_on and not session.has_unsaved_changes(), "and opened again, the room has them as they were", problem)
	main.set_input(back_keys, false)
	main.timeline.set_armed(back_bass, false)
	main.remove_instrument(back_keys)
	main.remove_instrument(back_bass)
	session.save()
	var version: String = main.title._version.text
	check(version.begins_with("Version %s" % str(ProjectSettings.get_setting("application/config/version"))) and version.contains("build "),
		"the title screen says which version this is, and which build", version)


## Alt-click on a peak readout: every one of them cleared, the masters' too. The room is quietened first, so that a
## readout cleared reads nothing at all: with the groove going, the frames after the click can catch a drum hit as loud
## as anything held at 0 dB (and a channel's meter, read before its fader, holds no more than its loudest hit).
func _check_peaks_cleared(mix, drums, pad) -> void:
	var held_master: float = main.master_peak_hold
	var held_drums: float = drums.peak_hold
	main.set_sequence_running(false)
	await seconds(2.0)  # (the last notes die away: the pad's release, the longest, takes a second or so)
	var press_alt := InputEventMouseButton.new()
	press_alt.button_index = MOUSE_BUTTON_LEFT
	press_alt.pressed = true
	press_alt.alt_pressed = true
	mix._on_peak_input(press_alt, pad)
	await frames(3)
	var holds := [main.master_peak_hold, main.room_peak_hold, main.mix_peak_hold, main.reverb_peak_hold]
	for inst in main.instruments + main.folders + main.auxes:
		holds.append(inst.peak_hold)
	main.set_sequence_running(true)
	check(held_master > 0.5 and held_drums > 0.1 and holds.max() < 0.01, "Alt-clicking a peak readout clears them all, the master's too",
		"master held %.2f, the drums %.2f; the loudest now %.3f" % [held_master, held_drums, holds.max()])


## Open pressed on the rooms page: the room put in place a step at a time, the screen saying how far it has got.
func _open_and_watch(rooms, room_name: String) -> void:
	await click(rooms._open.get_global_rect().get_center())
	var loading_shown: bool = main.loading.is_open() and main.session.loading and main.loading._title.text == "Opening %s" % room_name
	var loading_step: String = main.loading._step.text
	await seconds(1.0)
	check(loading_shown and loading_step.begins_with("Setting up ") and not main.loading.is_open() and not main.session.loading,
		"a room being opened is put in place a step at a time, the screen saying how far it has got", loading_step)


## A check this machine can't make (the plug-ins it needs are a Mac's).
func skip(what: String, why: String) -> void:
	print("  [skip] %s  (%s)" % [what, why])


## A plug-in's id, by its name: Apple's as they always are, the checks' own as this machine's scan found them.
func plugin_id(plugin_name: String) -> String:
	if on_mac:
		return {"AUDelay": "AU:61756678:64656c79:6170706c", "AUReverb2": "AU:61756678:72766232:6170706c"}.get(plugin_name, "")
	for p in main.available_plugins():
		if p.name == plugin_name:
			return str(p.id)
	return ""


func key(code: int, pressed := true) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.keycode = code
	e.pressed = pressed
	view.push_input(e)


func tap(code: int) -> void:
	key(code, true)
	await frames(2)
	key(code, false)
	await frames(2)


## A key pressed and let go with Ctrl and Shift held.
func control_shift_tap(code: int) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.physical_keycode = code
		e.keycode = code
		e.ctrl_pressed = true
		e.shift_pressed = true
		e.pressed = pressed
		view.push_input(e)
		await frames(2)


## A key pressed and let go with Cmd held (and Shift, with `shift`).
func command_tap(code: int, shift := false) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.physical_keycode = code
		e.keycode = code
		e.meta_pressed = true
		e.shift_pressed = shift
		e.pressed = pressed
		view.push_input(e)
		await frames(2)


func click(pos: Vector2, button := MOUSE_BUTTON_LEFT) -> void:
	var move := InputEventMouseMotion.new()
	move.position = pos
	move.global_position = pos
	move.relative = Vector2(2, 1)
	view.push_input(move)
	await frames(1)
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.position = pos
		e.global_position = pos
		e.button_index = button
		e.pressed = pressed
		view.push_input(e)
		await frames(1)
	await frames(2)


## Moves the mouse over a point, as hovering does.
func hover(pos: Vector2) -> void:
	var move := InputEventMouseMotion.new()
	move.position = pos
	move.global_position = pos
	move.relative = Vector2(2, 1)
	view.push_input(move)
	await frames(2)


## Drags with the mouse from one point to another and lets go there: Godot's own drag and drop.
func mouse_drag(from: Vector2, to: Vector2) -> void:
	await hover(from)
	var grab := InputEventMouseButton.new()
	grab.position = from
	grab.global_position = from
	grab.button_index = MOUSE_BUTTON_LEFT
	grab.pressed = true
	view.push_input(grab)
	await frames(1)
	for step in 8:
		var at: Vector2 = from.lerp(to, (step + 1) / 8.0)
		var move := InputEventMouseMotion.new()
		move.position = at
		move.global_position = at
		move.relative = (to - from) / 8.0
		move.button_mask = MOUSE_BUTTON_MASK_LEFT
		view.push_input(move)
		await frames(1)
	var let_go := InputEventMouseButton.new()
	let_go.position = to
	let_go.global_position = to
	let_go.button_index = MOUSE_BUTTON_LEFT
	view.push_input(let_go)
	await frames(3)


## Turns a knob by dragging it up (or down, for negative) by so many pixels.
func turn(knob: Control, pixels: float) -> void:
	var at: Vector2 = knob.get_global_rect().get_center() - Vector2(0, 20)
	var grab := InputEventMouseButton.new()
	grab.position = at
	grab.global_position = at
	grab.button_index = MOUSE_BUTTON_LEFT
	grab.pressed = true
	view.push_input(grab)
	await frames(1)
	var move := InputEventMouseMotion.new()
	move.position = at + Vector2(0, -pixels)
	move.global_position = move.position
	move.relative = Vector2(0, -pixels)
	move.button_mask = MOUSE_BUTTON_MASK_LEFT
	view.push_input(move)
	await frames(1)
	var let_go := grab.duplicate()
	let_go.pressed = false
	view.push_input(let_go)
	await frames(2)


## Presses the mouse at one point of the floor plan (in metres) and lets go at another.
func drag(plan, from: Vector2, to: Vector2) -> void:
	var origin: Vector2 = plan.get_global_rect().position
	for step in 6:
		var at: Vector2 = origin + plan.to_screen(from.lerp(to, maxf(step - 1, 0) / 4.0))
		var move := InputEventMouseMotion.new()
		move.position = at
		move.global_position = at
		move.relative = Vector2(2, 1)
		move.button_mask = MOUSE_BUTTON_MASK_LEFT if step > 0 else 0
		view.push_input(move)
		await frames(1)
		if step == 0 or step == 5:
			var button := InputEventMouseButton.new()
			button.position = at
			button.global_position = at
			button.button_index = MOUSE_BUTTON_LEFT
			button.pressed = step == 0
			view.push_input(button)
			await frames(1)
	await frames(2)


## An instrument's level averaged over a while (a held pad note swells and ebbs as its two halves beat).
func average_level(id: int, duration: float) -> float:
	var total := 0.0
	var count := 0
	var until := Time.get_ticks_msec() + int(duration * 1000.0)
	while Time.get_ticks_msec() < until:
		var level: float = main.audio.get_source_level(id)
		total += level * level
		count += 1
		await process_frame
	return sqrt(total / maxi(count, 1))


## What an instrument's fader does to its level, in dB: after it against before it, over the same frames (so a pad's
## swelling and ebbing doesn't come into it, as it would in comparing its level at one time with another).
func fader_gain(id: int, duration: float) -> float:
	var before := 0.0
	var after := 0.0
	var until := Time.get_ticks_msec() + int(duration * 1000.0)
	while Time.get_ticks_msec() < until:
		before += pow(main.audio.get_source_level(id, true), 2.0)
		after += pow(main.audio.get_source_level(id), 2.0)
		await process_frame
	return linear_to_db(sqrt(after / before)) if before > 0.0 else -INF


## What it puts into the room and into the mix, over the same frames: (room, mix).
func room_and_mix(id: int, duration: float) -> Vector2:
	var total := Vector2.ZERO
	var until := Time.get_ticks_msec() + int(duration * 1000.0)
	while Time.get_ticks_msec() < until:
		var room: float = main.audio.get_source_room_level(id)
		var level: float = main.audio.get_source_level(id)
		total += Vector2(room * room, level * level)
		await process_frame
	return Vector2(sqrt(total.x), sqrt(total.y))


## The same, of what it puts into the room.
func average_room_level(id: int, duration: float) -> float:
	var total := 0.0
	var count := 0
	var until := Time.get_ticks_msec() + int(duration * 1000.0)
	while Time.get_ticks_msec() < until:
		var level: float = main.audio.get_source_room_level(id)
		total += level * level
		count += 1
		await process_frame
	return sqrt(total / maxi(count, 1))


func frames(n: int) -> void:
	for i in n:
		await process_frame


func seconds(s: float) -> void:
	await create_timer(s).timeout


func cell(col: int, row: int) -> Vector2:
	var grid = main.sequencer._grid
	var rect: Rect2 = grid.get_global_rect()
	var cw: float = (rect.size.x - grid.LABEL_WIDTH) / 16.0
	return rect.position + Vector2(grid.LABEL_WIDTH + (col + 0.5) * cw, (row + 0.5) * grid.row_height)


func has_note(id: int, step: int, note: int) -> Dictionary:
	for n in main.audio.get_pattern(id):
		if int(n.step) == step and int(n.note) == note:
			return n
	return {}


func _run() -> void:
	await frames(10)
	var audio = main.audio
	var player = main.player
	var seq = main.sequencer
	var drums = main.find_instrument("drums")
	var bass = main.find_instrument("bass")
	var speaker = main.speaker
	var title = main.title

	print("The title screen")
	await seconds(0.6)
	var heard := 0.0
	for inst in main.instruments:
		heard = maxf(heard, audio.get_source_level(inst.source_id))
	check(title.is_open() and title.camera.current and not player.camera.current and not main.hud._root.visible,
		"the game starts on the title screen, looking at the room from its own camera")
	check(heard > 0.001 and audio.get_transport().running, "the room is already playing behind it", "loudest instrument %.3f" % heard)
	check(title.buttons.new.has_focus() and not title.buttons.back.visible and not main.session.has_room() and
		title._status.text.begins_with("Playing through"), "with no room open yet, New room is ready under the keyboard",
		title._status.text.replace("\n", " / "))
	var stood: Vector3 = player.global_position
	for code in [KEY_E, KEY_TAB, KEY_T, KEY_N, KEY_M, KEY_P, KEY_SPACE]:
		await tap(code)
	check(player.playing == null and not seq.is_open() and not main.instrument_menu.is_open() and not main.mixer.is_open() and
		main.sequence_running and player.global_position.is_equal_approx(stood), "the room's own keys do nothing here")
	if main.menu.is_open():  # Tab and Space are the buttons' own keys here: Tab moved to the next button, Space pressed it
		main.menu.close()
	if main.rooms_page.is_open():
		main.rooms_page.close()
	await frames(2)
	await click(title.buttons.audio.get_global_rect().get_center())
	check(main.menu.is_open() and main.menu._tabs.get_tab_title(main.menu._tabs.current_tab) == "Playback Engine"
		and main.menu._resume.text.begins_with("Back") and not main.menu._to_title.visible and not title._ui.visible,
		"Audio setup opens the menu on the Playback Engine page", main.menu._tabs.get_tab_title(main.menu._tabs.current_tab))
	var with_binaural: Dictionary = audio.get_stats()
	check(main.menu._latency_label.text.contains("binaural") and with_binaural.binaural_ms > 0.0
		and is_equal_approx(with_binaural.output_latency_ms, with_binaural.buffer_ms + with_binaural.device_ms + with_binaural.binaural_ms),
		"the output latency it shows counts what binaural rendering adds", main.menu._latency_label.text)
	main.menu._binaural_toggle.button_pressed = false
	await seconds(0.3)
	var plain: Dictionary = audio.get_stats()
	check(not main.menu._latency_label.text.contains("binaural") and is_zero_approx(plain.binaural_ms)
		and is_equal_approx(plain.output_latency_ms, with_binaural.output_latency_ms - with_binaural.binaural_ms),
		"and less with binaural switched off", main.menu._latency_label.text)
	main.menu._binaural_toggle.button_pressed = true
	await seconds(0.3)
	check(main.settings.binaural and main.menu._latency_label.text.contains("binaural"), "switching it back on brings the delay back", main.menu._latency_label.text)
	check(main.menu._disk_label.text.contains("MB read ahead"), "the page says how much recorded audio is read ahead from disk", main.menu._disk_label.text)
	await tap(KEY_ENTER)
	check(title.is_open() and not main.rooms_page.is_open(), "Enter doesn't slip through the menu to the title's buttons")
	await tap(KEY_ESCAPE)
	await frames(3)
	check(not main.menu.is_open() and title.is_open() and title._ui.visible and title.buttons.new.has_focus(), "Esc comes back to the title")
	await click(title.buttons.controls.get_global_rect().get_center())
	check(main.menu.is_open() and main.menu._tabs.get_tab_title(main.menu._tabs.current_tab) == "Controls", "Controls opens the key list")
	var tabs = main.menu._tabs
	check(tabs.is_tab_hidden(main.menu.METRONOME_TAB) and tabs.is_tab_hidden(main.menu.ROOM_TAB) and not tabs.is_tab_hidden(main.menu.ENGINE_TAB) and
		not main.menu._save.visible and not main.menu._room_menu.visible and main.menu._room_title.text == "StudioSim",
		"from the title screen, the menu leaves out the room's pages (Metronome, Room) and its Save and Room buttons: the room behind it isn't to be changed")
	await tap(KEY_ESCAPE)
	await frames(3)
	check(main.menu._tabs.get_tab_count() == 7 and not range(7).any(func(i): return main.menu._tabs.get_tab_title(i) == "Templates") and
		not title.buttons.has("templates"), "templates are neither on the title screen nor in the menu")
	await tap(KEY_ENTER)
	await frames(3)
	var rooms = main.rooms_page
	check(rooms.is_open() and rooms._new_page.visible and rooms._name.text == "Untitled room" and rooms._templates[0].name == "Default room" and
		rooms._templates[1].name == "Empty room" and rooms._carry.values().all(func(box): return box.button_pressed) and
		is_equal_approx(rooms._size.x.value, 14.0) and is_equal_approx(rooms._size.z.value, 10.0) and is_equal_approx(rooms._size.y.value, 4.0),
		"New room asks for a name, a template (the default room to begin with), its size and what to bring over, everything ticked")
	rooms._name.text = "Test room"
	rooms._check_name()
	main.set_master_volume_db(-80.0)  # left at the bottom behind the title, say
	await click(rooms._create.get_global_rect().get_center())
	await seconds(1.0)
	check(is_equal_approx(main.master_volume_db, 0.0), "a room made from the default template starts with the master fader at 0 dB",
		"%.1f dB" % main.master_volume_db)
	drums = main.find_instrument("drums")
	bass = main.find_instrument("bass")
	speaker = main.speaker
	check(not rooms.is_open() and main.session.room_name == "Test room" and FileAccess.file_exists(main.session.path) and
		main.instruments.size() == 6 and audio.get_pattern(drums.source_id).size() > 10, "Create room makes it from the template, saves it, and goes in",
		main.session.path)
	check(main.hud._meter_panel.visible and main.hud._meter.vertical and main.hud._meter_text.text.ends_with(" dB") and main.hud._meter.held_db() > -40.0,
		"the master meter stands upright on screen, reading the music", main.hud._meter_text.text)
	check(main.hud._binaural_chip.text == "BINAURAL" and main.hud._modes_panel.visible and not main.hud._follow_chip.visible,
		"the screen shows that binaural is on (the reverb has a fader now, so no lamp)")
	await tap(KEY_B)
	await tap(KEY_R)  # the edit window's key: in a Jam room it does nothing
	await tap(KEY_N)  # and insertion following playback is for Record rooms too
	await frames(2)
	check(main.hud._binaural_chip.text == "BINAURAL OFF" and not main.settings.binaural and not main.edit_window.is_open() and
		not main.settings.insertion_follows, "B switches binaural off, which it shows; R and N do nothing in a Jam room", main.hud._binaural_chip.text)
	await tap(KEY_B)
	await frames(2)
	check(main.settings.binaural and main.hud._binaural_chip.text == "BINAURAL", "and on again")
	check(not title.is_open() and not title.visible and player.camera.current and main.hud._root.visible, "Enter goes into the room, in the player's view",
		"title open %s, title showing %s, player camera %s, hud %s" % [title.is_open(), title.visible, player.camera.current, main.hud._root.visible])

	print("Walking up to an instrument")
	check(speaker.display_name == "Speaker", "the live input is called the Speaker", speaker.display_name)
	await tap(KEY_P)
	check(not seq.is_open(), "P does nothing when you aren't at an instrument")
	await tap(KEY_TAB)
	check(main.mixer.is_open(), "Tab opens the mix window from anywhere")
	await tap(KEY_TAB)
	check(not main.mixer.is_open(), "and closes it again")
	main._sit_at("drums")
	await frames(5)
	check(player.target == drums and player.can_play_target(), "standing at the drums, they are what you're facing")
	var card: Array = main.hud.hint_lines()
	check(card == ["Drums", "E Play", "P Edit Pattern", "I Enable Input", "M Loop Off", "G Carry", cmd + "L Lock in Place", "V Duplicate", "Backspace Remove (press twice)"],
		"a card lists what each key does, one per line, with removing at the bottom", " / ".join(card))
	var parts := 0
	for node in drums._model.find_children("*", "MeshInstance3D", true, false):
		parts += 1
	check(parts > 30 and drums.source_height == 0.9 and is_equal_approx(drums.global_position.y, 0.9), "the drums are a drum kit standing on the floor",
		"%d parts" % parts)

	print("Playing by hand")
	await tap(KEY_M)
	check(not drums.loop_on and drums._label.text.contains("loop off"), "M switches the drum loop off", drums._label.text)
	await seconds(0.8)
	var quiet: float = audio.get_source_level(drums.source_id)
	await tap(KEY_E)
	check(player.playing == drums and main.hud._piano.visible, "E sits down at the drums and shows the keyboard", main.hud._piano_help.text)
	var stool: Vector3 = drums.to_room(Vector3(0.0, 0.0, 0.66))
	check(player.seated_at == drums and Vector2(player.global_position.x - stool.x, player.global_position.z - stool.z).length() < 0.01 and
		absf(player.ear_position().y - Avatar.ears_at(player.height, 0.56).y) < 0.01 and absf(player.yaw - drums.global_rotation.y) < 0.01,
		"on their stool, facing them: your ears where a seated drummer's are", "ears %.2f m up" % player.ear_position().y)
	check(drums.input_on and drums._input_badge.visible and main.armed_instruments() == [drums],
		"sitting down switches the drums' input on, and a green i shows under their name")
	check(main.hud._piano_keys[KEY_A].piece.text == "Kick" and main.hud._piano_keys[KEY_T].piece.text == "Hat\nclosed" and main.hud._piano_keys[KEY_S].piece.text == "Snare" and
		main.hud._piano_keys[KEY_H].piece.text == "Tom 1" and main.hud._piano_keys[KEY_F].piece.text == "Tom 2",
		"the keys are labelled with the drums they hit", "A %s, S %s, T %s" % [main.hud._piano_keys[KEY_A].piece.text, main.hud._piano_keys[KEY_S].piece.text, main.hud._piano_keys[KEY_T].piece.text])
	key(KEY_A)
	await frames(3)
	var hit: float = audio.get_source_level(drums.source_id)
	key(KEY_A, false)
	check(quiet < 0.0005 and hit > 0.01, "with the loop off the drums are silent until a key is pressed", "before %.4f, on the hit %.3f" % [quiet, hit])
	await tap(KEY_M)
	check(drums.loop_on, "M works while playing too, and brings the loop back")

	print("The pattern editor")
	key(KEY_P)
	await frames(2)
	var p_played: bool = player.held.has(KEY_P) and not seq.is_open()
	key(KEY_P, false)
	await frames(2)
	check(p_played and main.hud._piano_keys[KEY_P].label.text == "P", "seated, P is a key like the others: labelled on the keyboard, and played")
	await tap(KEY_Q)
	await tap(KEY_P)
	check(seq.is_open() and seq.inst == drums and seq._title.text == "Drums pattern" and player.playing == drums,
		"up again, P opens the drums' pattern (and sits you at them)", seq._title.text)
	check(seq._grid.rows.size() == 8 and seq._grid.rows[7].label == "Kick" and seq._grid.rows[0].label == "Crash", "eight rows, kick at the bottom",
		"%d rows" % seq._grid.rows.size())
	check(not seq._note_length_box.visible, "no note-length choice for drums")
	seq._on_bar_pressed(0)
	await frames(2)
	var id: int = drums.source_id
	var before: int = audio.get_pattern(id).size()
	var clap := 39
	check(seq._grid.rows[3].note == clap, "row four is the clap", str(seq._grid.rows[3].note))
	await click(cell(4, 3))
	var added := has_note(id, 4, clap)
	check(not added.is_empty() and audio.get_pattern(id).size() == before + 1 and is_equal_approx(added.velocity, 0.8),
		"clicking an empty square adds a note", seq._status.text)
	await click(cell(4, 3), MOUSE_BUTTON_RIGHT)
	check(is_equal_approx(has_note(id, 4, clap).velocity, 0.5), "right-click makes it softer", seq._status.text)
	await click(cell(4, 3), MOUSE_BUTTON_RIGHT)
	var sometimes := has_note(id, 4, clap)
	check(sometimes.chance < 1.0, "again, and it plays only now and then", seq._status.text)
	await click(cell(4, 3), MOUSE_BUTTON_RIGHT)
	check(is_equal_approx(has_note(id, 4, clap).velocity, 1.0) and has_note(id, 4, clap).chance >= 1.0, "again, and it is back to loud", seq._status.text)
	await click(cell(4, 3))
	check(has_note(id, 4, clap).is_empty() and audio.get_pattern(id).size() == before, "clicking a note removes it", seq._status.text)
	await click(cell(0, 7))
	check(has_note(id, 0, 36).is_empty(), "clicking the kick on beat one removes it", seq._status.text)
	await click(cell(0, 7))
	check(not has_note(id, 0, 36).is_empty(), "and clicking again puts one back")
	var over := InputEventMouseMotion.new()
	over.position = cell(4, 6)
	over.global_position = over.position
	over.relative = Vector2(3, 2)
	view.push_input(over)
	await frames(2)
	check(seq._status.text.begins_with("Snare  ·  bar 1, step 5"), "pointing at a note says what it is", seq._status.text)

	seq._bars[2].pressed.emit()
	await frames(2)
	check(seq.bar == 2, "the bar buttons change the bar shown")
	await click(cell(1, 6))
	check(not has_note(id, 33, 38).is_empty(), "a click in bar three lands in bar three", seq._status.text)
	seq._on_clear_bar()
	var left_in_bar := 0
	for n in audio.get_pattern(id):
		if int(n.step) >= 32 and int(n.step) < 48:
			left_in_bar += 1
	check(left_in_bar == 0 and audio.get_pattern(id).size() > 40, "clearing a bar leaves the other bars alone", "%d notes left" % audio.get_pattern(id).size())
	seq._length.select(0)
	seq._on_length_selected(0)
	await frames(2)
	check(audio.get_pattern_steps(id) == 16 and seq._bars[1].disabled and seq.bar == 0, "a one-bar pattern only has bar one")
	seq._on_reset()
	await frames(2)
	check(audio.get_pattern(id).size() == 86 and audio.get_pattern_steps(id) == 64, "back to the default pattern")

	print("Tempo, click and transport")
	seq._tempo.value = 120
	await frames(2)
	check(is_equal_approx(main.tempo, 120.0) and is_equal_approx(audio.get_transport().bpm, 120.0), "the tempo box sets the tempo", str(audio.get_transport().bpm))
	await tap(KEY_SPACE)
	await frames(3)
	check(not main.sequence_running and int(audio.get_transport().step) == -1 and seq._play.text.contains("Play"), "Space stops the patterns", seq._play.text)
	seq._play.pressed.emit()
	await seconds(0.3)
	check(main.sequence_running and int(audio.get_transport().step) >= 0, "the Play button starts them again", str(audio.get_transport().step))
	seq._click.button_pressed = true
	await frames(2)
	check(main.settings.click and audio.get_transport().click, "the click switch turns the metronome on")
	await tap(KEY_P)
	check(not seq.is_open() and player.playing == null, "P closes the editor, and stands you up again as it sat you down",
		"open %s, at %s" % [seq.is_open(), player.playing.display_name if player.playing else "nothing"])
	await tap(KEY_E)
	check(player.playing == drums, "E, and you are at the drums again")
	await tap(KEY_C)
	check(not main.settings.click, "C switches the click off")
	check(main.hud._beat.text.contains("120 BPM"), "the beat readout shows the tempo", main.hud._beat.text)
	var sat_from: Dictionary = player.standing_spot()
	await tap(KEY_Q)
	check(player.playing == null and not drums.input_on and not drums._input_badge.visible, "Q stands up, and the drums' input goes off again")
	check(player.seated_at == null and player.global_position.distance_to(sat_from.position) < 0.01 and absf(player.ear_position().y - 0.922 * player.height) < 0.01,
		"back where you stood before you sat down")
	await tap(KEY_I)
	check(drums.input_on and drums._input_badge.visible and main.armed_instruments() == [drums], "I switches it on for good")
	main._sit_at("keys")
	await frames(5)
	var keys = main.find_instrument("keys")
	await tap(KEY_E)
	await seconds(0.5)
	key(KEY_A)
	await frames(4)
	var keys_level: float = audio.get_source_level(keys.source_id)
	var drums_level: float = audio.get_source_level(drums.source_id)
	key(KEY_A, false)
	check(keys_level > 0.001 and drums_level > 0.01, "sitting at the Keys, a key plays them and the drums, whose input is still on",
		"keys %.3f, drums %.3f" % [keys_level, drums_level])
	await tap(KEY_Q)
	check(not keys.input_on and drums.input_on, "getting up switches only the Keys' input off")
	main._sit_at("drums")
	await frames(5)
	await tap(KEY_I)
	check(not drums.input_on, "and I switches the drums' off")

	print("A melodic instrument")
	main._sit_at("bass")
	await frames(5)
	await tap(KEY_P)
	check(seq.is_open() and seq.inst == bass and player.playing == bass, "P opens the bass pattern straight from facing it", seq._title.text)
	check(seq._note_length_box.visible and seq._grid.rows.size() >= 33, "a row for each note, and a note-length choice", "%d rows" % seq._grid.rows.size())
	await frames(4)
	seq._on_bar_pressed(0)
	await frames(2)
	# Click a row that is on screen: the one in the middle of the visible list.
	var scroll_rect: Rect2 = seq._scroll.get_global_rect()
	var grid_rect: Rect2 = seq._grid.get_global_rect()
	var row := int((scroll_rect.get_center().y - grid_rect.position.y) / seq._grid.row_height)
	var note: int = seq._grid.rows[row].note
	check(scroll_rect.size.y > 100 and grid_rect.size.y > scroll_rect.size.y, "the note list scrolls", "showing %d of %d px, scrolled to %d" % [scroll_rect.size.y, grid_rect.size.y, seq._scroll.scroll_vertical])
	var taken := not has_note(bass.source_id, 5, note).is_empty()
	seq._note_length_option.select(2)
	seq._on_note_length_selected(2)
	await click(cell(5, row))
	var made := has_note(bass.source_id, 5, note)
	check(not taken and not made.is_empty() and is_equal_approx(made.length, 4.0), "a click adds a quarter note on that pitch", seq._status.text)
	await click(cell(7, row))
	check(has_note(bass.source_id, 5, note).is_empty(), "clicking anywhere along a long note removes it", seq._status.text)
	await tap(KEY_ESCAPE)
	check(not seq.is_open() and player.playing == null and not main.menu.is_open(), "Esc closes the editor, and you are standing again")

	print("Adding and removing instruments")
	var im = main.instrument_menu
	player.place(Vector3(0.0, 0.0, 3.6), 0.0)  # the middle of the room, facing nothing in particular
	await frames(5)
	var count_before: int = main.instruments.size()
	var others: int = audio.get_source_count() - count_before  # (the sources that aren't instruments: the master's inserts')
	await tap(KEY_BACKSPACE)
	check(player.target == null and player.remove_pending == null, "Backspace does nothing when you aren't facing an instrument")
	await tap(KEY_T)
	check(im.is_open() and im._cards.size() == 20 and not im._cards[0].disabled, "N opens the instrument menu, with the amps among the live inputs, and the microphones",
		im._footer.text)
	await click(im._card_for.bass.get_global_rect().get_center())
	var bass2 = player.carried
	check(not im.is_open() and bass2 != null and bass2.display_name == "Bass 2" and bass2.kind == "bass" and main.instruments.size() == count_before + 1,
		"picking Bass puts a second bass in your hands", " / ".join(main.hud.hint_lines()))
	check(audio.get_pattern(bass2.source_id).is_empty() and bass2.loop_on and bass2.color != bass.color, "it has an empty pattern and a paler colour")
	await seconds(0.3)
	var ahead: Vector3 = bass2.global_position - player.global_position
	check(ahead.z < -1.0 and absf(ahead.x) < 0.2, "it floats in front of you", str(ahead))
	await tap(KEY_G)
	await frames(5)
	check(player.carried == null and player.target == bass2 and player.can_play_target(), "G puts it down, and it is what you're facing")
	await seconds(0.3)
	var silent_before: float = audio.get_source_level(bass2.source_id)
	await tap(KEY_E)
	key(KEY_A)
	await frames(4)
	var sounding: float = audio.get_source_level(bass2.source_id)
	key(KEY_A, false)
	check(player.playing == bass2 and silent_before < 0.0005 and sounding > 0.01, "it is silent until you play it", "before %.4f, playing %.3f" % [silent_before, sounding])
	await tap(KEY_Q)
	await tap(KEY_P)
	check(seq.is_open() and seq._title.text == "Bass 2 pattern", "and it has its own pattern to edit", seq._title.text)
	await tap(KEY_BACKSPACE)
	check(main.instruments.has(bass2), "Backspace is ignored while the pattern editor is open")
	await tap(KEY_P)
	await tap(KEY_BACKSPACE)
	await frames(2)
	check(player.remove_pending == bass2 and main.instruments.has(bass2) and main.hud.hint_lines()[0] == "Remove Bass 2?",
		"one Backspace only asks", " / ".join(main.hud.hint_lines()))
	await tap(KEY_BACKSPACE)
	await frames(3)
	check(not main.instruments.has(bass2) and main.instruments.size() == count_before and audio.get_source_count() == count_before + others
		and player.playing == null and not is_instance_valid(bass2), "a second one removes it")

	await tap(KEY_T)
	im._input_option.select(im._input_option.item_count - 1)  # the last hardware input there is
	im._on_input_selected(im._input_option.selected)
	await click(im._card_for.live.get_global_rect().get_center())
	var speaker2 = player.carried
	check(speaker2 != null and speaker2.display_name == "Speaker 2" and not speaker2.playable
		and speaker2.input_channel == im._input_option.item_count - 2, "a second Speaker, set to the input chosen in the menu",
		"input %d of %d" % [speaker2.input_channel + 1, im._input_option.item_count - 1])
	await tap(KEY_G)
	await frames(5)
	check(not speaker2.input_on and not main.live_input, "a new Speaker's input starts off, and the audio input is closed")
	await tap(KEY_I)
	await frames(3)
	check(speaker2.input_on and speaker2._input_badge.visible and main.live_input and audio.get_stats().get("live_input", false),
		"I switches its input on: the audio input opens, and a green i shows under its name")
	await tap(KEY_TAB)
	await frames(5)
	var strip2: Dictionary = main.mixer._strips[main.instruments.find(speaker2)]
	check(main.mixer.is_open() and strip2.source is OptionButton and strip2.input.button_pressed, "its strip in the mix window has an input list, and its input lit",
		strip2.source.get_item_text(strip2.source.selected))
	strip2.source.select(0)
	strip2.source.item_selected.emit(0)
	check(speaker2.input_channel == -1, "choosing All in there sets which input it plays")
	await click(strip2.input.get_global_rect().get_center())
	check(not speaker2.input_on and not main.live_input, "its I button switches the input off, and the audio input closes")
	await tap(KEY_TAB)
	main.menu.open(main.menu.IO_TAB)
	await frames(15)
	check(main.menu._live_rows.get_child_count() == 2, "the I/O page has a row for each Speaker", "%d rows" % main.menu._live_rows.get_child_count())
	main.menu._on_live_clicked(1, speaker2)
	check(speaker2.input_channel == 1 and speaker.input_channel == main.settings.speaker_input, "each Speaker's input is set on its own row")
	var bridge_before: bool = main.desktop_audio or audio.is_desktop_audio_on()
	main.menu._bridge_option.select(1)
	main.menu._bridge_option.item_selected.emit(1)
	await frames(3)
	var offered_desktop: Array = main.menu._live_rows.find_children("*", "Button", true, false).map(func(b): return b.text)
	check(not bridge_before and main.desktop_audio and audio.is_desktop_audio_on() and main.menu._bridge_problem == "" and
		offered_desktop.count("Desktop") == 2 and offered_desktop.has("Desktop L") and offered_desktop.has("Desktop R"),
		"the audio bridge starts off; chosen on the I/O page, desktop audio comes in, and each Speaker's row offers it", str(offered_desktop))
	main.menu._on_live_clicked(main.DESKTOP, speaker2)
	var desktop_names: Array = main.input_choices().map(func(c): return c[1])
	check(speaker2.input_channel == main.DESKTOP and desktop_names.slice(-3) == ["Desktop audio", "Desktop audio, left", "Desktop audio, right"],
		"a Speaker set to play it, and the other input lists offer it too", str(desktop_names))
	main.menu._bridge_option.select(0)
	main.menu._bridge_option.item_selected.emit(0)
	await frames(3)
	check(not main.desktop_audio and not audio.is_desktop_audio_on() and main.input_choices().size() == main.input_channel_count() + 1 and
		main.input_choices(false, main.DESKTOP).size() == main.input_channel_count() + 4,
		"None takes it out again (the Speaker keeps its choice, silent until it is back)")
	await tap(KEY_ESCAPE)
	await tap(KEY_BACKSPACE)
	await tap(KEY_BACKSPACE)
	check(not main.instruments.has(speaker2) and not main.menu.is_open(), "the second Speaker can be removed too")

	var extras := []
	while true:
		var extra = main.add_instrument("bells", Vector3(0.0, 1.6, 0.0))
		if extra == null:
			break
		extras.append(extra)
	await tap(KEY_T)
	check(main.instruments.size() == main.instrument_capacity() and main.instrument_capacity() == audio.get_max_sources() - others and im._cards[0].disabled and im._footer.text.begins_with("The room is full"),
		"a full room says so and offers nothing more", "%d instruments, the last one is %s" % [main.instruments.size(), extras[-1].display_name])
	await tap(KEY_T)
	for extra in extras:
		main.remove_instrument(extra)
	await seconds(0.4)
	var returned = main.add_instrument("pad", Vector3(0.0, 1.6, 0.0))
	check(not im.is_open() and audio.get_source_count() == count_before + others + 1 and returned != null and returned.display_name == "Pad 2",
		"N closes the menu again, and removing instruments makes space")
	main.remove_instrument(returned)

	print("An amp and its loop pedal")
	main.set_tempo(240.0)  # bars of one second, so the pedal doesn't keep the test waiting
	player.place(Vector3(0.0, 0.0, 3.6), 0.0)
	await frames(3)
	await tap(KEY_T)
	await click(im._card_for.guitar_combo.get_global_rect().get_center())
	var amp = player.carried
	check(amp != null and amp.display_name == "Guitar Combo" and amp.is_amp and not amp.playable and amp.pedals.is_empty(),
		"the instrument menu offers a guitar combo, its pedalboard empty")
	await tap(KEY_G)
	await frames(5)
	var bare_card: Array = main.hud.hint_lines()
	await tap(KEY_L)
	await frames(2)
	check(player.target == amp and bare_card.has("P Amp and Pedals") and not bare_card.has("L Record a Loop") and not bare_card.has("E Play") and
		amp.looper.get("state", "") == "none" and amp._led == null, "without a loop pedal its card offers the amp and pedals, and L does nothing",
		" / ".join(bare_card))
	await tap(KEY_P)
	await frames(3)
	var panel = main.amp_panel
	check(panel.is_open() and panel._tiles.is_empty() and panel._empty_page.visible, "its panel says the board is empty")
	await click(panel._add_button.get_global_rect().get_center())
	panel._add_menu.id_pressed.emit(load("res://scripts/catalog.gd").PEDAL_ORDER.find("looper"))
	panel._add_menu.hide()
	await frames(3)
	check(amp.pedals.size() == 1 and amp.pedals[0].kind == "looper" and panel._loop_page.visible and panel._display.text == "EMPTY" and
		panel._add_menu.is_item_disabled(load("res://scripts/catalog.gd").PEDAL_ORDER.find("looper")),
		"+ Pedal puts a loop pedal on the board, and then offers no second one")
	await tap(KEY_P)
	await frames(5)
	var amp_card: Array = main.hud.hint_lines()
	check(not panel.is_open() and amp_card.has("L Record a Loop") and amp_card.has("1 Stamp on a Pedal") and amp._led != null and
		amp._pedal_row.get_child_count() == 1, "now its card offers the loop pedal, and it stands on the floor", " / ".join(amp_card))
	await tap(KEY_L)
	await frames(3)
	# With Sync it waits for the next bar line, unless one fell in the frames just gone.
	var armed: bool = amp.looper.get("state", "") == "waiting" or (amp.looper.get("state", "") == "recording" and amp.looper.get("length", 1.0) < 0.06)
	check(amp.input_on and armed, "L arms the pedal: its input goes on, and with Sync it waits for the bar line", amp.looper.get("state", ""))
	var waited := 0.0
	while amp.looper.get("state", "") == "waiting" and waited < 1.5:
		await seconds(0.02)
		waited += 0.02
	check(amp.looper.get("state", "") == "recording", "on the bar line it starts recording", "after %.2f s" % waited)
	await seconds(0.4)
	await tap(KEY_L)  # under a bar in: it carries on to the end of the bar
	await seconds(1.0)
	check(amp.looper.get("state", "") == "playing" and absf(float(amp.looper.get("length", 0.0)) - 1.0) < 0.02 and amp._loop_label.text.begins_with("▶ LOOP"),
		"L again closes the loop on the next bar line, a whole bar long, and it plays", "%.3f s; %s" % [amp.looper.get("length", 0.0), amp._loop_label.text])
	await tap(KEY_L)
	await frames(3)
	check(amp.looper.get("state", "") == "overdubbing", "L once more overdubs")
	await seconds(0.3)
	await tap(KEY_L)
	await seconds(0.3)
	check(amp.looper.get("state", "") == "playing" and amp.looper.get("can_undo", false) and main.hud.hint_lines().has("U Undo the Last Overdub"),
		"and again goes back to playing, with the overdub ready to undo")
	await tap(KEY_U)
	await frames(3)
	check(amp.looper.get("can_redo", false) and not amp.looper.get("can_undo", false), "U undoes it")
	await tap(KEY_O)
	await frames(3)
	check(amp.looper.get("state", "") == "stopped" and amp._loop_label.text.contains("stopped"), "O stops the loop", amp._loop_label.text)
	await tap(KEY_P)
	await frames(4)
	check(panel.is_open() and panel.inst == amp and panel._display.text == "■ STOPPED" and panel._footswitch.text.begins_with("Play"),
		"P opens the amp's panel: its knobs and the loop pedal", panel._display.text)
	var gain_knob = panel._knobs.gain
	var knob_at: Vector2 = gain_knob.get_global_rect().get_center() - Vector2(0, 20)
	var grab := InputEventMouseButton.new()
	grab.position = knob_at
	grab.global_position = knob_at
	grab.button_index = MOUSE_BUTTON_LEFT
	grab.pressed = true
	view.push_input(grab)
	await frames(1)
	var turn := InputEventMouseMotion.new()
	turn.position = knob_at + Vector2(0, -45)
	turn.global_position = turn.position
	turn.relative = Vector2(0, -45)
	turn.button_mask = MOUSE_BUTTON_MASK_LEFT
	view.push_input(turn)
	await frames(1)
	var let_go := grab.duplicate()
	let_go.pressed = false
	view.push_input(let_go)
	await frames(2)
	check(absf(amp.amp_controls.gain - 8.0) < 0.2, "dragging the Gain knob up turns it up", "%.2f" % amp.amp_controls.gain)
	var combo_top: float = amp.top
	check(panel._head_choice.get_item_text(panel._head_choice.selected) == "Crunch" and panel._cabinet_choice.get_item_text(panel._cabinet_choice.selected) == "1x12 open back",
		"the combo starts with a Crunch head in a 1x12 open-back cabinet")
	panel._cabinet_choice.select(2)
	panel._cabinet_choice.item_selected.emit(2)
	panel._head_choice.select(2)
	panel._head_choice.item_selected.emit(2)
	await frames(3)
	check(amp.amp_cabinet == "4x12" and amp.amp_head == "high_gain" and amp.top > combo_top + 0.2 and amp.footprint.x > 0.7,
		"a High Gain head and a 4x12 can be swapped in, and the amp is drawn with the bigger cabinet", "%.2f m tall" % amp.top)
	var speakers_listed: int = panel._speaker_choice.item_count
	var usual: String = panel._speaker_choice.get_item_text(panel._speaker_choice.selected)
	panel._speaker_choice.select(0)
	panel._speaker_choice.item_selected.emit(0)
	await frames(2)
	var chose: String = amp.amp_speaker
	var kept_settings: Dictionary = main.library.instrument_settings(amp)
	panel._cabinet_choice.select(3)  # a 1x15: its own speaker
	panel._cabinet_choice.item_selected.emit(3)
	await frames(3)
	check(speakers_listed == 4 and usual == "British 60 W" and chose == "british_25" and kept_settings.amp.get("speaker", "") == "british_25" and
		amp.amp_speaker == "bass_15" and panel._speaker_choice.item_count == 1,
		"the 4x12 comes with its usual speakers and offers the four 12s; another can be put in (and is kept with it); a 1x15 takes its 15",
		"%s, then %s" % [usual, amp.amp_speaker])
	panel._cabinet_choice.select(2)
	panel._cabinet_choice.item_selected.emit(2)
	await frames(2)
	panel._head_on.button_pressed = false
	panel._cabinet_on.button_pressed = false
	await frames(3)
	await hover(panel._head_on.get_global_rect().get_center())
	check(not amp.head_on and not amp.cabinet_on and panel._knobs.gain.modulate.a < 0.5 and panel._knobs.master.modulate.a == 1.0 and
		panel._hint.text.begins_with("Bypassed, the head passes"), "either can be bypassed: the head's knobs go dim, the master stays, and the line at the foot says what that means while the mouse is over its switch",
		panel._hint.text)
	await hover(panel._title.get_global_rect().get_center())
	check(panel._hint.text == "", "over the panel's name there is nothing to explain, and the line is empty", panel._hint.text)
	panel._head_on.button_pressed = true
	panel._cabinet_on.button_pressed = true
	panel._cabinet_choice.select(0)
	panel._cabinet_choice.item_selected.emit(0)
	panel._head_choice.select(1)
	panel._head_choice.item_selected.emit(1)
	await frames(2)
	await click(panel._footswitch.get_global_rect().get_center())
	for wait in 10:  # (the audio thread takes it up a block later)
		if amp.looper.get("state", "") == "playing":
			break
		await frames(3)
	check(amp.looper.get("state", "") == "playing", "the pedal's footswitch button plays it again", "%s, footswitch at %s, panel %s" % [amp.looper.get("state", ""), panel._footswitch.get_global_rect(), panel._panel.get_global_rect()])
	await tap(KEY_J)
	await tap(KEY_J)
	await frames(3)
	check(amp.looper.get("state", "") == "empty", "J twice clears the loop, from the panel too")
	await tap(KEY_P)
	check(not panel.is_open(), "P closes the panel")
	await tap(KEY_L)
	await frames(2)
	await tap(KEY_L)  # cancel the wait
	await frames(2)
	await tap(KEY_J)
	await frames(2)
	check(amp.looper.get("state", "") == "empty" and player.clear_pending == null, "a pedal waiting for the bar can be cancelled, and has nothing to clear")

	print("Effect pedals")
	var order: Array = load("res://scripts/catalog.gd").PEDAL_ORDER
	await tap(KEY_P)
	await frames(3)
	await click(panel._remove.get_global_rect().get_center())
	check(panel.is_open() and panel._tiles.is_empty() and panel._empty_page.visible and panel._add_button.visible and amp.looper.state == "none",
		"the loop pedal, empty, comes off the board at a press")
	await click(panel._add_button.get_global_rect().get_center())
	check(panel._add_menu.visible and panel._add_menu.item_count == order.size(), "+ Pedal offers every kind of pedal", "%d kinds" % panel._add_menu.item_count)
	panel._add_menu.id_pressed.emit(order.find("overdrive"))
	panel._add_menu.hide()
	await frames(3)
	check(amp.pedals.size() == 1 and amp.pedals[0].kind == "overdrive" and amp.pedals[0].on and panel.selected == 0 and panel._pedal_page.visible and
		not panel._loop_page.visible and panel._pedal_title.text == "Overdrive" and panel._controls.size() == 3,
		"choosing the overdrive puts one on the board, switched on, with its three knobs showing")
	check(panel._controls[1].node.readout == "2.2 kHz" and panel._controls[2].node.readout == "+0.0 dB",
		"its knobs read in real units: the tone in hertz, the level in decibels", "%s, %s" % [panel._controls[1].node.readout, panel._controls[2].node.readout])
	await turn(panel._controls[0].node, 45.0)
	check(absf(amp.pedals[0].controls[0] - 8.0) < 0.2, "turning Drive up turns it up in the audio core", "%.2f" % amp.pedals[0].controls[0])
	await tap(KEY_1)
	await frames(2)
	check(not amp.pedals[0].on and panel._pedal_switch.text.begins_with("Bypassed") and panel._tiles[0].led.color == panel.LED_OFF,
		"1 stamps on the first pedal: bypassed, its light off", panel._pedal_switch.text)
	await click(panel._pedal_switch.get_global_rect().get_center())
	check(amp.pedals[0].on, "and its footswitch switches it back on")
	await click(panel._add_button.get_global_rect().get_center())
	panel._add_menu.id_pressed.emit(order.find("tuner"))
	panel._add_menu.hide()
	await frames(3)
	check(panel._footer.get_children().all(func(b): return not (b is Button) or not (b.text.contains("Earlier") or b.text.contains("Later"))),
		"there are no buttons for moving pedals along the line")
	await mouse_drag(panel._tiles[1].panel.get_global_rect().get_center(), panel._tiles[0].panel.get_global_rect().position + Vector2(8, 40))
	check(amp.pedals.size() == 2 and amp.pedals[0].kind == "tuner" and amp.pedals[1].kind == "overdrive" and panel.selected == 0 and panel._tuner_box.visible and
		not panel._drop_mark.visible, "a tuner added at the end can be dragged with the mouse to the front of the line", "%s, %s" % [amp.pedals[0].kind, amp.pedals[1].kind])
	panel.drop_pedal({"pedal": true, "inst": amp, "index": 1}, 2, true)  # with Option held
	await frames(3)
	check(amp.pedals.size() == 3 and amp.pedals[2].kind == "overdrive" and absf(amp.pedals[2].controls[0] - amp.pedals[1].controls[0]) < 0.01 and
		amp.pedals[2].on == amp.pedals[1].on and panel.selected == 2, "dropped with Option held, a second overdrive goes in, its knobs set the same")
	# The amp's effects loop, after its PREAMP: a pedal dragged into it goes in it; one dragged back comes out in front.
	await mouse_drag(panel._tiles[2].panel.get_global_rect().get_center(), panel._loop_add.get_global_rect().get_center())
	await frames(3)
	var looped_in: bool = amp.pedals[2].get("in_loop", false) and audio.get_pedal_loop(amp.source_id) == 1 and panel.front_count() == 2 and \
		panel._loop_box.is_ancestor_of(panel._tiles[2].panel)
	panel.drop_pedal({"pedal": true, "inst": amp, "index": 2}, 0, false, false)
	await frames(3)
	var out_again: bool = amp.pedals[0].kind == "overdrive" and not amp.pedals[0].get("in_loop", false) and audio.get_pedal_loop(amp.source_id) == 0
	panel._on_add_pressed(true)
	panel._add_menu.id_pressed.emit(order.find("delay"))
	panel._add_menu.hide()
	await frames(3)
	check(looped_in and out_again and amp.pedals.size() == 4 and amp.pedals[3].kind == "delay" and amp.pedals[3].get("in_loop", false),
		"a pedal dragged past the PREAMP goes in the amp's effects loop, and dragged back comes out in front; the loop's + adds one in it")
	await _check_pedal_gaps(panel, amp, order)
	await _check_amp_input(panel, amp)
	_check_cabinet_speakers()
	var mix_at_first: float = amp.loop_mix
	panel._loop_mix.value_changed.emit(8.0)
	await frames(2)
	check(is_equal_approx(mix_at_first, 0.5) and is_equal_approx(amp.loop_mix, 0.8) and panel._loop_box.is_ancestor_of(panel._loop_mix) and
		panel._loop_mix.readout == "80 %" and is_equal_approx(float(main.library.instrument_settings(amp).amp.loop_mix), 0.8),
		"the loop is a parallel one, its MIX knob in the loop: half and half to begin with, and kept with the amp's settings", panel._loop_mix.readout)
	main.set_amp_loop_mix(amp, 0.5)
	main.remove_pedal(amp, 3)
	panel.selected = 0
	await click(panel._remove.get_global_rect().get_center())
	panel.selected = 0
	await click(panel._board_toggle.get_global_rect().get_center())
	check(not main.settings.pedalboard_open and not panel._board_body.visible and panel._board_summary.text == "2 pedals, 2 on" and panel._knobs.gain.is_visible_in_tree(),
		"the pedalboard folds away under its heading, leaving the amp", panel._board_summary.text)
	await tap(KEY_2)
	check(not amp.pedals[1].on, "and 2 still stamps on the second pedal")
	await tap(KEY_2)
	await click(panel._board_toggle.get_global_rect().get_center())
	check(main.settings.pedalboard_open and panel._board_body.visible, "it unfolds again")
	check(amp.tuner.get("listening", false) and not amp.tuner.get("pitched", true) and panel._tuner_cents.text == "Play a string" and amp._loop_label.text.begins_with("TUNER"),
		"switched on, it listens for a note, on the panel and over the amp", amp._loop_label.text.replace("\n", " / "))
	await click(panel._add_button.get_global_rect().get_center())
	panel._add_menu.id_pressed.emit(order.find("plugin"))
	panel._add_menu.hide()
	await frames(3)
	var browser = main.plugin_browser
	var headings := []
	for heading in browser._tree.get_root().get_children():
		headings.append(heading.get_text(0).get_slice("   ", 0))
	check(amp.pedals.size() == 3 and panel._plugin_box.visible and browser.visible and browser.plugins.size() > 0 and headings.has("Delay") and
		headings.has("Reverb" if on_mac else "Dynamics") and headings.find("Amps & cabinets") <= 0, "a Plug-in pedal opens the plug-in browser, grouped by kind of effect",
		"%d plug-ins: %s" % [browser.plugins.size(), ", ".join(headings)])
	browser._by_maker.button_pressed = true
	await frames(2)
	var makers := []
	for heading in browser._tree.get_root().get_children():
		makers.append(heading.get_text(0).get_slice("   ", 0))
	check(makers.has(plugin_maker) and not makers.has("Delay"), "or by maker", ", ".join(makers))
	browser._search.text = delay_name.to_lower()
	browser._search.text_changed.emit(delay_name.to_lower())
	await frames(2)
	var found: TreeItem = browser._tree.get_root().get_first_child()
	check(browser._tree.get_root().get_child_count() == 1 and found.get_child_count() == 1 and not found.collapsed and
		found.get_first_child().get_text(0) == delay_name, "searching narrows it to what matches")
	browser._search.text_submitted.emit(delay_name.to_lower())
	await frames(3)
	check(not browser.visible and amp.pedals[2].plugin_name == delay_name and panel._plugin_status.text.begins_with(delay_name) and
		panel._tiles[2].label.text == delay_name, "choosing it puts AUDelay on the board, before the amp", panel._plugin_status.text)
	browser._by_type.button_pressed = true
	await click(panel._remove.get_global_rect().get_center())
	check(amp.pedals.size() == 2 and panel.selected == 1, "a pedal can be taken off the board again")
	await tap(KEY_P)
	await frames(4)
	var with_pedals: Array = main.hud.hint_lines()
	check(not panel.is_open() and with_pedals.has("1-2 Stamp on the Pedals") and amp._pedal_row.get_child_count() == 2,
		"in the room the pedals stand in front of the amp, and the card offers 1 and 2 to stamp on them", " / ".join(with_pedals))
	await tap(KEY_2)
	await frames(2)
	check(not amp.pedals[1].on and amp._pedal_leds[1].emission_energy_multiplier == 0.0, "2 switches the overdrive off from the room, and its light goes out")
	main.set_insert(amp, 0, plugin_id(delay_name))  # AUDelay
	main.set_amp_control(amp, "treble", 7.5)
	var amp_count: int = main.instruments.size()
	await tap(KEY_V)
	await frames(3)
	var amp_copy = player.carried
	check(amp_copy != null and amp_copy != amp and amp_copy.kind == amp.kind and main.instruments.size() == amp_count + 1 and
		main.instruments.find(amp_copy) == main.instruments.find(amp) + 1, "V duplicates the amp you face, into your hands", amp_copy.display_name if amp_copy else "nothing")
	var same_pedals: bool = amp_copy.pedals.size() == amp.pedals.size()
	for i in mini(amp_copy.pedals.size(), amp.pedals.size()):
		same_pedals = same_pedals and amp_copy.pedals[i].kind == amp.pedals[i].kind and amp_copy.pedals[i].on == amp.pedals[i].on and \
			amp_copy.pedals[i].controls == amp.pedals[i].controls
	check(same_pedals and amp_copy.amp_head == amp.amp_head and amp_copy.amp_cabinet == amp.amp_cabinet and amp_copy.amp_controls == amp.amp_controls and
		audio.get_inserts(amp_copy.source_id)[0].plugin_name == delay_name and not amp_copy.input_on and amp_copy.input_channel == amp.input_channel,
		"the copy has the same head, cabinet, knobs and pedals, the same plug-in on its insert, and its input off")
	await tap(KEY_G)
	main.remove_instrument(amp_copy)
	main.set_input(amp, false)
	main.remove_instrument(amp)
	main.set_tempo(100.0)

	print("The Speaker and the menu")
	var from: Vector3 = speaker.position + Vector3(0.0, 0.0, 1.8)
	player.place(Vector3(from.x, 0.0, from.z), 0.0)
	await frames(5)
	var speaker_card: Array = main.hud.hint_lines()
	check(player.target == speaker and speaker_card == ["Speaker", "I Enable Input", "P Volume and Input", "M Mute", "G Carry",
		cmd + "L Lock in Place", "V Duplicate", "Backspace Remove (press twice)"], "the Speaker's card offers input, its panel and mute, but not playing", " / ".join(speaker_card))
	await tap(KEY_M)
	check(speaker.room_muted and not speaker.muted, "M mutes it in the room (you're standing in it; its track plays on in the mix)")
	await tap(KEY_E)
	check(player.playing == null and not seq.is_open(), "E does nothing at the Speaker: it isn't played")
	await tap(KEY_M)
	await tap(KEY_P)
	await frames(3)
	var speaker_panel = main.speaker_panel
	check(speaker_panel.is_open() and speaker_panel.inst == speaker and speaker_panel._volume.readout == "+0.0 dB",
		"P opens the Speaker's panel, its volume at 0 dB", speaker_panel._volume.readout)
	await turn(speaker_panel._volume, 75.0)  # 5 knob steps: right to the top
	check(absf(speaker.volume_db - 24.0) < 0.6 and speaker_panel._volume.readout == "+24.0 dB",
		"its volume goes up to +24 dB, as a big PA speaker's would", speaker_panel._volume.readout)
	main.set_speaker_volume(speaker, 0.0)
	await tap(KEY_P)
	check(not speaker_panel.is_open(), "P closes it")
	await tap(KEY_ESCAPE)
	check(main.menu.is_open() and main.menu._tabs.get_tab_title(0) == "Metronome", "Esc opens the menu, Metronome page first", main.menu._tabs.get_tab_title(main.menu._tabs.current_tab))
	main.menu._tempo_slider.value = 100
	main.menu._swing_slider.value = 0
	main.menu._click_slider.value = -6
	await frames(2)
	check(is_equal_approx(audio.get_transport().bpm, 100.0) and is_equal_approx(audio.get_transport().swing, 0.0) and absf(audio.get_transport().click_volume - 0.501) < 0.01,
		"its sliders set tempo, swing and click volume", str(audio.get_transport()))

	print("The mix window")
	var menu = main.menu
	var pad = main.find_instrument("pad")
	await tap(KEY_ESCAPE)  # out of the menu, into the mix window
	await tap(KEY_TAB)
	await frames(4)
	var mix = main.mixer
	check(mix.is_open() and mix._strips.size() == main.instruments.size() and mix._strips[0].inst == drums and mix._strips[0].value.text == "+0.0",
		"Tab opens the mix window: a strip for each instrument, at 0 dB", "%d strips" % mix._strips.size())
	await seconds(0.5)
	check(mix._master.meter.held_db() > -40.0 and mix._master.peak.text.begins_with("-") and mix._status.text == "Limiter idle",
		"the master meter beside the master fader is reading the output, with its peak beneath", "%s (meter %.1f dB, %s)" % [mix._master.peak.text, mix._master.meter.held_db(), mix._status.text])
	var drums_strip: Dictionary = mix._strips[0]
	check(drums.peak_hold > 0.01 and drums_strip.peak.text.begins_with("-") and drums_strip.peak.text != "-inf" and mix._strips[0].meter.held_db() > -40.0,
		"each strip has its own peak readout under the fader", drums_strip.peak.text)
	main.set_pre_fader_meters(false)  # muted, the meter after the fader stays down once its peak is cleared
	main.set_muted(drums, true)
	await seconds(0.3)
	await click(drums_strip.peak.get_global_rect().get_center())
	await frames(2)
	check(drums.peak_hold < 0.00001 and drums_strip.peak.text == "-inf", "clicking the peak readout clears it, as in Pro Tools", drums_strip.peak.text)
	main.set_muted(drums, false)
	main.set_pre_fader_meters(true)
	await hover(drums_strip.mute.get_global_rect().get_center())
	var over_mute: String = mix._hint.text
	await hover(drums_strip.inserts[0].button.get_global_rect().get_center())
	var over_insert: String = mix._hint.text
	await hover(mix._status.get_global_rect().end + Vector2(-4, 0))
	check(over_mute.begins_with("Mute") and over_insert.begins_with("Insert A: click to choose") and mix._hint.text == "",
		"the line at the foot of the window says what the mouse is over (M: Mute), and nothing otherwise", "%s / %s" % [over_mute, over_insert])
	check(drums_strip.inserts.size() == audio.get_max_inserts() and audio.get_max_inserts() == 5 and drums_strip.inserts[0].button.text == "" and
		mix._strips.back().inserts.size() == 5, "every strip has five inserts, empty to begin with")
	await click(drums_strip.inserts[0].button.get_global_rect().get_center())
	var picker = main.plugin_browser
	check(picker.visible and picker._title.text == "Insert A on the Drums", "clicking an empty insert opens the plug-in browser for it", picker._title.text)
	picker._search.text = delay_name.to_lower()
	picker._search.text_changed.emit(delay_name.to_lower())
	picker._search.text_submitted.emit(delay_name.to_lower())
	await frames(3)
	check(not picker.visible and drums.inserts[0].plugin_name == delay_name and drums_strip.inserts[0].button.text == delay_name and
		audio.get_inserts(drums.source_id)[0].plugin_name == delay_name, "choosing a plug-in puts it on the drums' first insert")
	mix._on_insert_clicked(drums, 0, true)  # with Cmd held
	await frames(2)
	check(not drums.inserts[0].on and drums_strip.inserts[0].style.bg_color.b > 0.6, "Cmd-click bypasses it, and it turns blue")
	mix._on_insert_clicked(drums, 0, true)
	var held = mix._insert_drag(Vector2.ZERO, drums, 0)
	check(held != null and mix._insert_can_drop(Vector2.ZERO, held, drums, 2) and not mix._insert_can_drop(Vector2.ZERO, held, drums, 0) and
		mix._insert_drag(Vector2.ZERO, drums, 4) == null, "an insert can be picked up and dropped on another slot, but an empty one can't be picked up")
	await mouse_drag(drums_strip.inserts[0].button.get_global_rect().get_center(), drums_strip.inserts[2].button.get_global_rect().get_center())
	check(drums.inserts[0].plugin_name == "" and drums.inserts[2].plugin_name == delay_name and not drums.inserts[2].editor_open and not picker.visible,
		"dragging it down the strip with the mouse moves it to that slot")
	mix.drop_insert(mix._insert_drag(Vector2.ZERO, drums, 2), bass, 0, false)
	await frames(2)
	check(drums.inserts[2].plugin_name == "" and bass.inserts[0].plugin_name == delay_name and mix._strip_for(bass).inserts[0].button.text == delay_name,
		"dragging it to another strip moves it to that instrument")
	mix.drop_insert(mix._insert_drag(Vector2.ZERO, bass, 0), drums, 0, true)  # with Option held
	await frames(2)
	check(bass.inserts[0].plugin_name == delay_name and drums.inserts[0].plugin_name == delay_name, "with Option held it is copied instead, as in Pro Tools")
	main.clear_insert(bass, 0)
	var right_click := InputEventMouseButton.new()
	right_click.button_index = MOUSE_BUTTON_RIGHT
	right_click.pressed = true
	mix._on_insert_input(right_click, drums, 0)
	await frames(2)
	check(drums.inserts[0].on and mix._insert_menu.visible and mix._insert_menu.get_item_text(mix._insert_menu.get_item_index(3)) == "Remove",
		"right-click offers its window, bypass, another plug-in, and taking it out")
	mix._insert_menu.id_pressed.emit(3)
	mix._insert_menu.hide()
	await frames(2)
	check(drums.inserts[0].plugin_name == "" and drums_strip.inserts[0].button.text == "", "and Remove takes it out")
	var test_gain: Dictionary = {}
	for p in main.available_plugins():
		if p.name == "SR Test Gain":
			test_gain = p
	var vst3_problem: String = main.set_insert(drums, 4, str(test_gain.get("id", "")))
	await frames(2)
	check(test_gain.get("format", "") == "VST3" and vst3_problem == "" and drums.inserts[4].plugin_name == "SR Test Gain" and
		main.automation.value_text(drums, "insert:4:0", 1.0) == "+6.0 dB",
		"a VST3 plug-in goes on an insert as well (the checks' own), its control's values as it writes them", vst3_problem)
	main.clear_insert(drums, 4)
	# Delay compensation: a plug-in that makes the drums 1000 samples late holds the others back as much.
	var lookahead_id := ""
	for p in main.available_plugins():
		if p.name == "SR Test Lookahead":
			lookahead_id = str(p.id)
	main.set_insert(drums, 4, lookahead_id)
	main.refresh_delays()
	await frames(2)
	var bass_strip: Dictionary = mix._strip_for(main.find_instrument("bass"))
	var held_cells := [drums_strip.delay.dly.text, drums_strip.delay.cmp.text, bass_strip.delay.dly.text, bass_strip.delay.cmp.text,
		mix._master.delay.cmp.text]
	main.set_delay_compensation(false)
	await frames(2)
	var off_cells := [bass_strip.delay.cmp.text, mix._master.delay.cmp.text]
	main.set_delay_compensation(true)
	check(held_cells == ["dly 1000", "cmp 0", "dly 0", "cmp 1000", "tot 1000"] and off_cells == ["cmp off", ""] and
		is_equal_approx(float(audio.get_stats().compensation_ms), 1000.0 / float(audio.get_stats().sample_rate) * 1000.0),
		"delay compensation, at the foot of each strip as Pro Tools shows it: the drums' plug-in delays them 1000 samples (dly), the bass is held back to meet them (cmp), the master says the total; off, nothing is held back",
		" / ".join(held_cells))
	main.clear_insert(drums, 4)
	main.refresh_delays()
	var pad_strip: Dictionary = mix._strips[main.instruments.find(pad)]
	pad.set_loop(false)
	await seconds(1.5)
	audio.note_on(pad.source_id, 57, 0.8)  # one held note to measure
	await seconds(1.5)
	var full: float = await fader_gain(pad.source_id, 1.5)
	# Drag the pad's fader cap down by as far as 12 dB is on its scale.
	var fader = pad_strip.fader
	var travel: float = fader._travel_pixels()
	var cap: Vector2 = fader.get_global_rect().position + Vector2(fader.SCALE_WIDTH + fader.CAP.x / 2 + 2, (1.0 - fader.position_of(0.0)) * travel + fader.CAP.y / 2)
	var drop: float = (fader.position_of(0.0) - fader.position_of(-12.0)) * travel
	var press := InputEventMouseButton.new()
	press.position = cap
	press.global_position = cap
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	view.push_input(press)
	await frames(1)
	for step in 4:
		var move := InputEventMouseMotion.new()
		move.position = cap + Vector2(0, drop * (step + 1) / 4.0)
		move.global_position = move.position
		move.relative = Vector2(0, drop / 4.0)
		move.button_mask = MOUSE_BUTTON_MASK_LEFT
		view.push_input(move)
		await frames(1)
	var lift := press.duplicate()
	lift.pressed = false
	view.push_input(lift)
	await seconds(0.4)
	var lowered: float = await fader_gain(pad.source_id, 1.5) - full
	check(absf(pad.level_db + 12.0) < 0.6 and absf(lowered - pad.level_db) < 0.3 and pad_strip.value.text.begins_with("-1"),
		"dragging the pad's fader down 12 dB makes it 12 dB quieter", "fader at %s, %.1f dB quieter" % [pad_strip.value.text, -lowered])
	var twice := press.duplicate()
	twice.double_click = true
	view.push_input(twice)
	await frames(2)
	view.push_input(lift)
	await seconds(0.4)
	var restored: float = await fader_gain(pad.source_id, 1.5) - full
	check(is_equal_approx(pad.level_db, 0.0) and absf(restored) < 0.3, "double-clicking the fader puts it back to 0 dB",
		"%+.1f dB" % restored)
	await click(pad_strip.solo.get_global_rect().get_center())
	await seconds(0.5)
	var soloed_drums: float = await average_level(drums.source_id, 0.5)
	var soloed_pad: float = await average_level(pad.source_id, 0.5)
	check(pad.soloed and soloed_drums < 0.0005 and soloed_pad > 0.005, "soloing the pad silences everything else",
		"drums %.4f, pad %.4f" % [soloed_drums, soloed_pad])
	await click(pad_strip.solo.get_global_rect().get_center())
	await click(mix._strips[0].mute.get_global_rect().get_center())
	await seconds(0.5)
	check(not pad.soloed and drums.muted and not drums._label.text.contains("muted") and await average_level(drums.source_id, 0.5) < 0.0005,
		"M on the drums' strip mutes their track in the mix (in the room they play on: their label doesn't say muted)", drums._label.text)
	await click(mix._strips[0].mute.get_global_rect().get_center())
	audio.note_off(pad.source_id, 57)
	pad.set_loop(true)

	main.set_monitor("mix")  # (the main outputs play the mix, where the faders are)
	for inst in main.instruments:  # every instrument far too loud
		mix._on_fader_changed(12.0, inst)
	await seconds(1.5)
	check(main.meter_reduction_db > 1.0 and not main.meter_clipped and mix._status.text.begins_with("Limiting"),
		"turned up too far, the limiter holds the output and the window says by how much", mix._status.text)
	var limiting: float = main.meter_reduction_db
	mix._on_master_changed(-10.0)
	var still_limiting := 0.0
	for wait in 12:  # the most it holds back over a few bars, whatever the groove is doing just then
		await seconds(0.25)
		if wait >= 6:
			still_limiting = maxf(still_limiting, main.meter_reduction_db)
	check(limiting > 1.0 and still_limiting < limiting - 3.0,
		"the limiter comes after the master fader: bringing the master down 10 dB eases it", "%.1f dB, then %.1f dB" % [limiting, still_limiting])
	mix._on_master_changed(6.0)
	check(is_equal_approx(main.master_volume_db, 0.0) and mix._master.fader.top_db == 0.0, "the master fader goes no higher than 0 dB",
		"%.1f dB" % main.master_volume_db)
	mix._on_master_changed(0.0)
	await click(mix._master.limiter.get_global_rect().get_center())
	for wait in 16:  # however quiet the groove is just then, it clips within a bar or two
		await seconds(0.25)
		if main.meter_clipped and wait >= 5:
			break
	check(not main.settings.limiter and main.meter_clipped and mix._status.text.contains("Clipping"),
		"with the LIMIT button off, the same mix is reported as clipping", mix._status.text)
	for inst in main.instruments:
		mix._on_fader_changed(0.0, inst)
	await click(mix._master.limiter.get_global_rect().get_center())
	await seconds(2.5)
	check(main.settings.limiter and not main.meter_clipped and main.meter_reduction_db < 0.1 and mix._status.text.ends_with("Limiter idle"),
		"back at 0 dB with the limiter on, nothing is being held back", mix._status.text)
	await _check_peaks_cleared(mix, drums, pad)
	main.set_monitor("room")

	# The room and the mix apart: each instrument's level in the room at the foot of its strip, its pan in the mix,
	# and the two masters at the right, HEAR on the one the main outputs play.
	var foot: Dictionary = mix._strip_for(drums).room
	var room_before: Vector2 = await room_and_mix(drums.source_id, 0.8)  # (the room's level against the mix's, the groove's ups and downs alike in both)
	foot.level.value_changed.emit(-12.0)
	await seconds(0.3)
	var room_down: Vector2 = await room_and_mix(drums.source_id, 0.8)
	var room_change: float = linear_to_db((room_down.x / maxf(room_down.y, 1e-9)) / maxf(room_before.x / maxf(room_before.y, 1e-9), 1e-9))
	foot.level.value_changed.emit(0.0)
	await frames(2)
	check(foot.level.value == 0.0 and absf(room_change + 12.0) < 1.5 and room_down.y > 0.001 and is_equal_approx(drums.level_db, 0.0),
		"an instrument's level in the room, at the foot of its strip: 12 dB down there, its fader in the mix as it was", "%.1f dB in the room" % room_change)
	await click(foot.mute.get_global_rect().get_center())
	await seconds(0.4)
	var room_muted_level: float = await average_room_level(drums.source_id, 0.4)
	var mix_muted_level: float = await average_level(drums.source_id, 0.4)
	check(drums.room_muted and not drums.muted and room_muted_level < 0.0001 and mix_muted_level > 0.001 and drums._label.text.contains("muted"),
		"its M there mutes it in the room (its label says so), its direct output playing on in the mix", "%.5f, %.4f" % [room_muted_level, mix_muted_level])
	await click(foot.mute.get_global_rect().get_center())
	var drums_pan: Control = mix._strip_for(drums).pan
	drums_pan.value_changed.emit(-0.5)
	await frames(2)
	check(is_equal_approx(drums.pan, -0.5) and drums_pan.value == -0.5 and main.mixer.PanControl.readout(-0.5) == "<50" and
		main.automation.params_for(drums).has("pan"),
		"every instrument has a pan pot in the mix (as Pro Tools reads it, <50), and its pan can be automated", main.mixer.PanControl.readout(drums.pan))
	drums_pan.value_changed.emit(0.0)
	await click(mix._master.hear.get_global_rect().get_center())
	await frames(2)
	var heard_mix: bool = main.settings.monitor == "mix" and mix._master.hear.button_pressed and not mix._room.hear.button_pressed
	mix.close()  # (the screen's own label is under the window while it's open)
	await frames(2)
	var mix_chip: String = main.hud._monitor_chip.text
	mix.open()
	await tap(KEY_H)
	mix.close()
	await frames(2)
	var room_chip: String = main.hud._monitor_chip.text
	mix.open()
	await frames(2)
	check(heard_mix and main.settings.monitor == "room" and mix._room.hear.button_pressed and mix_chip == "HEADPHONE MIX" and room_chip == "ROOM",
		"HEAR on the mix's master has the main outputs play the mix (the screen says HEADPHONE MIX), and H goes back to the room (ROOM)",
		"%s, %s" % [mix_chip, room_chip])
	await click(mix._master.inserts[0].button.get_global_rect().get_center())
	check(picker.visible and picker._title.text == "Insert A on the Mix Master", "the mix's master has inserts too", picker._title.text)
	picker._search.text = delay_name.to_lower()
	picker._search.text_changed.emit(delay_name.to_lower())
	picker._search.text_submitted.emit(delay_name.to_lower())
	await frames(3)
	check(main.master_track.inserts[0].plugin_name == delay_name and mix._master.inserts[0].button.text == delay_name and
		main.automation.plugin_params(main.master_track).size() == 1, "a plug-in on it plays on the whole mix, its controls automatable", mix._master.inserts[0].button.text)
	main.clear_insert(main.master_track, 0)
	# The room's master is a master as the mix's is: inserts, its own outputs, its own limiter; both crimson to begin with,
	# and renamed and coloured as a track is.
	await click(mix._room.inserts[0].button.get_global_rect().get_center())
	var room_insert_title: String = picker._title.text
	picker._search.text = delay_name.to_lower()
	picker._search.text_changed.emit(delay_name.to_lower())
	picker._search.text_submitted.emit(delay_name.to_lower())
	await frames(3)
	var room_insert: String = main.room_master_track.inserts[0].plugin_name
	main.clear_insert(main.room_master_track, 0)
	main.set_master_output("room", 2)
	var room_out: int = main.master_output("room")
	main.set_master_output("room", -1)
	await click(mix._room.limiter.get_global_rect().get_center())
	var room_limit_off: bool = not main.settings.room_limiter and main.settings.limiter
	await click(mix._room.limiter.get_global_rect().get_center())
	check(room_insert_title == "Insert A on the Room Master" and room_insert == delay_name and room_out == 2 and room_limit_off and main.settings.room_limiter,
		"the room's master has inserts, outputs of its own and a limiter of its own, as the mix's has", room_insert_title)
	var crimson: Color = main.master_track.CRIMSON
	var both_crimson: bool = main.master_track.color == crimson and main.room_master_track.color == crimson and mix._room.plate.get_meta("color") == crimson
	main.set_track_color(main.room_master_track, main.TRACK_COLORS[8][1])
	main.rename_track(main.room_master_track, "Live Room")
	await frames(2)
	check(both_crimson and mix._room.plate.text == "Live Room" and mix._room.plate.get_meta("color") == main.TRACK_COLORS[8][1] and
		main.edit_window.view.tracks().has(main.room_master_track) and main.edit_window.view.tracks().back() == main.master_track,
		"both masters are crimson to begin with, and can be renamed and coloured; both have rows at the foot of the edit window", mix._room.plate.text)
	main.set_track_color(main.room_master_track, crimson)
	main.rename_track(main.room_master_track, "Room Master")
	# The meters read before the fader unless a fader's right-click menu says after: the pad turned down 20 dB still reads
	# as loud before its fader.
	mix._on_fader_changed(-20.0, pad)
	await seconds(0.3)
	main.clear_peak(pad)
	await seconds(1.0)
	var before_fader: float = pad.peak_hold
	await click(mix._strip_for(pad).fader.get_global_rect().get_center(), MOUSE_BUTTON_RIGHT)
	check(mix._meter_menu.visible and mix._meter_menu.is_item_checked(0) and not mix._meter_menu.is_item_checked(1) and absf(pad.level_db + 20.0) < 0.01,
		"right-clicking a fader offers pre- or post-fader metering, pre-fader ticked, and leaves the fader where it is")
	mix._meter_menu.id_pressed.emit(1)
	mix._meter_menu.hide()
	await seconds(1.0)
	var after_fader: float = pad.peak_hold
	check(main.settings.pre_fader_meters == false and before_fader > after_fader * 5.0, "the meters read before the fader to begin with, and after it once that is chosen",
		"%.1f dB before the fader, %.1f dB after" % [linear_to_db(before_fader), linear_to_db(after_fader)])
	await click(mix._master.meter.get_global_rect().get_center(), MOUSE_BUTTON_RIGHT)
	check(mix._meter_menu.visible and mix._meter_menu.is_item_checked(1), "a meter's right-click offers the same, post-fader now ticked")
	mix._meter_menu.id_pressed.emit(0)
	mix._meter_menu.hide()
	check(main.settings.pre_fader_meters, "and pre-fader can be chosen again there")
	mix._on_fader_changed(0.0, pad)
	# Walking about with the mix window open.
	var standing: Vector3 = player.global_position
	var w := InputEventKey.new()  # movement reads the keyboard's state, so tell Input itself
	w.physical_keycode = KEY_W
	w.pressed = true
	Input.parse_input_event(w)
	await seconds(0.4)
	w = w.duplicate()
	w.pressed = false
	Input.parse_input_event(w)
	await frames(2)
	check(mix.is_open() and player.global_position.distance_to(standing) > 0.3, "you can walk about with the mix window open",
		"%.2f m" % player.global_position.distance_to(standing))
	player.place(standing, player.yaw)
	# A click anywhere on a strip that isn't one of its controls chooses its track, as its name does; a double-click on
	# its name opens the instrument's own window, and the mix window comes back when it closes.
	main.chosen_tracks = []
	await click(mix._strip_for(drums).small.get_global_rect().get_center())
	var chosen_by_frame: bool = main.chosen_tracks == [drums] and mix.is_open() and not seq.is_open()
	var next_strip: Dictionary = mix._strips[main.instruments.find(drums) + 1]
	var shift_frame := InputEventMouseButton.new()
	shift_frame.button_index = MOUSE_BUTTON_LEFT
	shift_frame.position = next_strip.small.get_global_rect().get_center()
	shift_frame.global_position = shift_frame.position
	shift_frame.shift_pressed = true
	shift_frame.pressed = true
	view.push_input(shift_frame)
	shift_frame = shift_frame.duplicate()
	shift_frame.pressed = false
	view.push_input(shift_frame)
	await frames(2)
	var chosen_more: bool = main.chosen_tracks.size() == 2 and main.chosen_tracks.has(next_strip.inst)
	await click(mix._strip_for(drums).plate.get_global_rect().get_center())
	check(chosen_by_frame and chosen_more and main.chosen_tracks == [drums] and mix.is_open() and not seq.is_open(),
		"clicking anywhere on a strip but its controls chooses its track (Shift-click for more), as its name does, without opening it")
	var name_twice := InputEventMouseButton.new()
	name_twice.button_index = MOUSE_BUTTON_LEFT
	name_twice.position = mix._strip_for(drums).plate.get_global_rect().get_center()
	name_twice.global_position = name_twice.position
	name_twice.double_click = true
	name_twice.pressed = true
	view.push_input(name_twice)
	name_twice = name_twice.duplicate()
	name_twice.pressed = false
	view.push_input(name_twice)
	await frames(3)
	check(seq.is_open() and seq.inst == drums and not mix.is_open(), "double-clicking a strip's name opens the instrument's window: the drums' pattern")
	main.chosen_tracks = []
	await tap(KEY_ESCAPE)
	await frames(3)
	check(not seq.is_open() and mix.is_open(), "and closing it comes back to the mix window")
	await click(mix._strip_for(drums).plate.get_global_rect().get_center(), MOUSE_BUTTON_RIGHT)
	check(mix._name_menu.visible and mix._name_menu.get_item_index(2) >= 0, "a strip's name offers to duplicate the instrument")
	mix._name_menu.id_pressed.emit(2)
	mix._name_menu.hide()
	await frames(3)
	var drums_copy = main.instruments[main.instruments.find(drums) + 1]
	var plugin_names := func(of) -> Array: return audio.get_inserts(of.source_id).map(func(insert): return insert.plugin_name)
	check(drums_copy.kind == "drums" and drums_copy.display_name == "Drums 2" and mix._strips[main.instruments.find(drums) + 1].inst == drums_copy and
		audio.get_pattern(drums_copy.source_id) == audio.get_pattern(drums.source_id) and plugin_names.call(drums_copy) == plugin_names.call(drums) and
		drums_copy.global_position.distance_to(drums.global_position) > 0.9, "Duplicate puts a second drum kit beside the first, its strip next to theirs, with the same pattern and inserts",
		drums_copy.display_name)
	main.remove_instrument(drums_copy)
	var spare = main.add_instrument("bells", Vector3(2.0, 0.0, 2.0))
	await frames(3)
	await click(mix._strip_for(spare).plate.get_global_rect().get_center(), MOUSE_BUTTON_RIGHT)
	check(mix._name_menu.visible and mix._name_menu.get_item_text(mix._name_menu.get_item_index(1)).begins_with("Remove the Bells 2"),
		"right-clicking a strip's name offers to remove the instrument", mix._name_menu.get_item_text(mix._name_menu.get_item_index(1)))
	mix._name_menu.id_pressed.emit(1)
	mix._name_menu.hide()
	await frames(2)
	check(mix._confirm.visible and main.instruments.has(spare), "which asks first")
	mix._confirm.get_ok_button().pressed.emit()
	await frames(3)
	check(not main.instruments.has(spare) and mix._strip_for(spare).is_empty(), "and then takes it out of the room and the mix window")
	await tap(KEY_TAB)
	check(not mix.is_open(), "Tab closes the mix window")

	print("The keyboard, and changing keys")
	var bass_synth = main.find_instrument("bass")
	player.stop_playing()
	player.place(Vector3(0.0, 0.0, 3.6), PI)  # facing away from everything
	await frames(3)
	await tap(KEY_K)
	await frames(2)
	check(player.typing and main.hud._piano.visible and main.hud._piano_title.text.begins_with("Keyboard: no instrument's input is on"),
		"K opens the keyboard, which says when no instrument's input is on", main.hud._piano_title.text)
	main.set_input(bass_synth, true)
	await frames(2)
	key(KEY_A)
	await frames(2)
	check(main.hud._piano_title.text == "Keyboard  →  Bass" and player.held.has(KEY_A) and player.held[KEY_A][1] == [bass_synth.source_id],
		"with the bass's input on, the keyboard plays it from across the room", main.hud._piano_title.text)
	key(KEY_A, false)
	var here: Vector3 = player.global_position
	for keycode in [KEY_W, KEY_UP]:
		var walk_key := InputEventKey.new()
		walk_key.physical_keycode = keycode
		walk_key.pressed = true
		Input.parse_input_event(walk_key)
		await seconds(0.3)
		var walk_up := walk_key.duplicate()
		walk_up.pressed = false
		Input.parse_input_event(walk_up)
		await frames(2)
		if keycode == KEY_W:
			check(player.global_position.distance_to(here) < 0.05, "W is a note while the keyboard is open, so it doesn't walk")
	check(player.global_position.distance_to(here) > 0.3, "but the arrow keys still walk", "%.2f m" % player.global_position.distance_to(here))
	await tap(KEY_Q)
	check(not player.typing and not main.hud._piano.visible, "Q closes the keyboard")
	main.set_input(bass_synth, false)
	main.menu.open(main.menu.CONTROLS_TAB)
	await frames(3)
	main.menu._tabs.get_child(main.menu.CONTROLS_TAB).ensure_control_visible(main.menu._key_buttons.mixer)  # scrolled to it
	await frames(3)
	await click(main.menu._key_buttons.mixer.get_global_rect().get_center())
	check(main.menu._key_buttons.mixer.text == "press a key…", "on the Controls page, clicking a key waits for a new one")
	await tap(KEY_C)
	check(main.bindings.key("mixer") == KEY_C and main.bindings.key("click") == KEY_TAB and main.menu._key_buttons.mixer.text == "C" and
		main.menu._keys_note.text.contains("Metronome click"), "pressing C gives it to the mix window, and the click takes Tab", main.menu._keys_note.text)
	await tap(KEY_ESCAPE)
	await frames(2)
	await tap(KEY_C)
	await frames(2)
	check(mix.is_open() and main.bindings.label("mixer") == "C", "C now opens the mix window")
	await tap(KEY_C)
	main.reset_bindings()
	check(main.bindings.key("mixer") == KEY_TAB and main.bindings.key("click") == KEY_C, "and the keys can all be put back")
	main.menu.open(main.menu.CONTROLS_TAB)
	await frames(2)
	main.menu._tabs.get_child(main.menu.CONTROLS_TAB).ensure_control_visible(main.menu._key_buttons.redo)
	await frames(3)
	check(main.menu._key_buttons.redo.text == cmd + "X" and main.menu._key_buttons.undo.text == cmd + "Z", "the Controls page lists the Cmd shortcuts too: redo is Cmd-X",
		main.menu._key_buttons.redo.text)
	await click(main.menu._key_buttons.redo.get_global_rect().get_center())
	key(KEY_META)  # Cmd on its way to the key is passed over
	await frames(2)
	await tap(KEY_Y)
	key(KEY_META, false)
	check(main.bindings.command_for(KEY_Y) == "redo" and main.bindings.label("redo") == cmd + "Y" and main.bindings.command_for(KEY_X) == "" and
		main.bindings.key("redo") == KEY_Y, "and a shortcut takes its new key there (Cmd held or not)", main.menu._keys_note.text)
	main.set_binding("undo", KEY_Y)
	check(main.bindings.label("undo") == cmd + "Y" and main.bindings.label("redo") == cmd + "Z" and main.bindings.action_for(KEY_Y) != "undo",
		"two shortcuts swap keys as the plain keys do, apart from them")
	main.reset_bindings()
	check(main.bindings.label("redo") == cmd + "X" and main.bindings.label("undo") == cmd + "Z", "and they are put back with the rest")
	await tap(KEY_ESCAPE)
	await frames(2)

	menu.open(menu.SETTINGS_TAB)
	await frames(3)
	check(is_equal_approx(main.settings.distance_falloff_db, 6.0) and menu._falloff_value.text == "6.0 dB per doubling",
		"sound falls 6 dB per doubling of distance: the inverse square law, set in Settings", menu._falloff_value.text)
	menu._falloff_slider.value = 3.0
	await frames(3)
	check(is_equal_approx(main.settings.distance_falloff_db, 3.0), "and it can be made gentler there", menu._falloff_value.text)
	menu._falloff_slider.value = 6.0
	menu._fullscreen_toggle.button_pressed = true
	await frames(2)
	check(main.settings.fullscreen and menu._fullscreen_toggle.text.begins_with("On"), "Settings has a full-screen switch that is remembered for next time")
	menu._fullscreen_toggle.button_pressed = false
	menu._tabs.current_tab = menu.SETTINGS_TAB
	await frames(3)
	menu._light_slider.value = 200.0
	menu._meter_toggle.button_pressed = false
	await frames(3)
	check(is_equal_approx(main.room.brightness, 2.0) and is_equal_approx(main._environment.ambient_light_energy, 0.7) and not main.settings.show_meter,
		"Settings has the room lighting and the on-screen meter switch")
	menu._light_slider.value = 100.0
	menu._meter_toggle.button_pressed = true

	print("The room")
	var room = main.room
	player.place(Vector3(0.5, 0.0, -2.0), 0.0)  # the bass is on the other side of the wall from here
	await frames(4)
	check(audio.is_source_blocked(bass.source_id) and not audio.is_source_blocked(drums.source_id), "from behind the wall, the bass is hidden and the drums are not")
	var wall_meshes: Array = main.room._wall_nodes.find_children("*", "MeshInstance3D", true, false)
	var wall_mesh: MeshInstance3D = wall_meshes[0] if not wall_meshes.is_empty() else null
	var shadow_bit: int = 1 << (main.room.SHADOW_LAYER - 1)
	check(bass._light.shadow_enabled and bass._light.shadow_caster_mask == shadow_bit and wall_mesh != null and wall_mesh.layers & shadow_bit != 0 and
		wall_mesh.layers & 1 != 0, "and its light: the wall stops it, as it does its sound (the walls alone cast the instruments' lights' shadows)")
	check(is_zero_approx(bass._light.position.x) and is_zero_approx(bass._light.position.z) and bass._light.position.y > 0.0 and
		bass._light.light_specular < 0.2, "an instrument's glow comes from it (just over it), a pool round it rather than a glint that follows the eye",
		str(bass._light.position))
	menu._tabs.current_tab = menu.ROOM_TAB
	await frames(4)
	var plan = menu._plan
	check(menu._tabs.get_tab_title(menu.ROOM_TAB) == "Room" and plan.is_visible_in_tree() and plan.size.x > 250 and plan.size.y > 200 and
		not menu._tabs.is_tab_hidden(menu.METRONOME_TAB) and menu._save.visible,
		"the Room page shows the floor plan (in the room, the room's pages and its Save are there)", "%d x %d pixels" % [plan.size.x, plan.size.y])
	var rang: float = audio.get_room_decay()
	menu._size_sliders.x.value = 24.0
	menu._size_sliders.z.value = 16.0
	menu._size_sliders.y.value = 6.0
	await frames(3)
	check(room.size.is_equal_approx(Vector3(24, 6, 16)) and audio.get_room_decay() > rang * 1.3 and menu._decay_label.text.contains("%.1f" % audio.get_room_decay()),
		"the sliders resize the room, and a bigger room rings longer", "%.2f s, then %.2f s" % [rang, audio.get_room_decay()])
	await seconds(1.2)
	check(audio.is_room_settled(), "the reverb has changed over within about a second")
	var as_built: float = audio.get_room_decay()
	var floors: Array = menu._surface_choices.floor.get_meta("materials")
	menu._surface_choices.floor.item_selected.emit(floors.find("carpet"))
	for wall_side in ["north", "south", "east", "west"]:
		var choices: Array = menu._surface_choices[wall_side].get_meta("materials")
		menu._surface_choices[wall_side].item_selected.emit(choices.find("curtain"))
	await frames(2)
	var hung: PackedFloat32Array = audio.get_room_decay_bands()
	check(room.surfaces.floor == "carpet" and room.surfaces.east == "curtain" and menu._surface_choices.floor.tooltip_text.begins_with("Thick carpet") and
		main.library.room_data().room.surfaces.west == "curtain" and audio.get_room_decay() < as_built - 0.2 and hung[0] > hung[1] * 1.5,
		"the floor can be carpeted and the walls hung with curtains (its menus say what each does): the room rings shorter, its highs gone first, and it is kept with the room",
		"%.2f s, then %.2f s: %.2f s in the lows" % [as_built, audio.get_room_decay(), hung[0]])
	var north_choices: Array = menu._surface_choices.north.get_meta("materials")
	menu._surface_choices.north.item_selected.emit(north_choices.find("diffuser"))
	await frames(2)
	check(room.surfaces.north == "diffuser" and menu._surface_choices.ceiling.get_meta("materials").has("diffuser") and
		not menu._surface_choices.floor.get_meta("materials").has("diffuser") and main.library.room_data().room.surfaces.north == "diffuser" and
		menu._surface_choices.north.tooltip_text.begins_with("Wooden panels"),
		"a wall (or the ceiling) can be lined with diffuser panels, which scatter what they send back; kept with the room", menu._surface_choices.north.tooltip_text)
	for surface in room.SURFACES:
		room.set_surface(surface, room.DEFAULT_SURFACES[surface])

	var had: int = room.walls.size()
	await drag(plan, Vector2(2.1, 3.05), Vector2(6.05, 2.9))
	var drawn: Dictionary = room.walls[-1]
	check(room.walls.size() == had + 1 and drawn.a.is_equal_approx(Vector2(2, 3)) and drawn.b.is_equal_approx(Vector2(6, 3)) and plan.selected == had,
		"dragging on the floor draws a wall, snapped to the grid", "%s to %s" % [drawn.a, drawn.b])
	check(menu._wall_title.text == "Wall %d  ·  4.30 m long" % (had + 1), "the page says which wall is selected and how long it is", menu._wall_title.text)
	await drag(plan, Vector2(4, 3), Vector2(4, 5))
	check(room.walls[had].a.is_equal_approx(Vector2(2, 5)) and room.walls[had].b.is_equal_approx(Vector2(6, 5)), "dragging a wall moves it",
		"%s to %s" % [room.walls[had].a, room.walls[had].b])
	await drag(plan, Vector2(6, 5), Vector2(6, 1))
	check(room.walls[had].a.is_equal_approx(Vector2(2, 5)) and room.walls[had].b.is_equal_approx(Vector2(6, 1)), "dragging its end turns and stretches it",
		"%s to %s" % [room.walls[had].a, room.walls[had].b])
	await drag(plan, Vector2(2, 5), Vector2(5.9, 1.1))
	check(room.walls[had].a.distance_to(room.walls[had].b) >= 0.5, "an end can't be dragged onto the other", "%s to %s" % [room.walls[had].a, room.walls[had].b])
	await click(plan.get_global_rect().position + plan.to_screen(Vector2(-2.5, -1.9)))
	check(plan.selected == 0 and menu._wall_note.text.contains("over the top"), "clicking another wall selects it", menu._wall_note.text)
	menu._wall_height.value = 6.0
	await frames(2)
	check(is_equal_approx(room.walls[0].height, 6.0) and menu._wall_note.text.contains("reaches the ceiling"), "its height slider raises it to the ceiling", menu._wall_note.text)
	var wall_choices: Array = menu._wall_material.get_meta("materials")
	menu._wall_material.item_selected.emit(wall_choices.find("glass"))
	await frames(2)
	check(room.walls[0].material == "glass" and main.library.room_data().room.walls[0][5] == "glass" and not menu._wall_material.disabled and
		menu._wall_material.tooltip_text.begins_with("Glass"), "the chosen wall can be made of glass (its menu says what each material does), kept with the room",
		menu._wall_material.tooltip_text)
	menu._wall_remove.pressed.emit()
	await frames(2)
	check(room.walls.size() == had and plan.selected == -1 and menu._wall_remove.disabled, "Remove takes the selected wall away")
	# One of the room's own walls dragged moves alone: the north wall 2 m further north, the plan holding still as it goes
	# (the mouse's pixels fixed), everything keeping its place against the south wall.
	var size_before: Vector3 = room.size
	var to_south: float = room.size.z / 2.0 - drums.global_position.z
	var grab_at: Vector2 = plan.to_screen(Vector2(0.0, -room.size.z / 2.0))
	var let_go_at: Vector2 = plan.to_screen(Vector2(0.0, -room.size.z / 2.0 - 2.0))
	plan._press(grab_at)
	plan._move(grab_at.lerp(let_go_at, 0.5))
	plan._move(let_go_at)
	plan._release()
	await frames(2)
	check(is_equal_approx(room.size.z, size_before.z + 2.0) and is_equal_approx(room.size.x, size_before.x) and
		is_equal_approx(room.size.z / 2.0 - drums.global_position.z, to_south),
		"dragging one of the room's own walls moves it alone: the north wall 2 m out, everything as far from the south wall as it was",
		"%s to %s" % [size_before, room.size])
	# A locked instrument stays where it is: the room can't be made smaller than it needs, nor a wall moved past it.
	main.set_locked(drums, true)
	var drums_at: Vector3 = drums.global_position
	main.resize_room(Vector3(4.0, 6.0, 4.0))
	await frames(2)
	var kept_clear: bool = room.size.z / 2.0 >= absf(drums.global_position.z) + 0.59 and room.size.x / 2.0 >= absf(drums.global_position.x) + 0.59
	main.move_room_wall("north", -30.0)
	await frames(2)
	check(kept_clear and drums.global_position.is_equal_approx(drums_at + Vector3(0, 0, drums.global_position.z - drums_at.z)) and
		-room.size.z / 2.0 <= drums.global_position.z - 0.59,
		"a locked instrument stays where it is: the room is made no smaller than it needs, nor its wall moved past it",
		"%s, the drums at %s" % [room.size, drums.global_position])
	main.set_locked(drums, false)
	main.resize_room(Vector3(24.0, 6.0, 16.0))
	check(not audio.is_source_blocked(bass.source_id), "and the bass is no longer hidden")
	menu._wall_add.pressed.emit()
	await frames(2)
	check(room.walls.size() == had + 1 and plan.selected == had, "Add a wall puts one in the middle, selected")
	var inside: Vector3 = room.push_out_of_walls(Vector3(0.2, 1.0, 0.05), 0.5, Vector3(0.0, 0.0, 3.0))
	check(is_equal_approx(inside.z, 0.65) and is_equal_approx(inside.x, 0.2), "something carried into a wall stays on the carrier's side of it", str(inside))

	for axis in ["x", "z", "y"]:
		menu._size_sliders[axis].value = 0.0  # as small as it goes
	await frames(4)
	var outside := []
	if absf(player.global_position.x) > 1.8 or absf(player.global_position.z) > 1.8:  # jostled by six instruments, but in the room
		outside.append("you at %s" % player.global_position)
	for inst in main.instruments:
		if absf(inst.global_position.x) > 1.41 or absf(inst.global_position.z) > 1.41 or inst.top > 2.4:
			outside.append("%s at %s" % [inst.display_name, inst.global_position])
	for wall in room.walls:
		if absf(wall.a.x) > 2.0 or absf(wall.b.x) > 2.0 or absf(wall.a.y) > 2.0 or absf(wall.b.y) > 2.0:
			outside.append("a wall from %s to %s" % [wall.a, wall.b])
	check(room.size.is_equal_approx(Vector3(4.0, 2.4, 4.0)) and outside.is_empty(), "shrinking the room brings the instruments, the walls and you inside it",
		"%s, reverb %.2f s; left outside: %s" % [room.size, audio.get_room_decay(), ", ".join(outside) if not outside.is_empty() else "nothing"])
	menu._on_room_reset_pressed()
	await frames(3)
	check(room.size.is_equal_approx(Vector3(14, 4, 10)) and room.walls.size() == 1 and is_equal_approx(audio.get_room_decay(), rang),
		"Back to the default room restores its size and its one wall")

	print("Back to the title screen")
	await tap(KEY_ESCAPE)  # close the menu left open above
	main._sit_at("bass")
	await frames(5)
	await tap(KEY_E)
	var notes_before: int = audio.get_pattern(drums.source_id).size()
	await tap(KEY_Q)
	await tap(KEY_G)
	check(player.carried == bass, "carrying the bass")
	await tap(KEY_ESCAPE)
	check(main.menu.is_open() and main.menu._to_title.visible and main.menu._resume.text.begins_with("Resume"), "in the room the menu offers the title screen")
	await click(main.menu._to_title.get_global_rect().get_center())
	await frames(3)
	check(title.is_open() and not main.menu.is_open() and title.camera.current and player.carried == null and not bass.carried,
		"it goes back to the title, putting down what you were carrying")
	check(title.buttons.back.visible and title.buttons.back.text == "Back to Test room" and title.buttons.back.has_focus(),
		"the title screen offers to go back to the room that is open", title.buttons.back.text)
	await click(title.buttons.back.get_global_rect().get_center())
	await seconds(1.0)
	check(not title.is_open() and player.camera.current and audio.get_pattern(drums.source_id).size() == notes_before
		and is_equal_approx(audio.get_transport().bpm, 100.0), "and the room is as you left it when you come back in")

	print("Presets, copy and paste")
	var library = main.library
	var prompt = main.name_prompt
	var reverb_id := plugin_id(reverb_name)  # Apple's AUReverb2 (or the checks' own SR Test Gain)
	var delay_id := plugin_id(delay_name)  # and AUDelay (or SR Test Echo)
	var bells = main.find_instrument("bells")
	check(library.root.ends_with("automated-run-library") and not library.plugin_root.begins_with(OS.get_environment("HOME").path_join("Library/Audio")),
		"automated runs keep templates and presets in a folder of their own", library.root)
	main.set_insert(pad, 0, reverb_id)
	await tap(KEY_TAB)
	await frames(3)
	await click(mix._strip_for(pad).inserts[0].button.get_global_rect().get_center(), MOUSE_BUTTON_RIGHT)
	var presets = mix._insert_presets
	# (The checks' own plug-ins have no presets of their own: off a Mac, turning one of its controls stands in for
	# choosing one.)
	var turned: int = -1 if on_mac else int(audio.get_plugin_parameters(pad.source_id, "insert", 0)[0].id)
	check(mix._insert_menu.visible and mix._insert_menu.get_item_index(4) >= 0 and (presets.get_item_index(presets.FACTORY + 12) >= 0 or not on_mac) and
		presets.is_item_disabled(presets.get_item_index(presets.PASTE)), "an insert's right-click menu has Presets: AUReverb2's own, and nothing to paste yet",
		"%d items" % presets.item_count)
	mix._insert_menu.hide()
	var as_loaded: PackedByteArray = audio.get_plugin_state(pad.source_id, "insert", 0)
	if on_mac:
		presets.id_pressed.emit(presets.FACTORY + 12)
	else:
		audio.set_plugin_parameter(pad.source_id, "insert", 0, turned, 0.3)
	await frames(2)
	var hall: PackedByteArray = audio.get_plugin_state(pad.source_id, "insert", 0)
	if on_mac:
		check(hall != as_loaded and mix._status.text == "Large Hall 2 loaded", "choosing one of its own presets loads it", mix._status.text)
	else:
		skip("choosing one of its own presets loads it", "the checks' own plug-ins have none")
		check(hall != as_loaded, "turning one of its controls changes its settings")
	presets.id_pressed.emit(presets.SAVE)
	await frames(2)
	check(prompt.is_open() and prompt._name.text == reverb_name, "Save preset asks for a name", prompt._title.text)
	await tap(KEY_TAB)
	check(mix.is_open() and prompt.is_open(), "while it asks, the keys are for typing: Tab doesn't close the mix window")
	prompt._name.text = "Big hall"
	prompt.confirm()
	await frames(2)
	var saved: Array = library.plugin_presets(pad, "insert", 0)
	check(not prompt.is_open() and saved.size() == 1 and saved[0].name == "Big hall" and saved[0].path == library.plugin_root.path_join(plugin_maker).path_join(reverb_name).path_join("Big hall" + preset_extension),
		"it is saved as a %s in the plug-in's folder, where other hosts keep them" % preset_extension, saved[0].path if not saved.is_empty() else "nothing")
	presets.for_plugin(pad, "insert", 0)
	if on_mac:
		presets.id_pressed.emit(presets.FACTORY)
	else:
		audio.set_plugin_parameter(pad.source_id, "insert", 0, turned, 0.8)
	await frames(2)
	var small: PackedByteArray = audio.get_plugin_state(pad.source_id, "insert", 0)
	presets.for_plugin(pad, "insert", 0)
	check(presets.get_item_text(presets.get_item_index(presets.SAVED)) == "Big hall", "and listed under Saved")
	presets.id_pressed.emit(presets.SAVED)
	await frames(2)
	check(small != hall and audio.get_plugin_state(pad.source_id, "insert", 0) != small and mix._status.text == "Big hall loaded",
		"from where it loads again", mix._status.text)
	presets.id_pressed.emit(presets.COPY)
	main.set_insert(bells, 1, reverb_id)
	main.set_insert(drums, 1, delay_id)
	presets.for_plugin(drums, "insert", 1)
	var not_onto_delay: bool = presets.is_item_disabled(presets.get_item_index(presets.PASTE))
	presets.for_plugin(bells, "insert", 1)
	check(not_onto_delay and not presets.is_item_disabled(presets.get_item_index(presets.PASTE)),
		"a plug-in's copied settings can be pasted onto the same plug-in elsewhere, and not onto another")
	presets.id_pressed.emit(presets.PASTE)
	await frames(2)
	check(audio.get_plugin_state(bells.source_id, "insert", 1) == audio.get_plugin_state(pad.source_id, "insert", 0),
		"pasting them gives the bells' AUReverb2 the pad's settings")

	var lead = main.add_instrument("guitar_combo", Vector3(-1.0, 0.0, 0.5))
	main.set_amp_voice(lead, "high_gain", true, "4x12", true)
	main.set_amp_control(lead, "gain", 8.5)
	main.add_pedal(lead, "overdrive")
	main.add_pedal(lead, "delay")
	main.set_pedal_control(lead, 1, 0, 3.0)
	main.set_pedal_on(lead, 0, false)
	main.add_pedal(lead, "plugin")
	main.load_pedal_plugin(lead, 2, reverb_id)
	main.set_insert(lead, 2, delay_id)
	var names = mix._name_presets
	names.for_instrument(lead)
	names.id_pressed.emit(names.SAVE)
	await frames(2)
	prompt._name.text = "Lead rig"
	prompt.confirm()
	var amp_presets: Array = library.instrument_presets("amp")
	check(amp_presets.size() == 1 and amp_presets[0].name == "Lead rig" and amp_presets[0].path == library.presets_dir("amp").path_join("Lead rig.srpreset"),
		"an amp's settings are saved as an instrument preset", amp_presets[0].path if not amp_presets.is_empty() else "none")
	var stack = main.add_instrument("bass_stack", Vector3(1.0, 0.0, 0.5))
	names.for_instrument(stack)
	check(names.get_item_text(names.get_item_index(names.SAVED)) == "Lead rig", "it is offered to another amp, a bass stack even")
	names.id_pressed.emit(names.SAVED)
	await frames(3)
	var kinds_on_board: Array = stack.pedals.map(func(p): return p.kind)
	check(stack.amp_head == "high_gain" and stack.amp_cabinet == "4x12" and absf(stack.amp_controls.gain - 8.5) < 0.01 and
		kinds_on_board == ["overdrive", "delay", "plugin"] and not stack.pedals[0].on and absf(stack.pedals[1].controls[0] - 3.0) < 0.01 and
		stack.pedals[2].plugin_name == reverb_name and audio.get_inserts(stack.source_id)[2].plugin_name == delay_name,
		"loading it gives the stack the same head, cabinet, knobs, pedals and plug-ins", str(kinds_on_board))
	names.for_instrument(speaker)
	check(names.get_item_index(names.SAVED) < 0, "a Speaker isn't offered an amp's presets")
	main.set_speaker_volume(speaker, 6.0)
	main.set_insert(speaker, 0, delay_id)
	names.id_pressed.emit(names.COPY)
	var speaker3 = main.add_instrument("live", Vector3(0.0, 0.0, -1.0))
	names.for_instrument(lead)
	var not_onto_amp: bool = names.is_item_disabled(names.get_item_index(names.PASTE))
	names.for_instrument(speaker3)
	names.id_pressed.emit(names.PASTE)
	await frames(2)
	check(not_onto_amp and absf(speaker3.volume_db - 6.0) < 0.01 and audio.get_inserts(speaker3.source_id)[0].plugin_name == delay_name,
		"a Speaker's copied settings paste onto another Speaker (volume and plug-ins), not onto an amp")
	main.set_speaker_volume(speaker, 0.0)
	await tap(KEY_TAB)
	await tap(KEY_T)
	check(im.is_open() and not im.get("_preset_box") and im._cards.all(func(c): return not c.text.begins_with("Lead rig")),
		"the instrument menu offers the kinds of instrument alone: a preset is loaded from an instrument's own window, once it is in the room")
	await tap(KEY_T)

	print("More instruments")
	player.place(Vector3(0.0, 0.0, 3.6), 0.0)
	await frames(3)
	await tap(KEY_T)
	await click(im._card_for.garage_drums.get_global_rect().get_center())
	var garage = player.carried
	check(im._card_for.has("studio_drums") and main.Catalog.KINDS.studio_drums.drum_kit and
		main.Catalog.KINDS.studio_drums.color.b > main.Catalog.KINDS.studio_drums.color.g, "the instrument menu also has a studio kit, in purple")
	check(garage != null and garage.display_name == "Garage Kit" and garage.drum_kit and garage.playable and audio.get_pattern(garage.source_id).is_empty(),
		"the instrument menu has a garage kit", garage.display_name if garage else "nothing")
	await tap(KEY_G)
	await frames(3)
	seq.open(garage)
	await frames(3)
	var lanes: Array = seq._rows().map(func(row): return row.label)
	check(lanes == ["Crash", "Ride", "Open hat", "Closed hat", "Pedal hat", "Tom 1", "Floor tom", "Snare", "Kick"],
		"its pattern has a row for each of its pieces: a ride beside its crash, its hi-hat's pedal, Tom 1 and its floor tom", str(lanes))
	seq.close()
	await frames(2)
	audio.note_on(garage.source_id, 38, 0.9)
	var garage_level: float = await average_level(garage.source_id, 0.2)
	check(garage_level > 0.001, "and it plays", "%.4f" % garage_level)

	player.place(Vector3(3.0, 0.0, 3.6), 0.0)  # somewhere else to set the next one down
	await frames(3)
	await tap(KEY_T)
	await click(im._card_for.plugin_synth.get_global_rect().get_center())
	check(picker.visible and picker._title.text == "A plug-in instrument" and picker.plugins.any(func(p): return p.name == synth_name) and
		not picker.plugins.any(func(p): return p.name == delay_name), "Plug-in Instrument offers the instrument plug-ins, not the effects",
		"%d of them" % picker.plugins.size())
	picker._search.text = synth_name.to_lower()
	picker._search.text_changed.emit(synth_name.to_lower())
	picker._search.text_submitted.emit(synth_name.to_lower())
	await frames(3)
	var synth = player.carried
	check(not im.is_open() and synth != null and synth.plays_plugin and synth.display_name == synth_name and
		synth.instrument_plugin.get("plugin_name", "") == synth_name, "choosing one brings a plug-in instrument into your hands, named after it",
		synth.display_name if synth else "nothing")
	await tap(KEY_G)
	await frames(3)
	main._sit_at("plugin_synth")
	await frames(5)
	check(main.hud.hint_lines().has("' Plug-in Window"), "its card offers its plug-in's window", " / ".join(main.hud.hint_lines()))
	await tap(KEY_APOSTROPHE)
	check(player.plugin_open == synth and main.hud._piano.visible and main.hud._piano_title.text.begins_with("Playing the " + synth_name) and
		main.hud.piano_top_fraction() > 0.1, "' opens its plug-in's window over the on-screen keyboard", main.hud._piano_title.text)
	key(KEY_D)
	var window_level: float = await average_level(synth.source_id, 0.3)
	key(KEY_D, false)
	await click(Vector2(640, 300))
	check(window_level > 0.0005 and player.plugin_open == null and not main.hud._piano.visible,
		"with it open the letter keys play it, and a click in the room puts it away", "%.4f" % window_level)
	await tap(KEY_APOSTROPHE)
	var piano_key: Control = main.hud._piano_keys[KEY_F].rect
	var at_key: Vector2 = piano_key.get_global_rect().get_center()
	var key_press := InputEventMouseButton.new()
	key_press.position = at_key
	key_press.global_position = at_key
	key_press.button_index = MOUSE_BUTTON_LEFT
	key_press.pressed = true
	view.push_input(key_press)
	var clicked_level: float = await average_level(synth.source_id, 0.3)
	var held_by_click: bool = player.held.has(KEY_F)
	var key_release: InputEventMouseButton = key_press.duplicate()
	key_release.pressed = false
	view.push_input(key_release)
	await frames(3)
	check(clicked_level > 0.0005 and held_by_click and not player.held.has(KEY_F) and player.plugin_open == synth,
		"clicking the on-screen keyboard plays it too, and leaves the window open", "%.4f" % clicked_level)
	key(KEY_D)
	await frames(2)
	main.get_window().focus_exited.emit()  # as when a plug-in's window takes the keyboard
	await frames(1)
	main.get_window().focus_entered.emit()  # and gives it straight back, a knob in it clicked
	await seconds(main.KEYBOARD_AWAY + 0.1)
	check(player.held.has(KEY_D), "a note held goes on when a plug-in's window takes the keyboard for a moment, a knob in it clicked")
	main.get_window().focus_exited.emit()
	await seconds(main.KEYBOARD_AWAY + 0.1)
	main.get_window().focus_entered.emit()
	check(player.held.is_empty(), "should the game lose the keyboard, the notes held are let go rather than left hanging")
	key(KEY_D, false)
	await tap(KEY_ESCAPE)
	check(player.plugin_open == null and not main.menu.is_open(), "Esc puts it away too (rather than opening the menu)")
	await tap(KEY_E)
	key(KEY_A)
	var synth_level: float = await average_level(synth.source_id, 0.3)
	key(KEY_A, false)
	await tap(KEY_Q)
	check(synth_level > 0.0005, "sitting at it, the letter keys play it", "%.4f" % synth_level)
	await tap(KEY_TAB)
	await frames(3)
	var synth_strip: Dictionary = mix._strip_for(synth)
	mix._strip_scroll.ensure_control_visible(synth_strip.source)
	await frames(3)
	check(synth_strip.source is Button and synth_strip.source.text == synth_name and synth_strip.plate.text == synth_name,
		"its strip shows its plug-in where others show their input")
	await click(synth_strip.source.get_global_rect().get_center(), MOUSE_BUTTON_RIGHT)
	check(mix._plugin_menu.visible and mix._plugin_menu.get_item_index(2) >= 0 and mix._plugin_presets.get_item_index(mix._plugin_presets.SAVE) >= 0,
		"right-clicking it offers its window, another plug-in, and its presets")
	mix._plugin_menu.hide()
	mix._on_plugin_menu_chosen(1)
	picker._search.text = sampler_name.to_lower()
	picker._search.text_changed.emit(sampler_name.to_lower())
	picker._search.text_submitted.emit(sampler_name.to_lower())
	await frames(3)
	check(synth.display_name == sampler_name and mix._strip_for(synth).plate.text == sampler_name and mix._strip_for(synth).source.text == sampler_name,
		"Replace with another plug-in, and it takes that one's name", synth.display_name)
	mix.duplicate_instrument(synth)
	await frames(3)
	var synth_copy = main.instruments[main.instruments.find(synth) + 1]
	check(synth_copy.plays_plugin and synth_copy.display_name == sampler_name + " 2" and synth_copy.instrument_plugin.get("plugin_name", "") == sampler_name,
		"duplicated, it plays the same plug-in, with its settings", synth_copy.display_name)
	main.remove_instrument(synth_copy)
	await tap(KEY_TAB)
	await frames(2)

	print("Rooms")
	var session = main.session
	var room_file: String = session.path
	check(room_file == session.location().path_join("Test room").path_join("Test room.sroom") and session.has_unsaved_changes(),
		"the room has a folder of its own with its file inside, and what was done since it was made isn't saved yet", room_file)
	main.set_tempo(123.0)
	main.room.set_size(Vector3(18.0, 5.0, 12.0))
	var standing_at: Vector3 = player.global_position
	var command := InputEventKey.new()  # as a hand would: Cmd down, then S
	command.physical_keycode = KEY_META
	command.keycode = KEY_META
	command.pressed = true
	Input.parse_input_event(command)
	var save_key := InputEventKey.new()
	save_key.physical_keycode = KEY_S
	save_key.keycode = KEY_S
	save_key.meta_pressed = true
	save_key.pressed = true
	Input.parse_input_event(save_key)
	view.push_input(save_key)
	await frames(6)
	for each in [save_key, command]:
		var up: InputEventKey = each.duplicate()
		up.pressed = false
		Input.parse_input_event(up)
	await frames(2)
	var on_disk: Dictionary = library.read_room_file(room_file)
	check(not session.has_unsaved_changes() and is_equal_approx(float(on_disk.get("tempo", 0.0)), 123.0) and on_disk.get("name", "") == "Test room" and
		player.global_position.distance_to(standing_at) < 0.05, "Cmd-S saves it, the tempo and all, without walking you backwards",
		"unsaved %s, moved %.2f m" % [session.has_unsaved_changes(), player.global_position.distance_to(standing_at)])
	check(on_disk.instruments.size() == main.instruments.size() and on_disk.instruments[0].has("pattern") and on_disk.instruments[0].has("level_db") and
		on_disk.has("swing"), "its one file holds every instrument with its pattern and fader, and the tempo and swing")
	menu.open()
	await frames(2)
	check(menu._room_title.text == "Test room" and menu._room_status.text.begins_with("saved") and menu._save.visible, "the menu names the room, and when it was saved",
		menu._room_status.text)
	menu._on_room_menu_chosen(1)
	await frames(2)
	prompt._name.text = "Big room"
	prompt.confirm()
	await frames(2)
	check(FileAccess.file_exists(library.templates_dir().path_join("Big room.srtemplate")) and library.templates().any(func(t): return t.name == "Big room"),
		"its Room button saves the room as a template")
	menu.close()

	main.settings.backups = true
	main.settings.backups_kept = 2
	session._process(main.settings.backup_minutes * 60.0)
	var unchanged: bool = session.backups().is_empty()
	for bpm in [124.0, 125.0, 126.0]:
		main.set_tempo(bpm)
		session._process(main.settings.backup_minutes * 60.0)
	var copies: Array = session.backups()
	check(unchanged and copies.size() == 2 and copies[0].path.ends_with("Room Backups/Test room backup 002.sroom") and
		is_equal_approx(float(library.read_room_file(copies[1].path).tempo), 126.0) and session.has_unsaved_changes(),
		"every so often a backup goes in its Room Backups folder (only if it changed), keeping as many as set; the room itself stays unsaved",
		", ".join(copies.map(func(c): return c.path.get_file())))
	main.settings.autosave = true
	main.settings.autosave_minutes = 1
	main.set_tempo(127.0)
	session._process(61.0)
	check(not session.has_unsaved_changes() and is_equal_approx(float(library.read_room_file(room_file).tempo), 127.0) and main.hud._notice.text == "Auto-saved Test room",
		"with auto-save on, it is saved every so many minutes", main.hud._notice.text)
	main.settings.autosave = false
	main.set_monitor("mix")
	var listening_unsaved: bool = session.has_unsaved_changes()
	session.save()
	check(not listening_unsaved and library.read_room_file(room_file).get("monitor", "") == "mix",
		"what you listen to (the room or the mix) isn't a change to the room, though it is saved with it")

	main.set_tempo(128.0)  # a change left unsaved
	main.show_title()
	await frames(3)
	await click(title.buttons.new.get_global_rect().get_center())
	rooms._name.text = "Test room"
	rooms._check_name()
	check(rooms._create.disabled and rooms._new_status.text.begins_with("There is a room called that"), "a second room can't take the name of one beside it")
	rooms._name.text = "Second room"
	rooms._check_name()
	var big: int = rooms._templates.map(func(t): return t.name).find("Big room")
	rooms._template_list.select(big)
	rooms._on_template_chosen()
	check(is_equal_approx(rooms._size.x.value, 18.0) and is_equal_approx(rooms._size.y.value, 5.0), "choosing a template takes its size")
	rooms._size.x.value = 20.0
	rooms._carry.patterns.button_pressed = false
	rooms._carry.plugins.button_pressed = false
	await click(rooms._create.get_global_rect().get_center())
	check(session.is_asking() and session._confirm.dialog_text.contains("Test room"), "the room open has changes: making another asks first whether to save them")
	session._confirm.custom_action.emit(&"discard")
	await seconds(1.0)
	var second_drums = main.find_instrument("drums")
	var second_pad = main.find_instrument("pad")
	check(session.room_name == "Second room" and not title.is_open() and is_equal_approx(main.room.size.x, 20.0) and is_equal_approx(main.room.size.z, 12.0) and
		audio.get_pattern(second_drums.source_id).is_empty() and audio.get_inserts(second_pad.source_id)[0].plugin_name == "" and
		is_equal_approx(main.tempo, 123.0) and main.instruments.size() == on_disk.instruments.size(),
		"Don't Save lets it go, and the new room is the template at the size asked for, without the patterns and plug-ins left unticked")
	check(main.instruments.any(func(i): return i.plays_plugin and i.instrument_plugin.get("plugin_name", "") == sampler_name),
		"though a plug-in instrument keeps its plug-in: it is the instrument")
	check(main.settings.monitor == "room" and main.hud._monitor_chip.text == "ROOM", "a new room starts in the room", main.settings.monitor)
	check(is_equal_approx(float(library.read_room_file(room_file).tempo), 127.0), "the first room's file is as it was last saved")

	main.show_title()
	await frames(3)
	await click(title.buttons.open.get_global_rect().get_center())
	await frames(2)
	var listed: Array = rooms._rooms.map(func(r): return r.name)
	check(rooms.is_open() and rooms._open_page.visible and listed.has("Test room") and listed.has("Second room") and
		rooms._room_list.get_root().get_first_child().get_text(0).begins_with("Second room"), "Open room lists the rooms, the latest first", str(listed))
	var first_room: TreeItem = rooms._room_list.get_root().get_child(listed.find("Test room"))
	first_room.select(0)
	await _open_and_watch(rooms, "Test room")
	check(session.room_name == "Test room" and is_equal_approx(main.tempo, 127.0) and main.room.size.is_equal_approx(Vector3(18.0, 5.0, 12.0)) and
		not session.has_unsaved_changes() and not title.is_open(), "opening one brings it back as it was saved, and goes in")
	check(main.settings.monitor == "mix" and main.hud._monitor_chip.text == "HEADPHONE MIX", "listening to the mix, as it was left", main.settings.monitor)
	check(main.instruments.any(func(i): return i.plays_plugin and i.display_name == sampler_name and i.instrument_plugin.get("plugin_name", "") == sampler_name) and
		main.instruments.any(func(i): return i.kind == "garage_drums"), "the garage kit and the plug-in instrument come back with it")
	main.set_tempo(90.0)
	session.request_quit()
	var asked_from: Vector3 = player.global_position
	var asked_yaw: float = player.yaw
	key(KEY_LEFT)
	key(KEY_UP)
	var arrows := InputEventKey.new()
	arrows.physical_keycode = KEY_LEFT
	arrows.pressed = true
	Input.parse_input_event(arrows)
	await seconds(0.3)
	arrows = arrows.duplicate()
	arrows.pressed = false
	Input.parse_input_event(arrows)
	key(KEY_LEFT, false)
	key(KEY_UP, false)
	await frames(2)
	check(session.is_asking() and session._confirm.dialog_text.ends_with("before quitting?") and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE and
		player.global_position.is_equal_approx(asked_from) and is_equal_approx(player.yaw, asked_yaw),
		"quitting with changes asks whether to save them, with the mouse free to answer and the arrows not turning you meanwhile")
	session._confirm.get_cancel_button().pressed.emit()
	await frames(2)
	check(not session.is_asking() and is_equal_approx(main.tempo, 90.0), "and Cancel carries on")

	print("Record rooms")
	var timeline = main.timeline
	main.show_title()
	await frames(3)
	await click(title.buttons.new.get_global_rect().get_center())
	await frames(2)
	check(rooms._jam.button_pressed and not rooms._record.button_pressed, "a new room is a Jam room unless Record is chosen")
	rooms._name.text = "Recording room"
	rooms._check_name()
	rooms._record.button_pressed = true
	rooms._template_list.select(0)
	rooms._on_template_chosen()
	await click(rooms._create.get_global_rect().get_center())
	if session.is_asking():
		session._confirm.custom_action.emit(&"discard")
	await seconds(1.0)
	check(session.room_name == "Recording room" and timeline.is_record() and timeline.playing and timeline.loop_on and timeline.loop_start == 0 and
		timeline.loop_end == 64 and main.instruments.size() == 6 and main.settings.room_mode == "record",
		"a Record room made from the default template starts as a Jam room does: playing, its first four bars going round")
	await seconds(0.5)
	check(timeline.position() > 0.5 and main.hud._beat.text.contains("⟳ 1–4"), "the screen shows where the music is, and the loop", main.hud._beat.text)
	var keys_inst = main.find_instrument("keys")
	var speaker_inst = main.speaker
	await tap(KEY_R)
	await frames(3)
	var edit = main.edit_window
	var view = edit.view
	check(main.hud.keys_prompt().contains("Tab  mix window  ·  R  edit window"), "the screen says R opens the edit window, beside Tab for the mix window",
		main.hud.keys_prompt())
	check(edit.is_open() and view.tracks().size() == 8 and view.tracks().back() == main.master_track and view.tracks()[-2] == main.room_master_track and
		not main.hud._root.visible, "R opens the edit window: a track for each instrument, and the masters at the foot (the room's, then the mix's)")
	check(edit._panel.get_combined_minimum_size().x <= main.get_viewport().get_visible_rect().size.x - 24.0,
		"its buttons all fit across the window", "%.0f px wide" % edit._panel.get_combined_minimum_size().x)
	await tap(KEY_SPACE)
	await frames(2)
	check(not timeline.playing and is_equal_approx(timeline.playhead, 0.0), "Space stops, and the playhead goes back to where it started")
	view.press(Vector2(view.x_of(32.0), 12))
	view.release(Vector2(view.x_of(32.0), 12))
	check(is_equal_approx(timeline.playhead, 32.0), "clicking the ruler puts the playhead there: bar 3", "%.1f" % timeline.playhead)
	view.drag_to(Vector2(view.x_of(16.0), 12), Vector2(view.x_of(48.0), 12))
	check(timeline.loop_on and timeline.loop_start == 16 and timeline.loop_end == 48, "dragging along the ruler loops that range: bars 2 and 3",
		"%d to %d" % [timeline.loop_start, timeline.loop_end])
	var keys_row: int = view.tracks().find(keys_inst)
	view.press(Vector2(84, view.row_top(keys_row) + 34))
	timeline.set_armed(speaker_inst, true)
	check(keys_inst.armed and not keys_inst.input_on and speaker_inst.armed and not speaker_inst.input_on and main.armed_instruments().has(keys_inst) and
		main.live_input, "R on a track's header arms it, its input button left as it was (as Pro Tools has it): the keys play an armed instrument, and the audio input opens for an armed Speaker")
	var speaker_header: int = view.tracks().find(speaker_inst)
	view.press(Vector2(108, view.row_top(speaker_header) + 34), true)  # its I, Option held
	var all_inputs: bool = main.instruments.all(func(i): return i.input_on)
	view.press(Vector2(108, view.row_top(speaker_header) + 34), true)
	view.press(Vector2(84, view.row_top(speaker_header) + 34), true)  # its R, Option held: it was armed, so all go off
	check(all_inputs and main.instruments.all(func(i): return not i.input_on) and main.instruments.all(func(i): return not i.armed),
		"Option-click, as Pro Tools' all-tracks modifier: every track's input on, then off, and every track disarmed")
	view.press(Vector2(84, view.row_top(keys_row) + 34))
	timeline.set_armed(speaker_inst, true)
	timeline.locate(0.0)
	var record_key := InputEventKey.new()
	record_key.physical_keycode = KEY_SPACE
	record_key.keycode = KEY_SPACE
	record_key.meta_pressed = true
	record_key.pressed = true
	view.get_viewport().push_input(record_key)
	await seconds(0.4)
	check(timeline.recording and timeline.playing and edit._record.text.contains("Recording"), "Cmd-Space records the armed tracks from the playhead")
	main.audio.note_on(keys_inst.source_id, 64, 0.8)
	await seconds(0.4)
	main.audio.note_off(keys_inst.source_id, 64)
	await seconds(0.3)
	await tap(KEY_SPACE)
	for wait in 20:
		await frames(3)
		if not keys_inst.clips.is_empty() and not speaker_inst.clips.is_empty():
			break
	var midi_clip: Dictionary = keys_inst.clips[0] if not keys_inst.clips.is_empty() else {}
	var audio_clip: Dictionary = speaker_inst.clips[0] if not speaker_inst.clips.is_empty() else {}
	var wav: String = session.room_folder().path_join("Audio Files/Speaker_01.wav")
	check(not timeline.recording and not timeline.playing and is_equal_approx(timeline.playhead, 0.0) and midi_clip.get("kind", "") == "midi" and
		midi_clip.notes.size() == 1 and int(midi_clip.notes[0].note) == 64 and audio_clip.get("file", "") == "Audio Files/Speaker_01.wav" and
		FileAccess.file_exists(wav) and float(audio_clip.length) > 0.8, "stopping makes clips: the notes played on the keys, and the Speaker's take as a WAV in the room's Audio Files folder",
		"%s, %s" % [str(midi_clip.get("notes", [])), wav])
	check(audio_clip.get("file", "") != "" and timeline.peaks(audio_clip).size() > 50, "a take's waveform can be drawn")
	var clip_start: float = float(midi_clip.start)
	var clip_y: float = view.row_top(keys_row) + 30
	view.drag_to(Vector2(view.x_of(clip_start + 3.0), clip_y), Vector2(view.x_of(clip_start + 19.2), clip_y))  # by its middle
	check(keys_inst.clips.size() == 1 and is_equal_approx(float(keys_inst.clips[0].start), timeline.snap(clip_start + 16.2)),
		"a clip dragged along its track moves, snapping to the grid", "%.2f" % float(keys_inst.clips[0].start))
	var moved_start: float = float(keys_inst.clips[0].start)
	view.drag_to(Vector2(view.x_of(moved_start + 3.0), clip_y), Vector2(view.x_of(moved_start + 35.0), clip_y), true)
	check(keys_inst.clips.size() == 2, "dropped with Option held, it is copied")
	view.selected = {"inst": keys_inst, "index": 1}
	edit.duplicate_selected()
	check(keys_inst.clips.size() == 3, "Cmd-D puts a second of the chosen clip just after it")
	await tap(KEY_BACKSPACE)
	check(keys_inst.clips.size() == 2 and view.selected.is_empty(), "Delete takes the chosen clip away")
	view.selected = {"inst": speaker_inst, "index": 0}
	timeline.set_loop(false)
	await tap(KEY_U)
	var take_span: Vector2 = timeline.clip_steps(speaker_inst.clips[0])
	check(timeline.loop_on and is_equal_approx(timeline.loop_start, take_span.x) and is_equal_approx(timeline.loop_end, take_span.y),
		"U loops the chosen clip, from its start to its end exactly", "%.3f to %.3f" % [timeline.loop_start, timeline.loop_end])
	await tap(KEY_L)
	var loop_off: bool = not timeline.loop_on
	await tap(KEY_L)
	check(loop_off and timeline.loop_on and is_equal_approx(timeline.loop_start, take_span.x), "L switches loop playback off and on again")
	view.selected = {}
	timeline.grid = 0
	view.drag_to(Vector2(view.x_of(5.3), 12), Vector2(view.x_of(9.7), 12))
	check(absf(timeline.loop_start - 5.3) < 0.2 and absf(timeline.loop_end - 9.7) < 0.2, "with the grid off, a loop dragged on the ruler isn't snapped to bars",
		"%.2f to %.2f" % [timeline.loop_start, timeline.loop_end])
	timeline.grid = 4
	timeline.locate(40.0)
	await tap(KEY_ENTER)
	check(is_equal_approx(timeline.playhead, 0.0), "Enter puts the playhead back at the start")
	edit._counter.grab_focus()
	edit._counter.text = "5 | 3"
	edit._counter.text_submitted.emit("5 | 3")
	await frames(2)
	var at_bar_five: float = timeline.playhead
	edit._counter.text_submitted.emit("0:02")
	await frames(2)
	check(is_equal_approx(at_bar_five, 72.0) and absf(timeline.playhead * timeline.step_seconds() - 2.0) < 0.01 and not edit._counter.has_focus() and
		edit._clock.text.begins_with("0:02"), "typing a bar | beat (or a time) in the counter puts the playhead there, and the time shows beside it",
		"%.1f, then %s" % [at_bar_five, edit._clock.text])
	timeline.locate(0.0)
	await tap(KEY_TAB)
	check(main.mixer.is_open() and not edit.is_open() and main.mixer._to_edit.text == "Edit window" and main.mixer._to_edit.get_meta("key") == "R", "Tab goes over to the mix window")
	await tap(KEY_R)
	check(edit.is_open() and not main.mixer.is_open(), "and R from the mix window back to the edit window")
	var speaker_row: int = view.tracks().find(speaker_inst)
	view.drag_to(Vector2(view.x_of(timeline.clip_steps(audio_clip).x + 3.0), view.row_top(speaker_row) + 30),
		Vector2(view.x_of(timeline.clip_steps(audio_clip).x + 3.0), view.row_top(keys_row) + 30))
	check(speaker_inst.clips.size() == 1 and keys_inst.clips.size() == 2, "an audio clip can't be dropped on an instrument's track")

	print("Editing clips")
	view.zoom = 24.0  # a bar 384 pixels wide
	view.scroll_x = 0.0
	timeline.locate(0.0)
	var before_edits: Array = speaker_inst.clips.duplicate(true)
	var take: Dictionary = speaker_inst.clips[0].duplicate(true)
	var take_steps: Vector2 = timeline.clip_steps(take)
	var file_length: float = timeline.file_seconds(take)
	var lane_y: float = view.row_top(speaker_row) + 34  # below its name strip
	var strip_y: float = view.row_top(speaker_row) + 8   # in it
	check(view.cursor_at(Vector2(view.x_of(take_steps.y) - 2.0, lane_y)) == Control.CURSOR_HSIZE and
		view.cursor_at(Vector2(view.x_of(take_steps.x) + 1.0, strip_y)) == Control.CURSOR_BDIAGSIZE and
		view.cursor_at(Vector2(view.x_of(take_steps.y) - 1.0, strip_y)) == Control.CURSOR_FDIAGSIZE and
		view.cursor_at(Vector2(view.x_of((take_steps.x + take_steps.y) / 2.0), lane_y)) == Control.CURSOR_ARROW,
		"the cursor shows what a press would do: the trim cursor at a clip's ends, a fade cursor (a ramp in a box) at its top corners")
	check(view.hint_at(Vector2(view.x_of(take_steps.y) - 2.0, lane_y)).begins_with("Drag to trim the clip's end") and
		view.zone_at(Vector2(view.x_of(take_steps.x) + 1.0, strip_y)).get("zone", "") == "fade_in" and
		view.hint_at(Vector2(view.x_of((take_steps.x + take_steps.y) / 2.0), lane_y)).contains(cmd + "E splits"),
		"a clip's ends trim it and its top corners fade it, as the hint line says with the mouse over them",
		view.hint_at(Vector2(view.x_of(take_steps.y) - 2.0, lane_y)))
	var end_x: float = view.x_of(take_steps.y - 4.0)
	view.drag_to(Vector2(view.x_of(take_steps.y) - 2.0, lane_y), Vector2(end_x, lane_y))
	check(speaker_inst.clips.size() == 1 and absf(timeline.clip_steps(speaker_inst.clips[0]).y - timeline.snap(view.step_at(end_x))) < 0.01 and
		is_equal_approx(float(speaker_inst.clips[0].start), float(take.start)) and is_equal_approx(float(speaker_inst.clips[0].offset), float(take.offset)),
		"dragging a clip's end trims it, to the grid", "ends at step %.2f" % timeline.clip_steps(speaker_inst.clips[0]).y)
	view.drag_to(Vector2(view.x_of(timeline.clip_steps(speaker_inst.clips[0]).y) - 2.0, lane_y), Vector2(view.x_of(take_steps.y + 40.0), lane_y))
	check(absf(float(speaker_inst.clips[0].offset) + float(speaker_inst.clips[0].length) - file_length) < 0.001,
		"drawn out again, an audio clip reaches the end of its file and no further", "%.3f s of %.3f" % [float(speaker_inst.clips[0].length), file_length])
	var start_x: float = view.x_of(take_steps.x + 4.0)
	view.drag_to(Vector2(view.x_of(take_steps.x) + 2.0, lane_y), Vector2(start_x, lane_y))
	var new_start: float = timeline.snap(view.step_at(start_x)) * timeline.step_seconds()
	var trimmed: Dictionary = speaker_inst.clips[0]
	check(absf(float(trimmed.start) - new_start) < 0.001 and absf(float(trimmed.offset) - (float(take.offset) + new_start - float(take.start))) < 0.001 and
		absf(float(trimmed.start) + float(trimmed.length) - (float(take.start) + file_length - float(take.offset))) < 0.001,
		"its start trims the same way: the clip shows its file from later on, its end staying put", "starts %.3f s, %.3f s into its file" % [float(trimmed.start), float(trimmed.offset)])
	var span_now: Vector2 = timeline.clip_steps(trimmed)
	view.drag_to(Vector2(view.x_of(span_now.x) + 1.0, strip_y), Vector2(view.x_of(span_now.x + 1.0), strip_y))
	view.drag_to(Vector2(view.x_of(span_now.y) - 1.0, strip_y), Vector2(view.x_of(span_now.y - 1.0), strip_y))
	check(absf(float(speaker_inst.clips[0].fade_in) - timeline.step_seconds()) < 0.01 and absf(float(speaker_inst.clips[0].fade_out) - timeline.step_seconds()) < 0.01,
		"dragging a clip's top corners fades it in and out", "%.3f s in, %.3f s out" % [float(speaker_inst.clips[0].fade_in), float(speaker_inst.clips[0].fade_out)])
	var cut_at: float = (span_now.x + span_now.y) / 2.0
	view.release(Vector2(view.x_of(cut_at), lane_y))  # (nothing pressed: nothing happens)
	view.press(Vector2(view.x_of(cut_at), lane_y))
	view.release(Vector2(view.x_of(cut_at), lane_y))
	var clicked_to: float = timeline.playhead
	timeline.locate(cut_at)
	await command_tap(KEY_E)
	var first_half: Dictionary = speaker_inst.clips[0]
	var second_half: Dictionary = speaker_inst.clips[1] if speaker_inst.clips.size() > 1 else {}
	check(is_equal_approx(clicked_to, timeline.snap(cut_at)) and speaker_inst.clips.size() == 2 and
		absf(float(first_half.start) + float(first_half.length) - float(second_half.start)) < 1e-6 and
		absf(float(second_half.offset) - (float(first_half.offset) + float(first_half.length))) < 1e-6 and float(first_half.fade_in) > 0.0 and
		float(first_half.fade_out) == 0.0 and float(second_half.fade_in) == 0.0 and float(second_half.fade_out) > 0.0 and
		str(second_half.name) == str(take.name) + "-01" and view.selected.get("index", -1) == 1,
		"clicking a clip (stopped) puts the playhead there, and Cmd-E splits it there: the halves meet, each keeping its outer fade", str(second_half.get("name", "")))
	var second_start: float = float(second_half.start)
	await tap(KEY_PERIOD)
	var nudged: Dictionary = speaker_inst.clips[view.selected.index]
	check(absf(float(nudged.start) - (second_start + timeline.grid * timeline.step_seconds())) < 1e-6,
		"full stop nudges the chosen clip a grid line later (comma, earlier)", "%.3f s to %.3f s" % [second_start, float(nudged.start)])
	await command_tap(KEY_Z)
	check(speaker_inst.clips.size() == 2 and is_equal_approx(float(speaker_inst.clips[1].start), second_start), "Cmd-Z undoes the nudge")
	for undo in 6:
		await command_tap(KEY_Z)
	check(speaker_inst.clips == before_edits and view.selected.is_empty(), "and the split, the fades and the trims, one by one, back to the take as it was")
	await command_tap(KEY_X)
	var first_trim: float = timeline.snap(view.step_at(end_x))
	check(absf(timeline.clip_steps(speaker_inst.clips[0]).y - first_trim) < 0.01 and not edit._undo.disabled and not edit._redo.disabled,
		"Cmd-X does the first trim again (the rest still to redo)", "undo %s, redo %s" % [edit._undo.disabled, edit._redo.disabled])
	edit._undo.pressed.emit()
	await frames(2)
	var undone_by_button: bool = speaker_inst.clips == before_edits
	edit._redo.pressed.emit()
	await frames(2)
	check(undone_by_button and absf(timeline.clip_steps(speaker_inst.clips[0]).y - first_trim) < 0.01, "the edit window's undo and redo buttons do the same")
	await command_tap(KEY_Z)
	await command_tap(KEY_Z, true)
	var shift_redid: bool = absf(timeline.clip_steps(speaker_inst.clips[0]).y - first_trim) < 0.01
	await command_tap(KEY_Z)
	check(shift_redid and speaker_inst.clips == before_edits, "Cmd-Shift-Z redoes too (and Cmd-Z undoes it again)")
	timeline.separate(speaker_inst, 0, (take_steps.x + take_steps.y) / 2.0)
	var seam_x: float = view.x_of(timeline.clip_steps(speaker_inst.clips[0]).y)
	check(view.zone_at(Vector2(seam_x, strip_y)).get("zone", "") == "xfade" and view.hint_at(Vector2(seam_x, strip_y)).begins_with("Drag along to crossfade"),
		"where two clips meet, the top of the seam crossfades them")
	view.drag_to(Vector2(seam_x, strip_y), Vector2(seam_x + 0.5 * view.zoom, strip_y))  # half a step past the cut
	var xspan: Vector2 = timeline.crossfade_span(speaker_inst, 0)
	var sent: Array = timeline.engine_clips(speaker_inst)
	var xlength: float = timeline.step_seconds()
	check(absf(xspan.x + xspan.y - xlength) < 0.005 and absf(xspan.x - xspan.y) < 0.005 and sent.size() == 2 and
		absf(float(sent[0].start) + float(sent[0].length) - (float(sent[1].start) + xspan.x + xspan.y)) < 1e-4 and
		absf(float(sent[0].fade_out) - xlength) < 0.005 and absf(float(sent[1].fade_in) - xlength) < 0.005,
		"dragged along, it crossfades them, centred on the cut: each plays on into the other's time from its file, one fading out as the other fades in",
		"%.3f s before the cut, %.3f s after" % [xspan.x, xspan.y])
	timeline.undo()
	timeline.undo()
	check(speaker_inst.clips == before_edits, "(the crossfade and the split undone)")

	var gain_at: Vector2 = view._gain_rect(view.x_of(take_steps.x), view.row_top(speaker_row)).get_center()
	check(view.zone_at(gain_at).get("zone", "") == "gain" and view.cursor_at(gain_at) == Control.CURSOR_VSIZE and
		view.hint_at(gain_at).begins_with("Clip gain"), "an audio clip has a clip gain fader at its foot, as Pro Tools has", view.hint_at(gain_at))
	view.drag_to(gain_at, gain_at - Vector2(0, 24))  # a quarter of a dB a pixel
	var lifted := float(speaker_inst.clips[0].get("gain_db", 0.0))
	var sent_gain := float(timeline.engine_clips(speaker_inst)[0].gain)
	view.press(gain_at, true)  # Option-click
	view.release(gain_at)
	var reset_gain := float(speaker_inst.clips[0].get("gain_db", 0.0))
	view.selected = {"inst": speaker_inst, "index": 0}
	await control_shift_tap(KEY_UP)
	check(is_equal_approx(lifted, 6.0) and absf(sent_gain - db_to_linear(6.0)) < 0.001 and reset_gain == 0.0 and
		is_equal_approx(float(speaker_inst.clips[0].gain_db), 1.0), "dragged up it turns the clip up, Option-click puts it back to 0 dB, and Ctrl-Shift-↑ nudges it a dB",
		"%.1f dB, then %.1f, then %.1f" % [lifted, reset_gain, float(speaker_inst.clips[0].gain_db)])
	for undo in 3:
		timeline.undo()
	check(speaker_inst.clips == before_edits, "(undone)")

	timeline.separate(speaker_inst, 0, (take_steps.x + take_steps.y) / 2.0)
	var halves: Array = speaker_inst.clips.duplicate()
	var middle_y: float = view.row_top(speaker_row) + 26
	var a_mid := Vector2(view.x_of((timeline.clip_steps(halves[0]).x + timeline.clip_steps(halves[0]).y) / 2.0), middle_y)
	var b_mid := Vector2(view.x_of((timeline.clip_steps(halves[1]).x + timeline.clip_steps(halves[1]).y) / 2.0), middle_y)
	view.press(a_mid)
	view.release(a_mid)
	view.press(b_mid, false, true)  # Shift-click
	view.release(b_mid)
	var a_was := float(halves[0].start)
	var b_was := float(halves[1].start)
	var two_chosen: bool = view.chosen_items().size() == 2
	view.drag_to(a_mid, a_mid + Vector2(4.0 * view.zoom, 0))
	var together: Array = view.chosen_items()
	check(two_chosen and together.size() == 2 and absf(float(together[0].clip.start) - (a_was + 4.0 * timeline.step_seconds())) < 1e-6 and
		absf(float(together[1].clip.start) - (b_was + 4.0 * timeline.step_seconds())) < 1e-6,
		"Shift-click chooses a second clip, and dragging one moves both together")
	await tap(KEY_DELETE)
	check(speaker_inst.clips.is_empty() and view.chosen_items().is_empty(), "Delete takes away every clip chosen")
	for undo in 3:
		timeline.undo()
	await command_tap(KEY_A)
	var every_clip := 0
	for each in main.instruments:
		every_clip += each.clips.size()
	await tap(KEY_U)
	var everything: Vector2 = timeline.span_of(view.chosen_items())
	check(speaker_inst.clips == before_edits and view.chosen_items().size() == every_clip and is_equal_approx(timeline.loop_start, everything.x) and
		is_equal_approx(timeline.loop_end, everything.y), "Cmd-A chooses every clip, and U loops round them all", "%d clips" % every_clip)
	view.chosen = []
	var midi: Dictionary = keys_inst.clips[0]
	var midi_end: float = float(midi.start) + float(midi.length)
	var note_step: float = float(midi.notes[0].step)
	timeline.trim_clip(keys_inst, 0, "end", float(midi.start) + note_step - 0.1)
	var cut_off: bool = float(midi.notes[0].step) >= float(midi.length)
	timeline.trim_clip(keys_inst, 0, "end", midi_end)
	check(cut_off and midi.notes.size() == 1 and is_equal_approx(float(midi.notes[0].step), note_step) and is_equal_approx(float(midi.length), midi_end - float(midi.start)),
		"a MIDI clip trimmed short keeps the notes it no longer shows, and drawn out again they are back")
	view.zoom = 6.0
	await tap(KEY_R)
	check(not edit.is_open(), "R closes it again")

	print("Insertion follows playback")
	timeline.locate(8.0)
	await tap(KEY_ENTER)
	check(is_equal_approx(timeline.playhead, 0.0), "Enter in the room puts the playhead back at the start too")
	await tap(KEY_N)
	await frames(2)
	check(main.settings.insertion_follows and main.hud._follow_chip.visible and main.hud._follow_chip.text == "FOLLOWS PLAYBACK",
		"N: insertion follows playback, which the screen shows")
	timeline.set_loop(false)
	timeline.start_playing()
	await seconds(0.6)
	await tap(KEY_SPACE)
	check(not timeline.playing and timeline.playhead > 1.5, "stopping then leaves the playhead where the music stopped", "step %.2f" % timeline.playhead)
	await tap(KEY_R)
	await tap(KEY_N)
	await frames(2)
	check(edit.is_open() and not main.settings.insertion_follows and not edit._follow.button_pressed,
		"N in the edit window switches it off again, as its Follow button shows")
	var played_from: float = timeline.playhead
	timeline.start_playing()
	await seconds(0.4)
	await tap(KEY_SPACE)
	check(is_equal_approx(timeline.playhead, played_from), "and stopping goes back to where playing started")
	await tap(KEY_R)
	await frames(2)
	check(not main.hud._follow_chip.visible, "and the screen no longer says it follows")
	var loop_was: bool = timeline.loop_on
	await tap(KEY_L)
	var room_flipped: bool = timeline.loop_on != loop_was
	await tap(KEY_L)
	check(room_flipped and timeline.loop_on == loop_was, "L in the room (away from a loop pedal) switches loop playback too")

	print("Count-in")
	main.settings.count_in_bars = 1
	timeline.locate(16.0)
	check(timeline.start_recording() == "", "recording starts with a count-in")
	await seconds(0.4)
	main.edit_window.open()
	await frames(3)
	check(timeline.counting_in() > 0 and edit._record.text.begins_with("●  Count ") and is_equal_approx(timeline.position(), 16.0) and
		main.speaker.clips.size() == 1, "the click counts a bar first, the edit window saying so, the music waiting at the playhead", edit._record.text)
	timeline.stop()
	await frames(6)
	check(not timeline.recording and main.speaker.clips.size() == 1 and keys_inst.clips.size() == 2 and is_equal_approx(timeline.playhead, 16.0),
		"stopped during the count-in, nothing is recorded")
	main.edit_window.close()
	main.settings.count_in_bars = 0
	timeline.locate(0.0)

	print("Loop recording")
	var loop_before := Vector2(timeline.loop_start, timeline.loop_end)
	timeline.set_loop(true, 16.0, 24.0)  # half a bar
	main.settings.loop_record = true
	var pass_seconds: float = 8.0 * timeline.step_seconds()
	check(timeline.start_recording() == "" and is_equal_approx(timeline.playhead, 16.0), "Loop Record starts from the loop's start")
	await seconds(pass_seconds * 1.2)
	main.audio.note_on(keys_inst.source_id, 67, 0.8)  # in the second pass
	await seconds(0.15)
	main.audio.note_off(keys_inst.source_id, 67)
	await frames(2)
	var loop_rec_text: String = main.hud._beat.text
	var wrapped_back: bool = timeline.position() < 24.0
	await seconds(pass_seconds * 2.3 - pass_seconds * 1.2 - 0.15)
	timeline.stop()
	for wait in 20:
		await frames(3)
		if not timeline._taking:
			break
	var stacked: Dictionary = main.speaker.clips.back() if not main.speaker.clips.is_empty() else {}
	var keys_stack: Dictionary = keys_inst.clips.back()
	check(loop_rec_text.contains("LOOP REC") and wrapped_back and stacked.get("takes", []).size() == 2 and int(stacked.get("take", 0)) == 2 and
		is_equal_approx(float(stacked.start), 16.0 * timeline.step_seconds()) and absf(float(stacked.length) - pass_seconds) < 0.01,
		"it goes round the loop as it records, and each whole pass is a take, stacked: the last one shown", loop_rec_text)
	check(int(keys_stack.get("take", 0)) == 2 and keys_stack.get("takes", []).size() == 2 and keys_stack.notes.size() == 1 and
		keys_stack.takes[0].notes.is_empty(), "the keys' takes too, the note played in the second pass in the second take")
	var stacked_at: int = main.speaker.clips.size() - 1
	view.show_takes(main.speaker, stacked_at, Vector2(300, 100))
	var take_items: int = view._takes_menu.item_count
	var second_checked: bool = view._takes_menu.is_item_checked(1)
	view._takes_menu.id_pressed.emit(1)
	view._takes_menu.hide()
	check(take_items == 4 and second_checked and int(main.speaker.clips.back().take) == 1 and main.speaker.clips.back().takes.size() == 2 and
		absf(timeline.clip_steps(main.speaker.clips.back()).y - 24.0) < 0.01,
		"right-click a clip for its takes, and choosing another shows it in the clip's place")

	print("Comping")
	timeline.grid = 2
	main.edit_window.open()
	await frames(2)
	view.show_takes(main.speaker, main.speaker.clips.size() - 1, Vector2(300, 100))
	view._takes_menu.id_pressed.emit(view.SHOW_TAKES)
	view._takes_menu.hide()
	var takes_row: int = view.tracks().find(main.speaker)
	view.scroll_y = clampf(view.row_top(takes_row) + view.scroll_y - view.RULER, 0.0, view._most_scroll())
	var take_two_y: float = view.take_top(takes_row, 1) + view.TAKE / 2.0
	var take_hint: String = view.hint_at(Vector2(view.x_of(19.0), take_two_y))
	check(main.speaker.takes_open and view.take_lanes(main.speaker) == 2 and is_equal_approx(view.height_of(main.speaker), view.ROW + 2 * view.TAKE) and
		take_hint.begins_with("Take 2: drag along it"), "the takes menu shows the takes under the track, a lane each, to comp from", take_hint)
	view.press(Vector2(view.x_of(18.0), take_two_y))
	view._on_drag(Vector2(view.x_of(22.0), take_two_y))
	view.release(Vector2(view.x_of(22.0), take_two_y))
	var comped: Array = main.speaker.clips.filter(func(c): return timeline.group_of(c) == timeline.group_of(stacked))
	comped.sort_custom(func(a, b): return float(a.start) < float(b.start))
	var comp_parts: Array = comped.map(func(c): return [int(c.take), snappedf(timeline.clip_steps(c).x, 0.01), snappedf(timeline.clip_steps(c).y, 0.01)])
	check(comp_parts == [[1, 16.0, 18.0], [2, 18.0, 22.0], [1, 22.0, 24.0]] and comped.all(func(c): return c.takes.size() == 2) and
		is_equal_approx(float(comped[0].get("xfade", 0.0)), timeline.COMP_XFADE) and is_equal_approx(float(comped[1].get("xfade", 0.0)), timeline.COMP_XFADE),
		"dragging along a take puts that part of it in the track, in place of what was there (a moment's crossfade at each join)", str(comp_parts))
	var take_one_y: float = view.take_top(takes_row, 0) + view.TAKE / 2.0
	view.press(Vector2(view.x_of(20.0), take_one_y))
	view.release(Vector2(view.x_of(20.0), take_one_y))
	var part_at_20: Array = main.speaker.clips.filter(func(c): return timeline.clip_steps(c).x <= 20.0 and timeline.clip_steps(c).y > 20.0)
	check(part_at_20.size() == 1 and int(part_at_20[0].take) == 1 and is_equal_approx(timeline.clip_steps(part_at_20[0]).x, 18.0),
		"clicking a take puts it in place of the part of the track over it")
	view.show_takes(main.speaker, main.speaker.clips.size() - 1, Vector2(300, 100))
	view._takes_menu.id_pressed.emit(view.SHOW_TAKES)
	view._takes_menu.hide()
	view.scroll_y = 0.0
	main.edit_window.close()
	timeline.grid = 4
	for undo in 4:
		timeline.undo()
	main.settings.loop_record = false
	timeline.set_loop(true, loop_before.x, loop_before.y)
	check(main.speaker.clips.size() == 1 and keys_inst.clips.size() == 2, "(the loop recording undone)")

	print("You in the room")
	main._sit_at("drums")
	await frames(5)
	var facing := Vector3(-sin(player.yaw), 0.0, -cos(player.yaw))
	var eyes_over_ears: Vector3 = player.camera.global_position - player.ear_position()
	var body_layer := 1 << (Avatar.LAYER - 1)
	var body_parts: Array = player.avatar.find_children("*", "MeshInstance3D", true, false)
	check(body_parts.size() > 20 and body_parts.all(func(m): return m.layers == body_layer) and player.camera.cull_mask & body_layer == 0 and
		main.mic_panel._eye.cull_mask & body_layer != 0 and player.fly_camera.cull_mask & body_layer != 0,
		"you have a body, on a layer of its own: a microphone's view and the free camera see it, your own eyes don't", "%d parts" % body_parts.size())
	check(absf(player.ear_position().y - 0.922 * 1.75) < 0.005 and absf(eyes_over_ears.dot(facing) - 0.049 * 1.75) < 0.005 and
		absf(eyes_over_ears.y - 0.0145 * 1.75) < 0.005 and player.listener_transform().origin.is_equal_approx(player.ear_position()),
		"1.75 m tall, you hear from the middle of your head, 1.61 m up, and see from 2.5 cm above and 8.5 cm in front of it",
		"ears %.3f m up; eyes %.3f m ahead, %.3f m above" % [player.ear_position().y, eyes_over_ears.dot(facing), eyes_over_ears.y])
	main.show_title()
	await frames(3)
	var avatar_button: Button = title.buttons.avatar
	await click(avatar_button.get_global_rect().get_center())
	await frames(2)
	var page = main.avatar_page
	var you_open: bool = page.is_open() and not title._ui.visible and avatar_button.text == "Avatar customization"
	page._height.value = 160.0
	page._name.text = "Drummer"
	page._name.text_changed.emit("Drummer")
	await frames(2)
	var height_said: String = page._height_value.text
	var tag: Label3D = player.avatar._tag
	check(you_open and main.settings.player_name == "Drummer" and tag.visible and tag.text == "Drummer" and tag.layers == body_layer and
		page._body._tag.text == "Drummer", "the title screen's Avatar customization page: your name, over your body where others see it", tag.text)
	# How your body looks, chosen there: its build, skin, hair and clothes, each a click, and your body in the room so.
	await click(page._builds.female.get_global_rect().get_center())
	await click(page._swatches.skin[6].get_global_rect().get_center())
	page._styles.hair.select(Avatar.HAIRS.keys().find("ponytail"))
	page._styles.hair.item_selected.emit(Avatar.HAIRS.keys().find("ponytail"))
	await click(page._swatches.hair_color[3].get_global_rect().get_center())
	page._styles.pants.select(Avatar.PANTS.keys().find("skirt"))
	page._styles.pants.item_selected.emit(Avatar.PANTS.keys().find("skirt"))
	await click(page._swatches.shirt_color[10].get_global_rect().get_center())
	await frames(2)
	var chosen: Dictionary = main.settings.appearance
	var shirt_mesh: MeshInstance3D = player.avatar.find_child("torso", true, false)
	var skin_mesh: MeshInstance3D = player.avatar.find_child("neck", true, false)
	check(chosen.body == "female" and chosen.skin == 6 and chosen.hair == "ponytail" and chosen.hair_color == 3 and chosen.pants == "skirt" and
		chosen.shirt_color == 10 and player.avatar.find_child("hair_ponytail", true, false) != null and player.avatar.find_child("skirt", true, false) != null and
		player.avatar.find_child("chest", true, false) != null and page._body.find_child("hair_ponytail", true, false) != null and
		(shirt_mesh.material_override as StandardMaterial3D).albedo_color.is_equal_approx(Avatar.CLOTHES[10]) and
		(skin_mesh.material_override as StandardMaterial3D).albedo_color.is_equal_approx(Avatar.SKINS[6]) and
		page._swatches.skin[6].get_theme_stylebox("normal").border_width_left == 2,
		"and how your body looks: a woman's build, darker skin, auburn hair in a ponytail, a red shirt and a skirt, there and in the room", str(chosen))
	await tap(KEY_ESCAPE)
	await frames(2)
	var settings_page_heightless: bool = not main.menu.get("_height_slider")
	title.enter()
	await seconds(1.0)
	var head_mesh: MeshInstance3D = player.avatar.find_child("head", true, false)
	check(is_equal_approx(player.height, 1.6) and is_equal_approx(main.settings.height, 1.6) and absf(player.ear_position().y - 0.922 * 1.6) < 0.005 and
		is_equal_approx((player._shape.shape as CapsuleShape3D).height, 1.6) and head_mesh != null and absf(head_mesh.position.y - 0.932 * 1.6) < 0.02 and
		height_said == "160 cm  ·  5′ 3″" and settings_page_heightless and not main.avatar_page.is_open() and not title.is_open(),
		"and your height there (not in the room's menu): your eyes, ears and body go with it",
		"%s; ears %.3f m up, its head %.3f, %.2f m tall" % [height_said, player.ear_position().y, head_mesh.position.y if head_mesh else -1.0, player.height])
	main.set_height(1.75)
	main.set_player_name("")
	main.set_appearance({})
	main._sit_at("drums")
	await frames(3)
	# The free camera: off from your eyes, flying the way it looks, through anything, your body staying put.
	var stood_at: Vector3 = player.global_position
	await tap(KEY_F)
	check(player.flying and player.fly_camera.current and player.fly_camera.global_position.distance_to(player.camera.global_position) < 0.01 and
		main.hud.hint_lines()[0].begins_with("Free Camera"), "F lets the free camera go, from your eyes; a card says its keys", " / ".join(main.hud.hint_lines()))
	var hold := func(code: int, held_for: float) -> void:
		var e := InputEventKey.new()  # (movement reads the keyboard's state)
		e.physical_keycode = code
		e.pressed = true
		Input.parse_input_event(e)
		await seconds(held_for)
		e = e.duplicate()
		e.pressed = false
		Input.parse_input_event(e)
		await frames(2)
	var flew_from: Vector3 = player.fly_camera.global_position
	await hold.call(KEY_W, 0.5)
	await hold.call(KEY_E, 0.4)
	var flown: Vector3 = player.fly_camera.global_position - flew_from
	check(flown.dot(facing) > 0.8 and flown.y > 0.6 and player.global_position.distance_to(stood_at) < 0.01 and player.target == null and
		player.listener_transform().origin.is_equal_approx(player.fly_camera.global_position) and player.seated_at == null and not player.playing,
		"it flies the way it looks (W) and up (E), your body standing where it was, the room heard from the camera as it goes",
		"%.2f m ahead, %.2f m up" % [flown.dot(facing), flown.y])
	main.set_free_camera_hears("you")
	check(player.listener_transform().origin.is_equal_approx(player.ear_position()) and main.menu._hears_option.get_item_text(0) == "The camera",
		"set to (under Sound in the settings), the room is heard from your ears instead")
	main.set_free_camera_hears("camera")
	await hold.call(KEY_W, 4.0)  # (into the drums, and on to the wall behind them)
	var half_room: Vector3 = main.room.size / 2.0
	var cam_at: Vector3 = player.fly_camera.global_position
	check(absf(cam_at.z) <= half_room.z - 0.099 and absf(cam_at.x) <= half_room.x - 0.099, "it goes through anything, but never out of the room",
		"%.2f m from the wall it flew at" % (half_room.z - absf(cam_at.z)))
	await tap(KEY_F)
	check(not player.flying and player.camera.current and player.global_position.distance_to(stood_at) < 0.01, "F again: back to your eyes, where you stood")
	await tap(KEY_F)
	await hold.call(KEY_A, 0.4)
	var put_at: Vector3 = player.fly_camera.global_position
	var shift_f := InputEventKey.new()
	shift_f.physical_keycode = KEY_F
	shift_f.keycode = KEY_F
	shift_f.shift_pressed = true
	shift_f.pressed = true
	self.view.push_input(shift_f)
	await frames(2)
	shift_f = shift_f.duplicate()
	shift_f.pressed = false
	self.view.push_input(shift_f)
	await frames(2)
	check(not player.flying and Vector2(player.global_position.x - put_at.x, player.global_position.z - put_at.z).length() < 0.05 and
		player.camera.current, "Shift-F puts you where the camera is, facing its way")
	# Walking, your body's feet step.
	main._sit_at("drums")
	await frames(3)
	var foot_l: MeshInstance3D = player.avatar.find_child("foot_l", true, false)
	var foot_r: MeshInstance3D = player.avatar.find_child("foot_r", true, false)
	var still_apart: float = absf(foot_l.position.z - foot_r.position.z)
	var w_key := InputEventKey.new()
	w_key.physical_keycode = KEY_S
	w_key.pressed = true
	Input.parse_input_event(w_key)
	var widest := 0.0
	var walked_until := Time.get_ticks_msec() + 700
	while Time.get_ticks_msec() < walked_until:
		await process_frame
		widest = maxf(widest, absf(foot_l.position.z - foot_r.position.z))
	w_key = w_key.duplicate()
	w_key.pressed = false
	Input.parse_input_event(w_key)
	await frames(2)
	check(still_apart < 0.02 and widest > 0.3, "standing, your feet are together; walking, they step", "%.2f m apart at most" % widest)

	print("Microphones")
	var drums_heard = main.find_instrument("drums")
	var mic = main.add_instrument("mic", Vector3(drums_heard.global_position.x + 2.0, 0.0, drums_heard.global_position.z + 1.0))
	main.mixer.open()
	await frames(3)
	var mic_strip: Dictionary = main.mixer._strip_for(mic)
	var mic_card: String = mic_strip.source.text if not mic_strip.is_empty() else ""
	main.mixer.close()
	check(mic != null and mic.is_mic and not mic.playable and not mic.is_live() and is_equal_approx(mic.global_position.y, 1.2) and mic_card == "FLAT · OMNI",
		"a microphone stands in the room on its stand, its capsule 1.2 m up: an audio track, its strip saying what it is", mic_card)
	# It can't be put inside an instrument: in an amp's cabinet it is moved out of it; but a kit is its drums' shells, so
	# a mic goes 4 cm over a snare, and into the kick (through its port).
	var combo = main.add_instrument("guitar_combo", Vector3(4.0, 0.0, -3.0))
	var kit = main.add_instrument("studio_drums", Vector3(-4.0, 0.0, -3.0))
	await frames(2)
	main.set_mic_spot(mic, combo.global_position.x, combo.global_position.z)
	main.set_mic_height(mic, 0.3)
	var in_combo: Vector3 = combo.global_transform.affine_inverse() * mic.global_position + Vector3(0, combo.source_height, 0)
	var outside_combo: bool = absf(in_combo.x) >= combo.footprint.x / 2.0 or absf(in_combo.z) >= combo.footprint.y / 2.0 or in_combo.y >= combo.top
	var kit_parts: Array = kit.parts_in_room()
	var over_snare: Vector3 = kit_parts[2].at + kit_parts[2].facing * 0.04
	main.set_mic_spot(mic, over_snare.x, over_snare.z)
	main.set_mic_height(mic, over_snare.y)
	var stayed_over_snare: bool = mic.global_position.is_equal_approx(over_snare)
	var in_kick: Vector3 = kit_parts[12].at + kit_parts[12].facing * 0.1
	main.set_mic_height(mic, in_kick.y)  # (down first, under the snare: across at its height would go through the rack tom)
	main.set_mic_spot(mic, in_kick.x, in_kick.z)
	check(outside_combo and stayed_over_snare and mic.global_position.is_equal_approx(in_kick),
		"a microphone can't be put inside an amp (it is moved just outside it), but goes 4 cm over a snare, and into the kick through its port",
		"%s from the amp's middle" % str(in_combo))
	# A kit miked up in one go, from its track's menu: each mic named, on (or in) its drum, pointed at it, its gain set;
	# the bottom snare mic in reverse polarity; all in a folder of their own, their inputs off.
	var kit_menu := PopupMenu.new()
	main.add_child(kit_menu)
	TrackMenu.add_items(kit_menu, main, kit, PopupMenu.new())
	var offers_setups: bool = range(KitMics.ORDER.size()).all(func(i): return kit_menu.get_item_index(TrackMenu.MIC_KIT + i) >= 0)
	kit_menu.queue_free()
	var before_miking: int = main.instruments.size()
	var folders_before: int = main.folders.size()
	TrackMenu.chosen(main, kit, TrackMenu.MIC_KIT)
	for wait in 60:  # (one a frame, then their folder)
		if main.folders.size() > folders_before:
			break
		await frames(1)
	var kit_mics: Array = main.instruments.slice(before_miking)
	var by_name := {}
	for m in kit_mics:
		by_name[m.display_name] = m
	var kit_folder = main.folder_of(kit_mics[0]) if not kit_mics.is_empty() else null
	var kit_lift := Vector3(0, kit.source_height, 0)
	var in_its_kick := func(m) -> bool:  # (between its two heads, in the model)
		var local: Vector3 = kit.global_transform.affine_inverse() * m.global_position + kit_lift
		return local.z < Models.KIT_KICK.at.z + Models.KIT_KICK.depth / 2.0 and local.z > Models.KIT_KICK.at.z - Models.KIT_KICK.depth / 2.0 and \
			Vector2(local.x - Models.KIT_KICK.at.x, local.y - Models.KIT_KICK.at.y).length() < Models.KIT_KICK.radius
	check(offers_setups and kit_mics.size() >= 9 and kit_mics.all(func(m): return m.is_mic and not m.input_on and main.folder_of(m) == kit_folder) and
		kit_folder != null and kit_folder.display_name == "%s Mics" % kit.display_name and
		["Kick In", "Kick Out", "Snare Top", "Snare Bottom", "Rack Tom", "Floor Tom", "Hi-Hat", "OH L", "OH R"].all(func(n): return by_name.has(n)) and
		by_name["Kick In"].mic_model == "kick" and by_name["Snare Top"].mic_model == "dynamic" and by_name["OH L"].mic_model == "pencil" and
		in_its_kick.call(by_name["Kick In"]) and not in_its_kick.call(by_name["Kick Out"]) and
		kit_mics.all(func(m): return kit.push_out(m.global_position).is_equal_approx(m.global_position)) and
		kit_mics.all(func(m): return m.mic_inverted == (m.display_name == "Snare Bottom")) and
		by_name["OH L"].pan < -0.9 and by_name["OH R"].pan > 0.9 and by_name["Hi-Hat"].pan < -0.5 and by_name["Floor Tom"].pan > 0.5 and
		by_name["Hi-Hat"].mic_gain_db < by_name["OH L"].mic_gain_db - 6.0,  # (the same model: the closer, the less gain)
		"a kit's track menu mics it up in one go: kick in and out, snare top and bottom (inverted), toms, hi-hat, overheads (and room mics, if there's space), in a folder",
		"%d mics: %s" % [kit_mics.size(), ", ".join(kit_mics.map(func(m): return "%s %+.0f dB%s" % [m.display_name, m.mic_gain_db, " Ø" if m.mic_inverted else ""]))])
	var snare_mic = by_name.get("Snare Top")
	var snare_rows: Array = main.mic_panel.distances(snare_mic, main.instruments) if snare_mic != null else []
	var kit_row: int = snare_rows.map(func(r): return r.name).find(kit.display_name)
	var pointed: Dictionary = main.mic_panel.on_axis(snare_mic, main.instruments) if snare_mic != null else {}
	check(kit_row >= 0 and snare_rows[kit_row].get("pieces", false) and snare_rows[kit_row + 1].name == "Snare" and
		snare_rows.filter(func(r): return r.get("of", "") == kit.display_name).size() == Models.KIT_PIECES.size() and
		pointed.get("name", "") == "Snare" and pointed.get("of", "") == kit.display_name,
		"a mic's distances list a kit drum by drum (the snare's own mic, the snare nearest), so its bleed can be read off; and it points at the snare",
		"; ".join(snare_rows.slice(maxi(kit_row, 0), maxi(kit_row, 0) + 4).map(func(r): return "%s %.2f m" % [r.name, r.metres])))
	var own_pieces := {"Kick In": "Kick", "Kick Out": "Kick", "Snare Top": "Snare", "Snare Bottom": "Snare", "Rack Tom": "Rack tom",
		"Floor Tom": "Floor tom", "Hi-Hat": "Hi-hat"}
	var nearest_pieces := {}
	for close_name in own_pieces:
		var rows: Array = main.mic_panel.distances(by_name[close_name], main.instruments).filter(func(r): return r.get("of", "") == kit.display_name)
		nearest_pieces[close_name] = rows[0].name if not rows.is_empty() else ""
	check(own_pieces.keys().all(func(n): return nearest_pieces[n] == own_pieces[n]), "each close mic is nearest its own drum", str(nearest_pieces))
	var under_mic = by_name.get("Snare Bottom")
	var mic_menu := PopupMenu.new()
	main.add_child(mic_menu)
	TrackMenu.add_items(mic_menu, main, under_mic, PopupMenu.new())
	var shows_turned: bool = mic_menu.get_item_index(TrackMenu.POLARITY) >= 0 and mic_menu.is_item_checked(mic_menu.get_item_index(TrackMenu.POLARITY))
	mic_menu.queue_free()
	var kept_turned: bool = main.library.instrument_settings(under_mic).get("mic_inverted", false)
	TrackMenu.chosen(main, under_mic, TrackMenu.POLARITY)
	check(shows_turned and kept_turned and not under_mic.mic_inverted and not main.library.instrument_settings(under_mic).has("mic_inverted"),
		"a mic's polarity is in its track's menu (Ø), ticked while it is inverted, and kept with the room")
	main.remove_folder(kit_folder)
	for m in kit_mics:
		main.remove_instrument(m)
	main.remove_instrument(combo)
	main.remove_instrument(kit)
	main.set_mic_spot(mic, drums_heard.global_position.x + 2.0, drums_heard.global_position.z + 1.0)
	main.set_mic_height(mic, 1.2)
	await frames(2)
	var mp = main.mic_panel
	mp.open(mic)
	await frames(2)
	mp._x.value = drums_heard.global_position.x + 1.5
	mp._z.value = drums_heard.global_position.z
	mp._height.value = 0.6
	mp._aim_at.item_selected.emit(mp._aim_choices.find(drums_heard) + 1)
	await frames(2)
	var points: Vector3 = Vector3(sin(mic.rotation.y) * cos(deg_to_rad(mic.mic_tilt)), -sin(deg_to_rad(mic.mic_tilt)), cos(mic.rotation.y) * cos(deg_to_rad(mic.mic_tilt)))
	var toward: Vector3 = (drums_heard.global_position - mic.global_position).normalized()
	var from_it: Array = mp.distances(mic, main.instruments)
	check(is_equal_approx(mic.global_position.x, drums_heard.global_position.x + 1.5) and is_equal_approx(mic.source_height, 0.6) and
		is_equal_approx(mic.global_position.y, 0.6) and points.dot(toward) > 0.999 and from_it[0].name == drums_heard.display_name and
		absf(from_it[0].ms - 1000.0 * from_it[0].metres / 343.0) < 0.01 and mp.distances_text().begins_with(drums_heard.display_name),
		"its panel puts it to the centimetre, its capsule as high as wanted, pointing straight at the drums; and says how far each instrument is, and how late it is heard",
		mp.distances_text().get_slice("\n", 0))
	mp._gain.value = 6.0
	check(is_equal_approx(mic.mic_gain_db, 6.0), "and its gain, before it records")
	check(mp.guide_text() == "W A S D move, R F height, drag aim, wheel closer or further, Shift fine, V from its capsule, P close" and mp._guide.is_visible_in_tree(),
		"the view shows its keys in the corner, as they lie on the keyboard: W A S D to move it, R and F for its height", mp.guide_text())
	await _check_mic_views(mp, mic)
	await seconds(0.8)  # (a pause: what comes next is a move of its own)
	var mic_spot: Vector3 = mic.global_position
	var raise := InputEventKey.new()
	raise.physical_keycode = KEY_R
	raise.keycode = KEY_R
	raise.pressed = true
	Input.parse_input_event(raise)
	await seconds(0.4)
	raise.pressed = false
	Input.parse_input_event(raise)
	await frames(2)
	var raised: float = mic.source_height
	await command_tap(KEY_Z)
	var put_back: bool = is_equal_approx(mic.source_height, 0.6) and mic.global_position.is_equal_approx(mic_spot)
	await command_tap(KEY_X)
	check(raised > 0.65 and put_back and is_equal_approx(mic.source_height, raised),
		"R held raises it; Cmd-Z puts it back (moves have an undo of their own, in the room), and Cmd-X raises it again", "%.2f m raised" % raised)
	await command_tap(KEY_Z)
	await command_tap(KEY_L)
	var x_before: float = mic.global_position.x
	mp._x.value = x_before + 0.5
	await frames(2)
	check(mic.locked and mic.lock_shown() and mp.guide_text().begins_with("Locked in place") and not mp._x.editable and
		is_equal_approx(mic.global_position.x, x_before), "Cmd-L locks it in place: a padlock over its name, its place can't be changed, and the view says so",
		mp.guide_text())
	await command_tap(KEY_L)
	check(not mic.locked and not mic.lock_shown() and mp._x.editable, "Cmd-L again unlocks it")
	mp.close()
	main.set_input(mic, true)
	main.set_soloed(mic, true)
	main.set_pre_fader_meters(true)
	mic.peak_hold = 0.0
	main.master_peak_hold = 0.0
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.8)
	timeline.stop()
	check(mic.peak_hold > 0.001 and main.master_peak_hold > 0.001 and main.silenced.has(drums_heard),
		"its input on and soloed, what it hears is heard: the drums through it (a solo takes them out of the mix, not out of the room)",
		"%.0f dBFS" % linear_to_db(maxf(mic.peak_hold, 1e-9)))
	main.set_soloed(mic, false)
	main.set_input(mic, false)
	timeline.set_armed(mic, true)
	timeline.locate(0.0)
	var mic_record: String = timeline.start_recording()
	await seconds(0.8)
	timeline.stop()
	for wait in 20:
		await frames(3)
		if not timeline._taking:
			break
	var mic_clip: Dictionary = mic.clips.back() if not mic.clips.is_empty() else {}
	check(mic_record == "" and mic_clip.get("kind", "") == "audio" and FileAccess.file_exists(timeline.file_path(mic_clip)) and
		absf(float(mic_clip.get("start", -1.0))) < 0.05,
		"armed, it records what it hears to an audio clip, from where it started (no input latency to take off)", mic_record)
	timeline.set_armed(mic, false)
	var mic_entry: Array = main.library.room_data().instruments.filter(func(e): return e.kind == "mic")
	check(mic_entry.size() == 1 and is_equal_approx(float(mic_entry[0].height), 0.6) and is_equal_approx(float(mic_entry[0].tilt), mic.mic_tilt) and
		is_equal_approx(float(mic_entry[0].settings.mic_gain_db), 6.0), "it is kept with the room: where it stands, how high, how it points, and its gain")
	timeline.undo()

	print("Recording an amp: what it plays, and its DI")
	var rec_amp = main.add_instrument("guitar_combo", Vector3(3.0, 0.0, -2.0))
	await frames(2)
	var amp_menu := PopupMenu.new()
	TrackMenu.add_items(amp_menu, main, rec_amp, PopupMenu.new())
	var di_item: int = amp_menu.get_item_index(TrackMenu.KEEP_DI)
	var reamp_item: int = amp_menu.get_item_index(TrackMenu.REAMP)
	check(di_item >= 0 and not amp_menu.is_item_checked(di_item) and reamp_item >= 0 and amp_menu.is_item_disabled(reamp_item),
		"an amp's track menu offers Record the DI too (off to begin with), and Reamp, not yet: none of its clips has a DI")
	amp_menu.free()
	timeline.set_armed(rec_amp, true)
	timeline.locate(0.0)
	var plain_record: String = timeline.start_recording()
	await seconds(0.5)
	timeline.stop()
	for wait in 20:
		await frames(3)
		if not timeline._taking:
			break
	var plain_clip: Dictionary = rec_amp.clips.back() if not rec_amp.clips.is_empty() else {}
	check(plain_record == "" and plain_clip.get("amped", false) and not plain_clip.has("di") and FileAccess.file_exists(timeline.file_path(plain_clip)) and
		timeline.engine_clips(rec_amp).all(func(c): return c.direct), "armed, an amp records what it plays, played back as it was; no DI unless asked for", plain_record)
	TrackMenu.chosen(main, rec_amp, TrackMenu.KEEP_DI)
	timeline.locate(16.0)
	var di_record: String = timeline.start_recording()
	await seconds(0.5)
	timeline.stop()
	for wait in 20:
		await frames(3)
		if not timeline._taking:
			break
	var di_clip: Dictionary = rec_amp.clips.back() if rec_amp.clips.size() == 2 else {}
	var di_file: String = timeline.di_path(di_clip)
	check(rec_amp.keep_di and di_record == "" and di_clip.get("amped", false) and di_file.ends_with(str(di_clip.get("file", "-")).get_file().get_basename() + "_DI.wav") and
		FileAccess.file_exists(di_file), "with Record the DI too, its DI is kept beside it, named after it", di_file)
	TrackMenu.chosen(main, rec_amp, TrackMenu.REAMP)
	var reamped_clips: Array = timeline.engine_clips(rec_amp)
	var amp_entry: Array = main.library.room_data().instruments.filter(func(e): return bool(e.get("reamp", false)))
	check(rec_amp.reamp and reamped_clips.size() == 2 and reamped_clips[0].direct and reamped_clips[0].path == timeline.file_path(plain_clip) and
		not reamped_clips[1].direct and reamped_clips[1].path == di_file and amp_entry.size() == 1 and bool(amp_entry[0].get("keep_di", false)),
		"Reamp plays the DI through the amp where a clip has one (the other as it was), and the room keeps both choices")
	timeline.set_armed(rec_amp, false)
	timeline.undo()  # (its two recordings: the edits after this one undo what they did before)
	timeline.undo()
	main.remove_instrument(rec_amp)
	# In the room: locked, an instrument can't be picked up; carried and put down, Cmd-Z puts it back.
	var bells_moved = main.find_instrument("bells")
	main._sit_at("bells")
	await frames(3)
	var bells_spot: Vector3 = bells_moved.global_position
	var faced_bells: bool = player.target == bells_moved
	await command_tap(KEY_L)
	var locked_card: Array = main.hud.hint_lines()
	await tap(KEY_G)
	var lock_refused: bool = player.carried == null
	await command_tap(KEY_L)
	await tap(KEY_G)
	var bells_lifted: bool = player.carried == bells_moved
	player.place(player.global_position + Vector3(1.5, 0.0, 0.0), 0.0)
	await frames(3)
	await tap(KEY_G)
	var moved_to: Vector3 = bells_moved.global_position
	await command_tap(KEY_Z)
	check(faced_bells and locked_card.has(cmd + "L Unlock") and not locked_card.has("G Carry") and lock_refused and bells_lifted and
		moved_to.distance_to(bells_spot) > 0.5 and bells_moved.global_position.is_equal_approx(bells_spot),
		"facing it, Cmd-L locks it (its card offers to unlock it, not to carry it) and G won't pick it up; unlocked, carried off and put down, Cmd-Z puts it back",
		"%s; refused %s, lifted %s, moved %.2f m, back %s" % [" / ".join(locked_card), lock_refused, bells_lifted, moved_to.distance_to(bells_spot),
		bells_moved.global_position.is_equal_approx(bells_spot)])
	check(main.library.room_data().instruments.all(func(e): return not e.get("locked", false)), "and nothing is kept locked that isn't")

	print("Microphone models, pans and stereo pairs")
	mp.open(mic)
	await frames(2)
	var model_ids: Array = main.mic_models().map(func(m): return m.id)
	mp._model.item_selected.emit(model_ids.find("dynamic"))
	await frames(2)
	var dynamic_patterns: int = mp._pattern.item_count
	var dynamic_disabled: bool = mp._pattern.disabled
	mp._model.item_selected.emit(model_ids.find("condenser"))
	await frames(2)
	var condenser_patterns: int = mp._pattern.item_count
	mp._pattern.item_selected.emit(mp._patterns_shown.find("figure8"))
	await frames(2)
	check(model_ids.size() == 6 and dynamic_patterns == 1 and dynamic_disabled and condenser_patterns == 3 and mic.mic_model == "condenser" and
		main.mic_pattern_of(mic) == "figure8" and mic.display_name.begins_with("Condenser Mic") and mp._graph.model == "condenser",
		"its panel switches its model (a dynamic is cardioid only; a large condenser cardioid, omni or figure-8), its name following, its response and pattern drawn",
		mic.display_name)
	mp.close()
	main.mixer.open()
	await frames(3)
	var panned_strip: Dictionary = main.mixer._strip_for(mic)
	panned_strip.pan.value_changed.emit(-0.5)
	await frames(2)
	check(is_equal_approx(mic.pan, -0.5) and is_equal_approx(panned_strip.pan.value, -0.5) and panned_strip.source.text == "LDC · FIG-8" and
		panned_strip.room.is_empty(), "its track's pan, on its strip (a microphone has no level in the room: it makes no sound there)", panned_strip.source.text)
	main.mixer.close()
	var settings_kept: Dictionary = main.library.instrument_settings(mic)
	check(settings_kept.get("mic_model") == "condenser" and settings_kept.get("mic_pattern") == "figure8" and is_equal_approx(float(settings_kept.get("pan", 0.0)), -0.5),
		"its model, pattern and pan are kept with it")
	main.remove_instrument(mic)
	await frames(2)
	var tracks_before: int = main.track_order().size()
	var stereo = main.add_instrument("mic_pair", Vector3(0.0, 0.0, 1.0))
	main.set_pair_technique(stereo, "xy")
	await frames(3)
	var xy_capsules: Array = stereo.mic_capsules()
	check(stereo != null and stereo.is_stereo_mic and stereo.pair_technique == "xy" and stereo.mic_model == "pencil" and main.mic_pattern_of(stereo) == "cardioid" and
		main.track_order().size() == tracks_before + 1 and xy_capsules[0].at.is_equal_approx(xy_capsules[1].at) and
		is_equal_approx(rad_to_deg(xy_capsules[0].turn - xy_capsules[1].turn), 90.0),
		"a stereo pair is one stereo track: two pencil cardioids at one point, 90° apart (XY)")
	mp.open(stereo)
	await frames(2)
	var pair_row_shown: bool = mp._pair_row.visible
	var pattern_locked: bool = mp._pattern.disabled
	mp._technique.item_selected.emit(main.Catalog.MIC_PAIR_ORDER.find("ab"))
	await frames(2)
	var ab_apart: float = stereo.mic_capsules()[0].at.distance_to(stereo.mic_capsules()[1].at)
	var ab_omni: bool = main.mic_pattern_of(stereo) == "omni"
	mp._spacing.value = 1.0
	await frames(2)
	var spaced: float = stereo.mic_capsules()[0].at.distance_to(stereo.mic_capsules()[1].at)
	check(pair_row_shown and pattern_locked and ab_omni and absf(ab_apart - 0.6) < 0.001 and absf(spaced - 1.0) < 0.001 and
		stereo.mic_capsules()[0].at.x > 0.0, "its panel sets it up as a spaced pair of omnis, as far apart as wanted (the left one on its left)",
		"%.2f m apart" % spaced)
	mp._technique.item_selected.emit(main.Catalog.MIC_PAIR_ORDER.find("blumlein"))
	await frames(2)
	check(stereo.mic_model == "ribbon" and main.mic_pattern_of(stereo) == "figure8", "Blumlein: two figure-8s (ribbons: the pencils have no figure-8)")
	mp._technique.item_selected.emit(main.Catalog.MIC_PAIR_ORDER.find("ms"))
	await frames(2)
	var ms_turns: Array = stereo.mic_capsules().map(func(c): return roundi(rad_to_deg(c.turn)))
	var ms_unlocked: bool = not mp._pattern.disabled and mp._width.visible
	mp._width.value = 50.0
	mp._pattern.item_selected.emit(mp._patterns_shown.find("omni"))
	await frames(2)
	check(ms_turns == [0, 90] and stereo.mic_capsules()[1].model == "condenser" and ms_unlocked and is_equal_approx(stereo.ms_width, 0.5) and
		main.mic_pattern_of(stereo) == "omni", "mid-side: a mid facing ahead (its pattern free: an omni here) and a figure-8 across it, as wide as set",
		str(ms_turns))
	mp.close()
	main.mixer.open()
	await frames(3)
	var stereo_strip: Dictionary = main.mixer._strip_for(stereo)
	check(stereo_strip.small.text == "STEREO MIC" and stereo_strip.source.text.ends_with("· M/S"), "its strip says what it is", stereo_strip.source.text)
	check(not stereo_strip.pan.visible and stereo_strip.pans.left.is_visible_in_tree() and stereo_strip.pans.right.is_visible_in_tree() and
		stereo_strip.pans.left.value == -1.0 and stereo_strip.pans.right.value == 1.0,
		"it has two pans, as a stereo track has: its left side hard left, its right hard right")
	stereo_strip.pans.right.value_changed.emit(0.5)
	await frames(2)
	check(is_equal_approx(stereo.pan_right, 0.5) and is_equal_approx(stereo.pan_left, -1.0) and stereo_strip.pans.right.value == 0.5,
		"turning its right side's pan moves only that side", "%.2f, %.2f" % [stereo.pan_left, stereo.pan_right])
	main.mixer.close()
	timeline.set_armed(stereo, true)
	timeline.locate(0.0)
	var stereo_record: String = timeline.start_recording()
	await seconds(0.6)
	timeline.stop()
	for wait in 20:
		await frames(3)
		if not timeline._taking:
			break
	var stereo_clip: Dictionary = stereo.clips.back() if not stereo.clips.is_empty() else {}
	var channels := 0
	if not stereo_clip.is_empty():
		var stereo_file := FileAccess.open(timeline.file_path(stereo_clip), FileAccess.READ)
		if stereo_file != null:
			stereo_file.seek(22)
			channels = stereo_file.get_16()
	check(stereo_record == "" and channels == 2, "armed, it records one stereo file", "%d channels" % channels)
	timeline.set_armed(stereo, false)
	timeline.undo()
	var stereo_entry: Array = main.library.room_data().instruments.filter(func(e): return e.kind == "mic_pair")
	check(stereo_entry.size() == 1 and stereo_entry[0].stereo.technique == "ms" and is_equal_approx(float(stereo_entry[0].stereo.width), 0.5),
		"it is kept with the room, set up as it is")
	check(stereo_entry[0].pan_left == -1.0 and stereo_entry[0].pan_right == 0.5, "and its two pans", str([stereo_entry[0].pan_left, stereo_entry[0].pan_right]))
	stereo.automation["pan_left"] = [[0.0, -1.0], [16.0, 1.0]]
	stereo.lanes = ["pan_left"]
	timeline.sync(stereo)
	timeline.locate(12.0)
	await frames(3)
	check(main.automation.params_for(stereo).has("pan_left") and main.automation.params_for(stereo).has("pan_right") and not main.automation.params_for(stereo).has("pan") and
		is_equal_approx(stereo.pan_left, 0.5) and main.automation.value_text(stereo, "pan_left", 0.5) == "50>" and main.automation.name_of(stereo, "pan_left") == "Pan left",
		"a stereo mic's two pans can be automated, each: stopped, it is where its lane has it", "%.2f" % stereo.pan_left)
	var old_room := {"kind": "mic_pair", "pan": 0.5, "automation": {"pan": [[0.0, -0.5]]}, "lanes": ["volume", "pan"]}
	stereo.automation = old_room.automation.duplicate(true)
	stereo.lanes = old_room.lanes.duplicate()
	main.library._set_pans(stereo, old_room)
	main.library._pans_from_balance(stereo)
	check(is_equal_approx(stereo.pan_left, 0.0) and is_equal_approx(stereo.pan_right, 1.0) and stereo.lanes == ["volume", "pan_left", "pan_right"] and
		stereo.automation.pan_right[0][1] == 0.0 and stereo.automation.pan_left[0][1] == -1.0 and not stereo.automation.has("pan"),
		"a room kept with a stereo mic's balance has its two pans where the balance put its sides", str(stereo.automation))
	main.set_pans(stereo, -1.0, 1.0)
	stereo.lanes = ["volume"]
	stereo.automation = {}
	timeline.locate(0.0)
	mp.open(stereo)
	await frames(2)
	check(mp._about.text.contains("self-noise"), "its panel says how much noise it makes (its own, and its preamp's)", mp._about.text.get_slice("  ", 1))
	mp.close()
	main.remove_instrument(stereo)
	await frames(2)

	print("The MIDI editor")
	timeline.grid = 1
	main.edit_window.open()
	await frames(2)
	var clip_for_notes: Dictionary = keys_inst.clips[0]
	var editor_notes_before: int = clip_for_notes.notes.size()
	var double_click := InputEventMouseButton.new()
	double_click.button_index = MOUSE_BUTTON_LEFT
	double_click.pressed = true
	double_click.double_click = true
	double_click.position = Vector2(view.x_of((timeline.clip_steps(clip_for_notes).x + timeline.clip_steps(clip_for_notes).y) / 2.0),
		view.row_top(view.tracks().find(keys_inst)) + 30)
	view._on_button(double_click)
	await frames(4)
	var ed = edit.notes
	check(edit.editing_notes() and ed.inst == keys_inst and edit._notes_bar.visible and not view.visible and ed.zoom > 6.0,
		"double-click a MIDI clip and its notes open in the MIDI editor, the clip across it")
	var note_place := Vector2(ed.x_of(2.0) + 2.0, ed.y_of(72) + 5.0)
	var place_zone: String = ed.zone_at(note_place).get("zone", "")
	ed.press(note_place)
	ed.drag(Vector2(ed.x_of(6.0), ed.y_of(72) + 5.0))
	ed.release(Vector2(ed.x_of(6.0), ed.y_of(72) + 5.0))
	var added_note: Dictionary = ed.clip.notes.back()
	check(place_zone == "grid" and ed.clip.notes.size() == editor_notes_before + 1 and int(added_note.note) == 72 and is_equal_approx(float(added_note.step), 2.0) and
		is_equal_approx(float(added_note.length), 4.0), "click an empty place to add a note there (drag as you add it to make it longer)", str(added_note))
	ed.press(Vector2(ed.x_of(3.0), ed.y_of(72) + 5.0))
	ed.drag(Vector2(ed.x_of(4.0), ed.y_of(74) + 5.0))
	ed.release(Vector2(ed.x_of(4.0), ed.y_of(74) + 5.0))
	check(int(added_note.note) == 74 and is_equal_approx(float(added_note.step), 3.0), "drag a note along and up to move it", str(added_note))
	var note_stalk := Vector2(ed.x_of(3.0), ed.lane_top() + 20.0)
	var stalk_zone: String = ed.zone_at(note_stalk).get("zone", "")
	ed.press(note_stalk)
	ed.drag(note_stalk + Vector2(0, 25))
	ed.release(note_stalk + Vector2(0, 25))
	check(stalk_zone == "velocity" and absf(float(added_note.velocity) - 0.3) < 0.01, "and its stalk along the foot down for a softer note", "%.2f" % float(added_note.velocity))
	var heard_in_track: bool = timeline.engine_clips(keys_inst).is_empty()  # (MIDI: sent as notes)
	await tap(KEY_DELETE)
	check(ed.clip.notes.size() == editor_notes_before and heard_in_track, "Delete takes the chosen note away")
	await tap(KEY_ESCAPE)
	check(edit.is_open() and not edit.editing_notes() and view.visible, "Esc goes back to the tracks")
	for undo in 4:
		timeline.undo()
	check(keys_inst.clips[0].notes.size() == editor_notes_before, "(and the edits undo)")
	timeline.grid = 4
	main.edit_window.close()
	timeline.set_loop(true)

	print("Pre-roll, punching in and out, post-roll")
	var tempo_was: float = main.tempo
	main.set_tempo(200.0)  # (a bar 1.2 seconds, to get through it quickly)
	var punch_loop := Vector2(timeline.loop_start, timeline.loop_end)
	timeline.set_loop(false, 16.0, 20.0)
	main.settings.preroll_bars = 1
	main.settings.postroll_bars = 1
	main.settings.punch = true
	var punch_clips: int = main.speaker.clips.size()
	check(timeline.start_recording() == "" and is_equal_approx(timeline.playhead, 16.0) and is_equal_approx(timeline.punch_out, 20.0),
		"with punching on, recording is from the range on the ruler: in at its start, out at its end")
	await seconds(0.5)
	var preroll_phase: String = timeline.phase()
	var preroll_text: String = main.hud._beat.text
	var preroll_at: float = audio.get_timeline_position()
	await seconds(1.0)
	var punch_phase: String = timeline.phase()
	await seconds(0.6)
	var postroll_phase: String = timeline.phase()
	for wait in 40:
		await frames(3)
		if not timeline.playing and not timeline._taking:
			break
	var punched_take: Dictionary = main.speaker.clips.back() if main.speaker.clips.size() > punch_clips else {}
	var take_end: float = float(punched_take.get("start", 0.0)) + float(punched_take.get("length", 0.0))
	check(preroll_phase == "pre-roll" and preroll_text.contains("PRE-ROLL") and preroll_at < 16.0 and preroll_at > 1.0 and punch_phase == "recording" and
		postroll_phase == "post-roll", "a bar of pre-roll plays first, then it records, then a bar of post-roll", "%s, %s, %s" % [preroll_phase, punch_phase, postroll_phase])
	check(not timeline.recording and not timeline.playing and is_equal_approx(timeline.playhead, 16.0) and not punched_take.is_empty() and
		absf(take_end - 20.0 * timeline.step_seconds()) < 0.02 and absf(float(punched_take.length) - 4.0 * timeline.step_seconds()) < 0.03,
		"after the post-roll it stops of itself, and the take is just the range punched", "%.3f s long" % float(punched_take.get("length", 0.0)))
	timeline.undo()
	main.settings.punch = false
	main.settings.postroll_bars = 0
	timeline.locate(32.0)
	timeline.start_playing()
	await seconds(0.25)
	var played_from_preroll: float = audio.get_timeline_position()
	timeline.stop()
	check(played_from_preroll < 24.0 and played_from_preroll > 16.0 and is_equal_approx(timeline.playhead, 32.0),
		"with a pre-roll, playing starts a bar early too, and stopping goes back to the playhead", "%.1f" % played_from_preroll)
	main.settings.preroll_bars = 0
	main.set_tempo(tempo_was)
	timeline.set_loop(true, punch_loop.x, punch_loop.y)
	timeline.locate(0.0)
	check(main.speaker.clips.size() == punch_clips, "(the punched take undone)")

	print("Tracks and folders")
	main.rename_track(keys_inst, "Rhodes")
	main.set_track_color(keys_inst, main.TRACK_COLORS[8][1])
	await frames(2)
	check(keys_inst.display_name == "Rhodes" and keys_inst.named and keys_inst._label.text.begins_with("Rhodes") and keys_inst.color == main.TRACK_COLORS[8][1] and
		keys_inst.model_color != keys_inst.color, "a track can be renamed and given a colour: its name over it in the room too, its paint left as it was")
	main.edit_window.open()
	await frames(2)
	var folder_drums = main.find_instrument("drums")
	var folder_bass = main.find_instrument("bass")
	view.press(Vector2(40, view.row_top(view.tracks().find(folder_drums)) + 10))
	view.press(Vector2(40, view.row_top(view.tracks().find(folder_bass)) + 10), false, true)  # Shift: those between too
	var chosen_range: Array = main.chosen_tracks.duplicate()
	view.press(Vector2(40, view.row_top(view.tracks().find(folder_bass)) + 10), false, false, true)  # Cmd: one fewer
	check(chosen_range.has(folder_drums) and chosen_range.has(folder_bass) and not main.chosen_tracks.has(folder_bass) and main.chosen_tracks.has(folder_drums),
		"clicking a track's name chooses it, Shift-click those between, Cmd-click one more or one fewer")
	main.chosen_tracks = [folder_drums, folder_bass]
	await command_tap(KEY_G)
	var the_folder = main.folders[0] if not main.folders.is_empty() else null
	check(the_folder != null and the_folder.members == [folder_drums, folder_bass] and main.chosen_tracks == [the_folder] and view.tracks().find(the_folder) == view.tracks().find(folder_drums) - 1 and
		main.instruments.find(folder_bass) == main.instruments.find(folder_drums) + 1, "Cmd-G puts the chosen tracks in a new folder, its row over theirs",
		"%s" % [the_folder.display_name if the_folder != null else "no folder"])
	timeline.start_playing()
	await seconds(0.6)
	var folder_heard: float = the_folder.peak_hold if the_folder != null else 0.0
	main.set_muted(the_folder, true)
	await seconds(0.2)
	var muted_drums: float = audio.get_source_level(folder_drums.source_id)
	main.set_muted(the_folder, false)
	timeline.stop()
	check(folder_heard > 0.001 and muted_drums < 1e-5 and not folder_drums.muted, "its tracks play into it (its meter reads them), and muting it silences them",
		"%.0f dBFS" % linear_to_db(maxf(folder_heard, 1e-9)))
	the_folder.open = false
	var hidden: bool = not view.tracks().has(folder_drums) and view.tracks().has(the_folder)
	view.press(Vector2(14, view.row_top(view.tracks().find(the_folder)) + 10))  # its arrow
	check(hidden and the_folder.open and view.tracks().has(folder_drums), "its arrow hides its tracks in the edit window and shows them again")
	main.mixer.open()
	await frames(3)
	var new_folder_strip: Dictionary = main.mixer._strip_for(the_folder)
	var drums_out_strip: Dictionary = main.mixer._strip_for(folder_drums)
	var folder_frame: Control = new_folder_strip.panel.get_parent().get_parent() if not new_folder_strip.is_empty() else null
	check(not new_folder_strip.is_empty() and new_folder_strip.source.text == "2 tracks" and drums_out_strip.output.selected == 1 and
		drums_out_strip.panel.get_parent() == new_folder_strip.panel.get_parent() and folder_frame is PanelContainer and
		folder_frame.get_theme_stylebox("panel").border_color == the_folder.color,
		"in the mix window the folder has a strip of its own, its tracks' strips beside it in a frame of its colour, and their outputs say they go to it")
	new_folder_strip.pan.value_changed.emit(-0.5)
	TrackMenu.chosen(main, the_folder, TrackMenu.MONO)
	var folder_entry: Dictionary = main.library.room_data().folders[0]
	check(new_folder_strip.pan != null and is_equal_approx(the_folder.pan, -0.5) and the_folder.mono and is_equal_approx(float(folder_entry.pan), -0.5) and
		bool(folder_entry.mono), "a folder has its own pan, and can be stereo (its pan a balance) or mono (its name's menu): kept with the room")
	await frames(3)
	var mono_meter_bars: int = new_folder_strip.meter._bars.size()
	var menu_check := PopupMenu.new()
	TrackMenu.add_items(menu_check, main, the_folder, PopupMenu.new())
	var offered := []
	for i in menu_check.item_count:
		offered.append(menu_check.get_item_text(i))
	menu_check.free()
	TrackMenu.chosen(main, the_folder, TrackMenu.STEREO)
	await frames(3)
	check(mono_meter_bars == 1 and new_folder_strip.meter._bars.size() == 2 and "Stereo" in offered and "Mono" in offered and
		offered.any(func(item: String) -> bool: return item.begins_with("New mono folder")) and
		offered.any(func(item: String) -> bool: return item.begins_with("New stereo folder")) and "New mono aux track" in offered,
		"its menu offers stereo or mono for it, and new folders and aux tracks of either; a mono one's meter shows its one channel, a stereo one's its two",
		str(offered))
	var two_pans: bool = new_folder_strip.pans.row.visible and not new_folder_strip.pan.visible and new_folder_strip.pans.left.value == -1.0 and \
		new_folder_strip.pans.right.value == 1.0
	new_folder_strip.pans.left.value_changed.emit(-0.3)
	var folder_kept: Dictionary = main.library.room_data().folders[0]
	check(two_pans and is_equal_approx(the_folder.pan_left, -0.3) and is_equal_approx(the_folder.pan_right, 1.0) and
		is_equal_approx(float(folder_kept.pan_left), -0.3),
		"a stereo folder has two pans, one for each side, hard left and hard right to begin with, kept with the room")
	main.set_pans(the_folder, -1.0, 1.0)
	check(not new_folder_strip.get("reduction") == null and new_folder_strip.reduction is Control and main.mixer._master.reduction is Control and
		main.mixer._strips.all(func(strip: Dictionary) -> bool: return strip.get("reduction") is Control),
		"every strip, the masters' too, has a gain reduction meter beside its meter")
	main.set_pan(the_folder, 0.0)
	var problem_on_bus: String = main.set_insert(the_folder, 0, plugin_id(delay_name))
	check(problem_on_bus == "" and str(the_folder.inserts[0].plugin_name) == delay_name, "a folder takes plug-ins on its inserts, as a track does", problem_on_bus)
	main.mixer._strip_for(folder_bass).output.item_selected.emit(0)
	check(the_folder.members == [folder_drums] and main.folder_of(folder_bass) == null, "a track's output set to the master takes it out of the folder")
	main.mixer.close()
	main.edit_window.close()
	main.put_in_folder(folder_bass, the_folder)
	main.rename_track(the_folder, "Rhythm")

	print("Automation")
	var auto = main.automation
	main.edit_window.open()
	await frames(2)
	await tap(KEY_A)
	var keys_row2: int = view.tracks().find(keys_inst)
	view.zoom = 6.0
	view.scroll_x = 0.0
	view.scroll_y = keys_row2 * view.row_height()  # the keys' row at the top, its lane under it
	var lane_top: float = view.lane_top(keys_row2)
	check(view.show_automation and edit._automation.button_pressed and is_equal_approx(view.row_height(), view.ROW + view.LANE) and
		view.zone_at(Vector2(view.x_of(8.0), lane_top + 20)).get("zone", "") == "lane", "A shows an automation lane under each track, as in Logic")
	var at_zero := Vector2(view.x_of(0.0), view._lane_y(0.0, "volume", lane_top))
	var at_minus := Vector2(view.x_of(16.0), view._lane_y(-20.0, "volume", lane_top))
	for spot in [at_zero, at_minus]:
		view.press(spot)
		view.release(spot)
	var keys_volume: Array = auto.points(keys_inst, "volume")
	check(keys_volume.size() == 2 and is_equal_approx(float(keys_volume[0][0]), 0.0) and is_equal_approx(float(keys_volume[1][0]), 16.0) and
		absf(float(keys_volume[0][1])) < 0.6 and absf(float(keys_volume[1][1]) + 20.0) < 0.6, "clicking the lane adds points: the keys' volume from 0 dB down to -20 by bar 2",
		str(keys_volume))
	timeline.locate(8.0)
	main.mixer.open()
	await frames(3)
	var shown_fader: float = main.mixer._strip_for(keys_inst).fader.value
	main.mixer.close()
	main.edit_window.open()
	await frames(2)
	check(absf(auto.shown_level(keys_inst) - (float(keys_volume[0][1]) + float(keys_volume[1][1])) / 2.0) < 0.1 and absf(shown_fader - auto.shown_level(keys_inst)) < 0.1,
		"its fader shows the automation where the playhead is, halfway down at bar 1 beat 3", "%.1f dB" % shown_fader)
	var point_spot := Vector2(view.x_of(16.0), view._lane_y(float(keys_volume[1][1]), "volume", lane_top))
	view.drag_to(point_spot, point_spot + Vector2(view.zoom * 4.0, -10))
	check(keys_volume.size() == 2 and is_equal_approx(float(keys_volume[1][0]), 20.0) and float(keys_volume[1][1]) > -20.0,
		"a point drags along (to the grid) and up", str(keys_volume[1]))
	view.press(point_spot + Vector2(view.zoom * 4.0, -10), true)  # Option-click
	check(keys_volume.size() == 1, "Option-click takes a point away")
	timeline.undo()
	keys_volume = auto.points(keys_inst, "volume")
	check(keys_volume.size() == 2, "and that can be undone, as any edit can")
	view.press(Vector2(view.x_of(float(keys_volume[0][0])), view._lane_y(float(keys_volume[0][1]), "volume", lane_top)))
	await tap(KEY_DELETE)
	check(auto.points(keys_inst, "volume").size() == 1 and keys_inst.clips.size() == 2, "Delete takes the chosen points away (and leaves the clips be)")
	timeline.undo()
	var mode_button: Vector2 = view._lane_buttons(keys_inst, lane_top)[1].rect.get_center()
	view.press(mode_button)
	var mode_items: int = view._lane_menu.item_count
	view._lane_menu.id_pressed.emit(2)
	view._lane_menu.hide()
	var param_button: Vector2 = view._lane_buttons(keys_inst, lane_top)[0].rect.get_center()
	view.press(param_button)
	var params_offered: int = view._lane_menu.item_count
	view._lane_menu.hide()
	check(mode_items == 5 and keys_inst.auto_mode == "touch" and params_offered == 4 and auto.params_for(the_folder).size() == 2,
		"its buttons choose the track's mode (Off, Read, Touch, Latch, Write) and what the lane shows (an instrument's sustain pedal and pan too)")
	keys_inst.auto_mode = "read"

	var drums_auto = main.find_instrument("drums")
	drums_auto.automation.volume = [[0.0, 0.0], [4.0, -80.0]]
	timeline.sync(drums_auto)
	timeline.locate(0.0)
	main.settings.pre_fader_meters = false  # (the meters after the fader, where automation acts)
	timeline.start_playing()
	await seconds(1.0)
	drums_auto.peak_hold = 0.0
	await seconds(0.6)
	var faded_drums: float = drums_auto.peak_hold
	timeline.stop()
	drums_auto.auto_mode = "off"
	timeline.start_playing()
	await seconds(1.0)
	drums_auto.peak_hold = 0.0
	await seconds(0.6)
	var unfaded_drums: float = drums_auto.peak_hold
	timeline.stop()
	main.settings.pre_fader_meters = true
	check(faded_drums < 1e-5 and unfaded_drums > 1e-4, "played, its automation takes the fader's place (the drums faded out by beat 2); in Off, it is ignored",
		"%.0f dBFS, %.0f with it off" % [linear_to_db(maxf(faded_drums, 1e-9)), linear_to_db(maxf(unfaded_drums, 1e-9))])
	drums_auto.automation.volume = []
	drums_auto.auto_mode = "touch"
	timeline.sync(drums_auto)
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.4)
	auto.touch(drums_auto, true)  # its fader taken hold of, and down
	main.set_instrument_level(drums_auto, -12.0)
	await seconds(0.6)
	auto.touch(drums_auto, false)
	main.set_instrument_level(drums_auto, 0.0)
	await seconds(0.3)
	timeline.stop()
	await frames(3)
	var touched: Array = auto.points(drums_auto, "volume")
	var wrote_minus_12: bool = touched.any(func(p): return absf(float(p[1]) + 12.0) < 0.01)
	check(wrote_minus_12 and touched.size() >= 2 and touched.size() < 12 and absf(float(touched.back()[1])) < 0.01,
		"in Touch, the fader held as it plays is written (thinned to a few points), and let go, it goes back", str(touched))
	drums_auto.auto_mode = "latch"
	drums_auto.automation.volume = []
	timeline.sync(drums_auto)
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.3)
	auto.touch(drums_auto, true)
	main.set_instrument_level(drums_auto, -6.0)
	await seconds(0.2)
	auto.touch(drums_auto, false)
	await seconds(0.4)
	var latch_writing: bool = auto.is_writing(drums_auto)
	timeline.stop()
	await frames(3)
	check(latch_writing and auto.points(drums_auto, "volume").any(func(p): return absf(float(p[1]) + 6.0) < 0.01) and not auto.is_writing(drums_auto),
		"in Latch it goes on writing after the fader is let go, until the music stops")
	drums_auto.auto_mode = "write"
	main.set_instrument_level(drums_auto, 0.0)
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.3)
	var write_writing: bool = auto.is_writing(drums_auto)
	timeline.stop()
	await frames(3)
	check(write_writing and drums_auto.auto_mode == "touch", "in Write it writes all the while it plays, and afterwards the track is in Touch")
	drums_auto.auto_mode = "touch"
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.3)
	main.set_muted(drums_auto, true)
	await seconds(0.4)
	main.set_muted(drums_auto, false)
	await seconds(0.2)
	timeline.stop()
	await frames(3)
	var mute_lane: Array = auto.points(drums_auto, "mute")
	check(not drums_auto.muted and mute_lane.size() >= 2 and float(mute_lane[0][1]) == 1.0 and mute_lane.any(func(p): return float(p[1]) == 0.0),
		"a mute pressed as it plays in Touch is written, the button left as it was", str(mute_lane))
	for undo in 4:
		timeline.undo()
	check(auto.points(drums_auto, "volume").is_empty() and auto.points(drums_auto, "mute").is_empty(), "what was written undoes")
	drums_auto.automation = {}
	drums_auto.auto_mode = "read"
	timeline.sync(drums_auto)
	timeline._take_pedal(keys_inst, [[2.0, 1.0], [6.0, 0.0]], 0.0, 16.0)
	check(auto.points(keys_inst, "sustain") == [[0.0, 0.0], [2.0, 1.0], [6.0, 0.0]], "the sustain pedal played as an instrument records goes in its lane",
		str(auto.points(keys_inst, "sustain")))

	print("Automating knobs, plug-ins and the master")
	var amp_auto = main.add_instrument("guitar_combo", Vector3(-2.0, 0.0, 2.0))
	await frames(2)
	var amp_row: int = view.tracks().find(amp_auto)
	view.scroll_y = 0.0
	view.scroll_y = clampf(view.row_top(amp_row) - view.RULER, 0.0, view._most_scroll())
	view.press(view._lane_buttons(amp_auto, view.lane_top(amp_row))[0].rect.get_center())  # what its lane shows
	var offers_knobs: bool = view._lane_choices.has("amp:master") and view._lane_choices.has("amp:gain")
	view._lane_menu.id_pressed.emit(view._lane_choices.find("amp:master"))
	view._lane_menu.hide()
	amp_auto.automation["amp:master"] = [[0.0, 5.0], [16.0, 2.0]]
	timeline.sync(amp_auto)
	timeline.locate(8.0)
	await frames(3)
	check(offers_knobs and amp_auto.lanes[0] == "amp:master" and absf(float(amp_auto.amp_controls.master) - 3.5) < 0.01 and
		absf(auto.shown(amp_auto, "amp:master") - 3.5) < 0.01, "an amp's knobs can be automated: stopped, its Master is where its lane has it at the playhead",
		"%.2f" % float(amp_auto.amp_controls.master))
	view.press(view._lane_buttons(amp_auto, view.lane_top(amp_row))[2].rect.get_center())  # +
	var two_lanes: int = amp_auto.lanes.size()
	view.press(view._lane_buttons(amp_auto, view.lane_top(amp_row, 1), 1)[3].rect.get_center())  # × on the second
	check(two_lanes == 2 and amp_auto.lanes.size() == 1 and is_equal_approx(view.height_of(amp_auto), view.ROW + view.LANE),
		"+ adds another lane under the track, × takes one away")
	var delay_problem: String = main.set_insert(keys_inst, 0, plugin_id(delay_name))
	var keys_plugins: Array = auto.plugin_params(keys_inst)
	var first_control: Dictionary = keys_plugins[0].params[0] if not keys_plugins.is_empty() and not keys_plugins[0].params.is_empty() else {}
	var control_param: String = first_control.get("param", "")
	view.show_param(keys_inst, 0, control_param)
	keys_inst.automation[control_param] = [[0.0, 0.25]]
	timeline.sync(keys_inst)
	timeline.locate(4.0)
	await frames(3)
	var control_info: Dictionary = auto.plugin_control(keys_inst, control_param)
	var control_now: float = control_info.get("value", -1.0)
	var control_wanted: float = lerpf(control_info.get("min", 0.0), control_info.get("max", 1.0), 0.25)
	check(delay_problem == "" and keys_plugins[0].name.begins_with(delay_name) and control_param.begins_with("insert:0:") and
		absf(control_now - control_wanted) < 0.01 * maxf(1.0, absf(control_info.get("max", 1.0) - control_info.get("min", 0.0))),
		"a plug-in's controls are offered in its own submenu, and one automated is set where its lane has it", "%s at %.2f" % [first_control.get("name", ""), control_now])
	keys_inst.automation.erase(control_param)
	keys_inst.auto_mode = "latch"
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.3)
	var control_parts: Array = auto.plugin_parts(control_param)
	var turned_to: float = lerpf(control_info.get("min", 0.0), control_info.get("max", 1.0), 0.6)
	audio.set_plugin_parameter(keys_inst.source_id, control_parts[0], control_parts[1], control_parts[2], turned_to)  # as if turned in its window
	await seconds(0.4)
	var plugin_written: bool = auto.is_writing(keys_inst, control_param)
	timeline.stop()
	await frames(3)
	check(plugin_written and auto.has_points(keys_inst, control_param) and auto.points(keys_inst, control_param).any(func(p): return absf(float(p[1]) - 0.6) < 0.01),
		"a plug-in's control turned in its window as it plays (in Latch) is written into its lane")
	keys_inst.auto_mode = "read"
	keys_inst.automation.erase(control_param)
	keys_inst.lanes = ["volume"]
	# A plug-in's automation goes where it goes: to another slot, another track; copied with it, gone with it.
	keys_inst.automation[control_param] = [[0.0, 0.25]]
	keys_inst.lanes = [control_param]
	var moved_param: String = "insert:2:%d" % control_parts[2]
	main.mixer.drop_insert({"inst": keys_inst, "slot": 0}, keys_inst, 2, false)
	timeline.locate(5.0)
	await frames(3)
	var moved_value: float = audio.get_plugin_parameter(keys_inst.source_id, "insert", 2, control_parts[2])
	check(keys_inst.automation.has(moved_param) and not keys_inst.automation.has(control_param) and keys_inst.lanes == [moved_param] and
		absf(moved_value - control_wanted) < 0.01 * maxf(1.0, absf(control_info.get("max", 1.0) - control_info.get("min", 0.0))),
		"a plug-in dragged to another insert slot takes its automation (and its lane) with it", str(keys_inst.lanes))
	main.mixer.drop_insert({"inst": keys_inst, "slot": 2}, amp_auto, 1, false)
	var other_param: String = "insert:1:%d" % control_parts[2]
	var went_across: bool = amp_auto.automation.has(other_param) and amp_auto.lanes.has(other_param) and not keys_inst.automation.has(moved_param) and \
		keys_inst.lanes == ["volume"]
	main.mixer.drop_insert({"inst": amp_auto, "slot": 1}, keys_inst, 0, true)
	var copied_back: bool = keys_inst.automation.get(control_param, []) == [[0.0, 0.25]] and amp_auto.automation.has(other_param) and \
		not is_same(keys_inst.automation[control_param], amp_auto.automation[other_param])
	main.clear_insert(amp_auto, 1)
	check(went_across and copied_back and not amp_auto.automation.has(other_param) and not amp_auto.lanes.has(other_param),
		"to another track too; Option-dropped, a copy takes a copy of it; taken away, the plug-in takes its automation with it")
	keys_inst.automation.erase(control_param)
	var drive_at: int = main.add_pedal(amp_auto, "overdrive")
	var pedal_menu: Array = auto.plugin_params(amp_auto).filter(func(p): return p.name == "Overdrive (pedal %d)" % (drive_at + 1))
	var drive_param := "stomp:%d:0" % drive_at
	amp_auto.automation[drive_param] = [[0.0, 2.0], [16.0, 6.0]]
	amp_auto.lanes = [drive_param]
	timeline.sync(amp_auto)
	timeline.locate(8.0)
	await frames(3)
	check(not pedal_menu.is_empty() and pedal_menu[0].params.any(func(c): return c.param == drive_param and c.name == "Drive") and
		absf(float(amp_auto.pedals[drive_at].controls[0]) - 4.0) < 0.01 and auto.value_text(amp_auto, drive_param, 4.0).begins_with("4.0"),
		"a stock pedal's knobs can be automated (its own submenu): stopped, its Drive is where its lane has it", str(amp_auto.pedals[drive_at].controls))
	main.add_pedal(amp_auto, "fuzz", 0)
	var after_add: bool = amp_auto.automation.has("stomp:%d:0" % (drive_at + 1)) and amp_auto.lanes == ["stomp:%d:0" % (drive_at + 1)]
	main.move_pedal(amp_auto, drive_at + 1, 0)
	var after_move: bool = amp_auto.automation.has("stomp:0:0") and amp_auto.pedals[0].kind == "overdrive"
	main.remove_pedal(amp_auto, 0)
	check(after_add and after_move and not amp_auto.automation.keys().any(func(p): return p.begins_with("stomp:")) and amp_auto.lanes == ["volume"],
		"a pedal's automation follows it about the board, and goes when it is taken off", str(amp_auto.automation.keys()))
	main.clear_insert(keys_inst, 0)
	main.remove_instrument(amp_auto)
	var master_row: int = view.tracks().size() - 1
	check(view.tracks()[master_row] == main.master_track and auto.params_for(main.master_track) == ["volume"],
		"the master has a row at the foot of the edit window, its volume's lane under it")
	main.master_track.automation.volume = [[0.0, 0.0], [16.0, -12.0]]
	timeline.sync(main.master_track)
	timeline.locate(8.0)
	main.mixer.open()
	await frames(3)
	var master_shown: float = main.mixer._master.fader.value
	main.mixer.close()
	main.edit_window.open()
	check(absf(master_shown + 6.0) < 0.1 and is_equal_approx(main.master_volume_db, 0.0), "the master fader shows its automation where the playhead is (the fader itself left as it was)",
		"%.1f dB" % master_shown)

	print("Amps' speakers")
	var stack_amp = main.add_instrument("guitar_stack", Vector3(-2.0, 0.0, 1.0))
	var amp_mic = main.add_instrument("mic_dynamic", Vector3(-2.3, 0.0, 1.6))
	await frames(2)
	var stack_speakers: Dictionary = stack_amp.speakers_in_room()
	main.aim_mic(amp_mic, stack_amp)
	await frames(2)
	var aimed: Dictionary = main.mic_panel.on_axis(amp_mic, main.instruments)
	var nearest_cone: Vector3 = stack_amp.sound_point(amp_mic.global_position)
	check(stack_speakers.cones.size() == 4 and stack_speakers.back == null and aimed.get("name", "") == stack_amp.display_name and
		float(aimed.get("off", 90.0)) < 1.0 and stack_speakers.cones.has(nearest_cone) and stack_speakers.facing.is_equal_approx(stack_amp.global_transform.basis.z),
		"a 4x12's four speakers are where its grille shows them (its back closed); a mic pointed at it points at the nearest cone's dust cap",
		"%.1f degrees off its axis" % float(aimed.get("off", 90.0)))
	var pa = main.find_instrument("live")
	var pa_speakers: Dictionary = pa.speakers_in_room() if pa != null else {}
	check(pa != null and pa.radiates() and pa_speakers.cones.size() == 1 and is_equal_approx(float(pa_speakers.coverage), 45.0),
		"the PA Speaker is heard as a speaker too: its woofer, and the horn over it covering 45 degrees either side")
	main.remove_instrument(amp_mic)
	main.remove_instrument(stack_amp)

	print("Aux tracks and sends")
	var aux = main.add_aux()
	var drums_send = main.find_instrument("drums")
	main.mixer.open()
	await frames(3)
	var drums_send_strip: Dictionary = main.mixer._strip_for(drums_send)
	var mix_space: ScrollContainer = main.mixer._strip_scroll
	var editing: bool = main.edit_window.is_open()  # (left open by the checks above: in StudioSim one closes as the other opens)
	main.edit_window.close()
	var space_tracks_before := [main.auxes.size(), main.folders.size()]
	await click(drums_send_strip.panel.get_global_rect().position + Vector2(3, 3), MOUSE_BUTTON_RIGHT)
	var mix_on_strip: bool = main.mixer._name_menu.visible and not main.mixer._space_menu.visible
	main.mixer._name_menu.hide()
	mix_space.scroll_horizontal = 100000  # (to the end, past the last strip)
	await frames(3)
	var mix_empty_at := Vector2(mix_space.get_global_rect().end.x - 40.0, mix_space.get_global_rect().get_center().y)
	await click(mix_empty_at, MOUSE_BUTTON_RIGHT)
	var mix_space_menu: PopupMenu = main.mixer._space_menu
	var space_offered: Array = range(mix_space_menu.item_count).map(func(i): return mix_space_menu.get_item_text(i)).filter(func(t): return t != "")
	var mix_space_shown: bool = mix_space_menu.visible
	mix_space_menu.hide()
	mix_space_menu.id_pressed.emit(main.mixer.TrackMenu.NEW_MONO_AUX)
	mix_space_menu.id_pressed.emit(main.mixer.TrackMenu.NEW_FOLDER)
	await frames(3)
	check(mix_on_strip and mix_space_shown and space_offered == ["New stereo aux track", "New mono aux track", "New stereo folder", "New mono folder"] and
		main.auxes.size() == space_tracks_before[0] + 1 and main.auxes.back().mono and main.folders.size() == space_tracks_before[1] + 1 and
		main.folders.back().members.is_empty() and not main.folders.back().mono and not main.mixer._strip_for(main.folders.back()).is_empty(),
		"a right-click on the mix window's empty space (not on a strip) offers a new aux track or folder, stereo or mono",
		"on a strip %s, menu %s: %s" % [mix_on_strip, mix_space_shown, space_offered])
	main.remove_aux(main.auxes.back())
	main.remove_folder(main.folders.back())
	if editing:
		main.edit_window.open()
	await frames(3)
	drums_send_strip = main.mixer._strip_for(drums_send)
	var aux_strip: Dictionary = main.mixer._strip_for(aux)
	main.mixer.show_send_menu(drums_send, 0, drums_send_strip.sends[0].button)
	var offered_aux: bool = main.mixer._send_menu.get_item_index(100) >= 0
	main.mixer._send_menu.id_pressed.emit(100)
	main.mixer._send_menu.hide()
	await frames(2)
	drums_send_strip = main.mixer._strip_for(drums_send)  # (built again: where the sends go is drawn into them)
	aux_strip = main.mixer._strip_for(aux)
	check(aux != null and not aux_strip.is_empty() and aux_strip.source.text == "1 send in" and offered_aux and drums_send.sends[0].get("aux") == aux and
		drums_send_strip.sends[0].button.text.begins_with(aux.display_name) and drums_send_strip.sends[0].button.get_parent().get_parent().visible,
		"an aux track has a strip of its own; a track's empty send (under its inserts) offers it, and sends to it", drums_send_strip.sends[0].button.text)
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.8)
	var aux_heard: float = aux.peak_hold
	timeline.stop()
	main.mixer.show_send_menu(drums_send, 0, drums_send_strip.sends[0].button)
	main.mixer._send_menu.id_pressed.emit(1)  # before the fader
	main.set_send_level(drums_send, 0, -6.0)
	check(aux_heard > 0.001 and drums_send.sends[0].pre and is_equal_approx(float(drums_send.sends[0].level_db), -6.0) and
		auto.params_for(drums_send).has("send:0"), "it plays into the aux (its meter reads it), before the fader or after, at a level that can be automated too",
		"%.0f dBFS" % linear_to_db(maxf(aux_heard, 1e-9)))
	# A send dragged sideways onto another track's send moves there, its automation with it; with Option, a copy.
	var pad_send = main.find_instrument("pad")
	drums_send.automation["send:0"] = [[0.0, -6.0], [16.0, -12.0]]
	var send_data = main.mixer._send_drag_data(Vector2.ZERO, drums_send, 0, drums_send_strip.sends[0].button)
	var send_can: bool = main.mixer._send_can_drop(Vector2.ZERO, send_data, pad_send, 1)
	main.mixer.drop_send(send_data, pad_send, 1, false)
	await frames(2)
	check(send_data != null and send_can and drums_send.sends[0].is_empty() and pad_send.sends[1].get("aux") == aux and pad_send.sends[1].get("pre", false) and
		pad_send.automation.has("send:1") and not drums_send.automation.has("send:0"),
		"a send dragged sideways onto another track's send moves there (before the fader still), its automation with it")
	main.mixer.drop_send({"send": true, "inst": pad_send, "slot": 1}, drums_send, 0, true)  # with Option held
	await frames(2)
	check(pad_send.sends[1].get("aux") == aux and drums_send.sends[0].get("aux") == aux and drums_send.automation.has("send:0") and
		not main.mixer._send_can_drop(Vector2.ZERO, {"send": true, "inst": pad_send, "slot": 1}, aux, 0),
		"with Option held a second of it goes there instead; and a send can't go to the aux it plays into")
	main.set_send(pad_send, 1, null)
	pad_send.automation.erase("send:1")

	main.mixer.close()
	check(view.tracks().has(aux) and view.tracks().find(aux) == view.tracks().size() - 3, "the aux has a row in the edit window, after the tracks")
	var aux_row: int = view.tracks().find(aux)
	view.scroll_y = clampf(view.row_top(aux_row) + view.scroll_y - view.RULER, 0.0, view._most_scroll())
	var empty_at := Vector2(view.x_of(6.0), view.row_top(aux_row) + view.ROW / 2.0)
	var empty_hint: String = view.hint_at(empty_at)
	view.press(empty_at)
	view.release(empty_at)
	check(view.zone_at(empty_at).get("zone", "") == "track" and empty_hint == "Click to put the playhead here" and absf(timeline.playhead - timeline.snap(6.0)) < 0.01,
		"over an empty part of a row (a folder's, an aux's) the hint line says so, and a click puts the playhead there", "%s, %.2f" % [empty_hint, timeline.playhead])
	await tap(KEY_A)
	check(not view.show_automation, "and A hides the lanes again")
	main.edit_window.close()

	print("Folders in folders; aux tracks in folders; folders' and auxes' own sends")
	var rhythm = main.folder_of(drums_send)
	var band = main.add_folder([], "Band")
	var into_band: bool = main.put_in_folder(rhythm, band)
	var circle_refused: bool = not main.put_in_folder(band, rhythm) and main.folder_of(band) == null
	var nested_order: Array = main.track_order()
	check(into_band and circle_refused and main.folders_around(drums_send) == [rhythm, band] and nested_order.find(rhythm) == nested_order.find(band) + 1 and
		nested_order.find(drums_send) > nested_order.find(rhythm), "a folder goes into another, with its tracks (never into one inside it)",
		str(nested_order.map(func(t): return t.display_name)))
	main.edit_window.open()
	await frames(2)
	var indents: Array = [view._indent(band), view._indent(rhythm), view._indent(drums_send)]
	band.open = false
	var band_closed: bool = not view.tracks().has(rhythm) and not view.tracks().has(drums_send) and view.tracks().has(band)
	band.open = true
	check(indents == [0.0, 10.0, 20.0] and band_closed, "in the edit window each is set in under the one it is in; closing the outer one hides all in it",
		str(indents))
	main.edit_window.close()
	var verb = main.add_aux("Verb")
	main.put_in_folder(aux, band)
	main.mixer.open()
	await frames(3)
	var band_strip: Dictionary = main.mixer._strip_for(band)
	var aux_out: Array = main.mixer._strip_for(aux).output.get_meta("choices")
	var rhythm_out: Array = main.mixer._strip_for(rhythm).output.get_meta("choices")
	main.mixer.show_send_menu(band, 0, band_strip.sends[0].button)
	var offers_verb: bool = main.mixer._send_menu.get_item_index(100 + main.auxes.find(verb)) >= 0
	var offers_own_aux: bool = main.mixer._send_menu.get_item_index(100 + main.auxes.find(aux)) >= 0
	main.mixer._send_menu.id_pressed.emit(100 + main.auxes.find(verb))
	main.mixer._send_menu.hide()
	check(main.folder_of(aux) == band and aux_out.has(band) and not rhythm_out.has(rhythm) and rhythm_out.has(band) and
		offers_verb and not offers_own_aux and band.sends[0].get("aux") == verb and not main.set_send(verb, 0, aux) and
		auto.params_for(band).has("send:0"),
		"an aux track goes in a folder too; a folder's strip has sends (not to an aux in it, nor one whose sound would come back round)")
	main.set_pre_fader_meters(false)
	for track in [band, verb, aux]:
		track.peak_hold = 0.0
	main.set_soloed(drums_send, true)
	var silenced_by_solo: Array = main.silenced.keys()
	timeline.locate(0.0)
	timeline.start_playing()
	await seconds(0.8)
	timeline.stop()
	check(band.peak_hold > 0.001 and verb.peak_hold > 0.001 and not main.silenced.has(band) and not main.silenced.has(rhythm) and
		not main.silenced.has(aux) and not main.silenced.has(verb) and silenced_by_solo.has(main.find_instrument("keys")) and
		silenced_by_solo.has(main.find_instrument("bass")),
		"the drums soloed are heard all the way: through Rhythm and Band, the aux they send to, and Verb that Band sends to; the rest are silent",
		"Band %.0f dBFS, Verb %.0f" % [linear_to_db(maxf(band.peak_hold, 1e-9)), linear_to_db(maxf(verb.peak_hold, 1e-9))])
	main.set_soloed(drums_send, false)
	main.set_pre_fader_meters(true)
	main.chosen_tracks = [rhythm, aux]
	main.group_chosen()
	var grouped = main.chosen_tracks[0] if main.chosen_tracks.size() == 1 else null
	check(grouped != null and main.folder_of(grouped) == band and grouped.members == [rhythm, aux] and main.folder_of(drums_send) == rhythm,
		"Cmd-G puts folders and aux tracks in a new folder too, where the first of them was")
	main.remove_folder(grouped)
	check(main.folder_of(rhythm) == band and main.folder_of(aux) == band and band.members.find(rhythm) < band.members.find(aux),
		"a folder taken away leaves what was in it in the folder it was in")
	timeline.locate(0.0)
	session.save()
	var record_file: String = session.path
	var saved_loop := Vector2(timeline.loop_start, timeline.loop_end)
	main.show_title()
	await frames(3)
	await click(title.buttons.open.get_global_rect().get_center())
	await frames(2)
	var record_index: int = rooms._rooms.map(func(r): return r.path).find(record_file)
	rooms._room_list.get_root().get_child(record_index).select(0)
	await click(rooms._open.get_global_rect().get_center())
	await seconds(1.0)
	var reopened_keys = main.find_instrument("keys")
	check(timeline.is_record() and reopened_keys.clips.size() == 2 and main.speaker.clips.size() == 1 and is_equal_approx(timeline.loop_start, saved_loop.x) and
		is_equal_approx(timeline.loop_end, saved_loop.y), "saved and opened again, the room is a Record room with its clips and loop",
		"%.2f to %.2f" % [timeline.loop_start, timeline.loop_end])
	var reopened_folder = main.folders.filter(func(f): return f.display_name == "Rhythm").front() if main.folders.size() == 2 else null
	var reopened_band = main.folders.filter(func(f): return f.display_name == "Band").front() if main.folders.size() == 2 else null
	check(reopened_keys.display_name == "Rhodes" and reopened_keys.named and reopened_keys.color == main.TRACK_COLORS[8][1] and reopened_folder != null and
		reopened_folder.members.map(func(i): return i.kind) == ["drums", "bass"] and
		str(reopened_folder.inserts[0].plugin_name) == delay_name, "and its tracks' names and colours, and its folder with its tracks and inserts")
	var reopened_keys_volume: Array = main.automation.points(reopened_keys, "volume")
	check(reopened_keys_volume.size() == 2 and main.automation.points(reopened_keys, "sustain").size() == 3, "its automation is kept with the room",
		str(reopened_keys_volume))
	var reopened_aux = main.auxes.filter(func(a): return a.display_name == "Aux 1").front() if main.auxes.size() == 2 else null
	var reopened_verb = main.auxes.filter(func(a): return a.display_name == "Verb").front() if main.auxes.size() == 2 else null
	var reopened_drums_send: Dictionary = main.find_instrument("drums").sends[0]
	check(reopened_aux != null and reopened_drums_send.get("aux") == reopened_aux and reopened_drums_send.get("pre", false) and
		main.automation.points(main.master_track, "volume").size() == 2, "and its aux track, the sends to it, and the master's automation")
	check(reopened_band != null and reopened_band.members == [reopened_folder, reopened_aux] and reopened_band.sends[0].get("aux") == reopened_verb and
		main.folders_around(main.find_instrument("drums")) == [reopened_folder, reopened_band], "and its folders in folders, the aux in one, and a folder's send")
	main.remove_aux(reopened_aux)
	check(main.auxes.size() == 1 and main.find_instrument("drums").sends[0].is_empty() and not reopened_band.members.has(reopened_aux),
		"an aux track taken away takes the sends to it with it")
	main.remove_aux(reopened_verb)
	main.master_track.automation = {}
	timeline.sync(main.master_track)
	main.remove_folder(reopened_band)
	main.remove_folder(reopened_folder)
	check(main.folders.is_empty() and main.folder_of(main.find_instrument("drums")) == null,
		"a folder taken away leaves its tracks going to the master")
	main.mixer.open()
	main.audio.note_on(main.find_instrument("drums").source_id, 38, 0.9)  # (something for the room to ring with)
	await seconds(0.6)
	var reverb_heard: float = main.mixer._reverb.meter.held_db()
	main.mixer._reverb.fader.value_changed.emit(-80.0)
	await seconds(1.0)
	main.mixer._reverb.meter.clear_hold()
	await seconds(0.4)
	check(reverb_heard > -60.0 and main.mixer._reverb.meter.held_db() < -59.0 and main.mixer._reverb.value.text == "-inf" and main.reverb_db <= -79.0,
		"the room reverb has a fader of its own beside the master, its return metered, and all the way down there is none",
		"%.0f dB, then %.0f dB" % [reverb_heard, main.mixer._reverb.meter.held_db()])
	main.mixer._reverb.fader.value_changed.emit(-6.0)
	var option := InputEventKey.new()
	option.physical_keycode = KEY_ALT
	option.keycode = KEY_ALT
	option.pressed = true
	Input.parse_input_event(option)
	await frames(2)
	main.mixer._strips[0].mute.toggled.emit(true)
	var option_up: InputEventKey = option.duplicate()
	option_up.pressed = false
	Input.parse_input_event(option_up)
	await frames(2)
	var all_muted: bool = main.instruments.all(func(i): return i.muted)
	main.mixer._strips[0].mute.toggled.emit(false)
	check(all_muted and not main.instruments[0].muted and main.instruments[1].muted, "Option-click a mute in the mix window: every track mutes (a plain click, only its own)")
	main.set_on_all("mute", false)
	main.chosen_tracks = [main.instruments[1], main.instruments[2]]
	var shift_option: InputEventKey = option.duplicate()
	shift_option.physical_keycode = KEY_SHIFT
	shift_option.keycode = KEY_SHIFT
	Input.parse_input_event(option)
	Input.parse_input_event(shift_option)
	await frames(2)
	main.mixer._strip_for(main.instruments[1]).mute.toggled.emit(true)
	var shift_up: InputEventKey = shift_option.duplicate()
	shift_up.pressed = false
	Input.parse_input_event(shift_up)
	Input.parse_input_event(option_up)
	await frames(2)
	check(main.instruments[1].muted and main.instruments[2].muted and not main.instruments[0].muted and not main.instruments[3].muted,
		"Shift-Option-click a mute: only the tracks chosen by their names mute, as Pro Tools' selected-tracks modifier")
	main.set_on_all("mute", false)
	main.chosen_tracks = []
	main.mixer.close()
	check(is_equal_approx(float(library.room_data().reverb_db), -6.0), "and it is kept with the room")
	timeline.set_mode("jam")
	await frames(2)
	await tap(KEY_R)
	var refused: String = timeline.toggle_record()
	check(not edit.is_open() and refused.begins_with("recording is for Record rooms"), "a Jam room has no edit window, and doesn't record", refused)

	print("Playing together")
	# A second copy of the game (tests/together_guest.gd) joins the room hosted here, over the network on this computer,
	# and does what it is asked, saying what it found.
	var reports := []
	main.net.reported.connect(func(_from: int, data: Dictionary) -> void: reports.append(data))
	var wait_for := func(step: String, longest: float) -> Dictionary:
		var until := Time.get_ticks_msec() + int(longest * 1000.0)
		while Time.get_ticks_msec() < until:
			for r in reports:
				if r.get("step", "") == step:
					reports.erase(r)
					return r
			await process_frame
		return {}
	var close_to := func(a: Array, b: Array) -> bool:  # (places, as each copy reckons them)
		if a.size() != b.size():
			return false
		for i in a.size():
			for k in a[i].size():
				if absf(float(a[i][k]) - float(b[i][k])) > 0.003:
					return false
		return true
	var sync = main.net.sync
	var port := 48000 + randi() % 2000
	# The page: tabs for the room browser, hosting and joining by address; a long hint (the session server's) shown
	# whole at its foot, on as many lines as it needs.
	main.together_page.open()
	main.together_page.show_tab("host")
	await frames(3)
	await hover(main.together_page._server.get_global_rect().get_center())
	await frames(2)
	var page_foot: Label = main.together_page._hint
	check(main.together_page._pages.host.visible and not main.together_page._pages.rooms.visible and
		main.together_page._room_label.text == session.room_name and page_foot.text.begins_with("Not needed on one network") and
		page_foot.get_line_count() > 1 and page_foot.get_visible_line_count() == page_foot.get_line_count() and
		page_foot.size.y >= page_foot.get_line_count() * 14.0,
		"the Play together page hosts the room that is open; a long hint at its foot is shown whole, on as many lines as it needs",
		"%d lines, %.0f px high" % [page_foot.get_line_count(), page_foot.size.y])
	main.together_page.close()
	main.together_page._host_password.text = "jam"
	var hosted: String = main.together_page.host(port, "127.0.0.1")  # (this computer alone: no firewall to ask)
	main.together_page._host_password.text = ""
	check(hosted == "" and main.net.role == "host" and main.net.players.size() == 1 and main.instruments.all(func(i): return sync.id_of(i) != "") and
		main.net.router == "", "the room is hosted, for others to join (with a password), each instrument named for the network (no router asked)", hosted)
	var guest_args := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "--script", "res://tests/together_guest.gd", "--", "--silent",
		"--join=127.0.0.1:%d" % port]
	var stranger := OS.create_process(OS.get_executable_path(), guest_args + ["--password=nope"])
	var stranger_until := Time.get_ticks_msec() + 45000
	while OS.is_process_running(stranger) and Time.get_ticks_msec() < stranger_until:
		await process_frame
	check(not OS.is_process_running(stranger) and OS.get_process_exit_code(stranger) == 2 and main.net.players.size() == 1,
		"a player giving the wrong password is turned away", "it ended with %d" % OS.get_process_exit_code(stranger))
	var guest_run := OS.create_process(OS.get_executable_path(), guest_args + ["--password=jam"])
	var joined: Dictionary = await wait_for.call("joined", 45.0)
	check(not joined.is_empty() and joined.ids == sync.ids() and joined.kinds == main.instruments.map(func(i): return i.kind) and
		close_to.call(joined.places, main.instruments.map(func(i): return sync.place_of(i))) and hash(joined.room) == hash(sync.room_entry()) and
		main.net.players.size() == 2 and str(main.net.players[int(joined.get("me", 0))].name) == "Guest",
		"another player joins: their room a copy of this one, every instrument where it stands, the room as it is",
		"%d instruments there, %d here" % [joined.get("ids", []).size(), main.instruments.size()])
	var guest_id := int(joined.get("me", 0))
	var body_until := Time.get_ticks_msec() + 3000  # (made when their first pose comes: the other copy may be slow just after starting)
	while main.net.body_of(guest_id) == null and Time.get_ticks_msec() < body_until:
		await process_frame
	await seconds(0.3)
	var guest_body = main.net.body_of(guest_id)
	check(guest_body != null and Vector2(guest_body.global_position.x, guest_body.global_position.z).distance_to(
		Vector2(float(joined.at[0]), float(joined.at[1]))) < 0.1 and guest_body.get_child(0).height > 1.6 and guest_body.get_child(0).height < 1.64,
		"and their body stands where they do, as tall as they are, for this player to see", str(guest_body.global_position) if guest_body else "none")
	var their_look: Dictionary = guest_body.get_child(0).look.duplicate() if guest_body else {}
	# (looked at now: once they change, this body is let go and another made, and it is no longer there to ask)
	their_look.bun_made = guest_body != null and guest_body.find_child("hair_bun", true, false) != null
	main.net.report({"ask": "dress", "shirt": "hoodie"})
	await wait_for.call("dress", 10.0)
	var dressed_until := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < dressed_until and (main.net.body_of(guest_id) == null or main.net.body_of(guest_id).get_child(0).look.shirt != "hoodie"):
		await process_frame
	var redressed = main.net.body_of(guest_id)
	check(their_look.get("body", "") == "female" and their_look.get("hair", "") == "bun" and their_look.bun_made and
		redressed != null and redressed.get_child(0).look.shirt == "hoodie" and redressed.find_child("hood", true, false) != null,
		"looking as they chose (a woman's build, her hair in a bun), and as they change it, a hoodie on, while they're in the room",
		str(their_look))
	# The room browser of a player on this network finds the room by itself: its name, its host, who is in it, that it
	# has a password.
	main.net.report({"ask": "browse"})
	var browsed: Dictionary = await wait_for.call("browse", 10.0)
	var browsed_rooms: Array = browsed.get("rooms", [])
	check(browsed_rooms.size() == 1 and str(browsed_rooms[0].name) == str(main.net.rules.name) and str(browsed_rooms[0].host) == main.net.host_name and
		int(browsed_rooms[0].players) == 2 and bool(browsed_rooms[0].locked) and int(browsed_rooms[0].port) == port and str(browsed_rooms[0].address) == "127.0.0.1",
		"a player's room browser finds the room hosted on their network by itself: its name, host, players, and that it has a password",
		str(browsed_rooms) + str(browsed.get("problem", "")))
	# What they move moves here; what is changed here changes there.
	var bells_shared = main.find_instrument("bells")
	main.net.report({"ask": "move", "id": sync.id_of(bells_shared), "x": bells_shared.global_position.x + 1.0, "z": bells_shared.global_position.z - 0.5})
	var moved: Dictionary = await wait_for.call("moved", 10.0)
	await seconds(0.4)
	check(not moved.is_empty() and close_to.call([moved.place], [sync.place_of(bells_shared)]), "an instrument they carry and put down moves here too",
		"%s there, %s here" % [str(moved.get("place", [])), str(sync.place_of(bells_shared))])
	# What the host hasn't let joining players do stays as it is, and they're told: an instrument they move goes back;
	# the tempo they change, the room being the host's unless they're let.
	main.net.set_rules({"may": {"move": false, "sound": true, "room": false, "transport": true}})
	await seconds(0.4)
	var bells_was: Array = sync.place_of(bells_shared)
	main.net.report({"ask": "try_move", "id": sync.id_of(bells_shared), "x": bells_shared.global_position.x - 1.0, "z": bells_shared.global_position.z})
	var tried: Dictionary = await wait_for.call("try_move", 10.0)
	check(not tried.is_empty() and not bool(tried.may) and close_to.call([tried.place], [bells_was]) and close_to.call([sync.place_of(bells_shared)], [bells_was]) and
		tried.notices.any(func(n): return str(n).contains("move")),
		"an instrument a joining player moves, when the host hasn't let them, goes back where it was, and they're told", str(tried.get("notices", [])))
	main.net.set_rules({"may": {"move": true, "sound": true, "room": false, "transport": true}})
	var tempo_kept: float = main.tempo
	main.net.report({"ask": "try_tempo", "bpm": tempo_kept + 7.0})
	var tempo_tried: Dictionary = await wait_for.call("try_tempo", 10.0)
	check(not tempo_tried.is_empty() and absf(float(tempo_tried.tempo) - tempo_kept) < 0.01 and absf(main.tempo - tempo_kept) < 0.01 and
		tempo_tried.notices.any(func(n): return str(n).contains("room")),
		"and so does the tempo they change: the room is the host's to change, unless they let joining players",
		"%.2f there, %.2f here; %s" % [float(tempo_tried.get("tempo", 0.0)), main.tempo, str(tempo_tried.get("notices", []))])
	var drums_shared = main.find_instrument("drums")
	var bass_shared = main.find_instrument("bass")
	main.set_room_level(bass_shared, -4.5)
	audio.set_pattern_note(drums_shared.source_id, 7, 38, 1.0, 0.5, 1.0)
	main.set_tempo(101.0)
	main.room.set_surface("west", "curtain")
	await seconds(1.0)
	main.net.report({"ask": "state", "id": sync.id_of(drums_shared)})
	var there: Dictionary = await wait_for.call("state", 10.0)
	main.net.report({"ask": "state", "id": sync.id_of(bass_shared)})
	var bass_there: Dictionary = await wait_for.call("state", 10.0)
	check(not there.is_empty() and hash(there.state.pattern) == hash(audio.get_pattern(drums_shared.source_id)) and is_equal_approx(float(there.tempo), 101.0) and
		str(there.room.surfaces.west) == "curtain" and not bass_there.is_empty() and is_equal_approx(float(bass_there.state.room_db), -4.5),
		"a pattern edited here, a level in the room, the tempo and the room's walls change there too")
	# A note they play is heard here.
	var keys_shared = main.find_instrument("keys")
	var keys_before: float = await average_level(keys_shared.source_id, 0.2)
	main.net.report({"ask": "play", "id": sync.id_of(keys_shared), "note": 60})
	await seconds(0.12)
	var keys_during: float = await average_level(keys_shared.source_id, 0.25)
	await wait_for.call("played", 10.0)
	check(keys_during > 0.001 and keys_during > 4.0 * keys_before, "a note they play is heard here, from the instrument they play it on",
		"%.4f before, %.4f while they play" % [keys_before, keys_during])
	# The patterns, started here, start there at the same moment on the session's clock, and stay in step.
	main.set_sequence_running(false)
	await seconds(0.5)
	main.set_sequence_running(true)
	await seconds(3.5)
	main.net.report({"ask": "step"})
	var ahead_here: float = await TogetherGuest.ahead_of_session(main)
	var stepped: Dictionary = await wait_for.call("step", 10.0)
	var apart := float(stepped.get("ahead", 99.0)) - ahead_here
	# (within 8 ms: here both copies share one computer, the two working flat out, with no sound card to pace them)
	check(not stepped.is_empty() and bool(stepped.running) and absf(apart) < 8.0 and absf(ahead_here) < 8.0,
		"started here, the patterns start there at the same moment on the session's clock, and stay in step",
		"%+.1f ms apart (here %+.1f ms off the session's clock), %.1f ms there and back" % [apart, ahead_here, float(stepped.get("latency_ms", 0.0))])
	# A live input they switch on plays through the Speaker here: its sound (as it leaves their copy of it, after its
	# pedals, amp and inserts) comes over the network (silence, in these runs, with no sound card), and nobody else can
	# play through it meanwhile; switched off, it is free again.
	var speaker_shared = main.speaker
	main.net.report({"ask": "input", "id": sync.id_of(speaker_shared), "on": true})
	var switched: Dictionary = await wait_for.call("input", 10.0)
	await seconds(1.2)
	var flowing: Dictionary = audio.get_net_stats(speaker_shared.source_id)
	main.set_input(speaker_shared, true)  # (refused: theirs)
	check(bool(switched.get("on", false)) and int(speaker_shared.get_meta("fed_by", 0)) == guest_id and speaker_shared.played_by == "Guest" and
		int(flowing.get("frames", 0)) > 100 and int(flowing.get("lost", 1)) == 0 and not speaker_shared.input_on,
		"a live input they switch on plays through the Speaker here, its sound coming over the network, and nobody else can play through it meanwhile",
		"%d frames came, %d lost, %.1f ms held back" % [int(flowing.get("frames", 0)), int(flowing.get("lost", 0)), float(flowing.get("hold_ms", 0.0))])
	main.net.report({"ask": "input", "id": sync.id_of(speaker_shared), "on": false})
	await wait_for.call("input", 10.0)
	await seconds(0.8)
	main.set_input(speaker_shared, true)
	var mine_now: bool = speaker_shared.input_on and int(speaker_shared.get_meta("fed_by", 0)) == 1
	main.set_input(speaker_shared, false)
	check(speaker_shared.played_by == "" and mine_now and int(speaker_shared.get_meta("fed_by", 0)) == 0,
		"switched off there, it is free again: switched on here, its sound goes to them")
	# Their voice, from the input they choose for it, while they hold the talk key: heard here from their head.
	main.net.report({"ask": "talk"})
	var talked: Dictionary = await wait_for.call("talk", 10.0)
	await seconds(0.8)
	var their_voice: int = main.net._voices.get(guest_id, -1)
	var voice_came: Dictionary = audio.get_net_stats(their_voice) if their_voice >= 0 else {}
	var their_head: Vector3 = main.net.body_of(guest_id).global_position if main.net.body_of(guest_id) != null else Vector3.INF
	check(bool(talked.get("talking", false)) and bool(talked.get("live_input", false)) and their_voice >= 0 and int(voice_came.get("frames", 0)) > 50 and
		main.net._voice_out < 0 and not main.live_input,
		"their voice, while they hold the talk key, comes here from their body (this player has none chosen, so sends none)",
		"%d frames of their voice came" % int(voice_came.get("frames", 0)))
	# A Record room together: the transport everyone's, each player recording the tracks they have armed, and what they
	# record coming here, the audio's file and all.
	check(main.session.has_room(), "(the room hosted has a folder, for recordings to come to)")
	timeline.set_mode("record")
	await seconds(1.0)
	main.net.report({"ask": "transport"})
	var record_there: Dictionary = await wait_for.call("transport", 10.0)
	main.net.report({"ask": "arm", "id": sync.id_of(keys_shared), "on": true})
	var armed_there: Dictionary = await wait_for.call("arm", 10.0)
	main.net.report({"ask": "arm", "id": sync.id_of(speaker_shared), "on": true})
	await wait_for.call("arm", 10.0)
	await seconds(0.6)
	timeline.set_armed(keys_shared, true)  # (refused: theirs)
	check(str(record_there.get("mode", "")) == "record" and bool(armed_there.get("armed", false)) and int(keys_shared.get_meta("armed_by", 0)) == guest_id and
		not keys_shared.armed and int(speaker_shared.get_meta("fed_by", 0)) == guest_id and str(record_there.get("folder", "")).contains("Together"),
		"made a Record room here, it is one there too (in a folder of its own); a track they arm is theirs to record, not to be armed here",
		str(record_there.get("folder", "")))
	timeline.locate(16.0)
	await seconds(0.5)
	var keys_clips_before: int = keys_shared.clips.size()
	var keys_takes_before: Array = keys_shared.clips.map(func(c): return hash(c))
	timeline.toggle_record()
	await seconds(0.7)
	main.net.report({"ask": "transport"})
	var recording_there: Dictionary = await wait_for.call("transport", 10.0)
	main.net.report({"ask": "play", "id": sync.id_of(keys_shared), "note": 64})
	await wait_for.call("played", 10.0)
	await seconds(0.8)
	var playing_here: bool = timeline.playing and not timeline.recording
	timeline.toggle_record()  # (stopped, for everyone)
	var take_until := Time.get_ticks_msec() + 15000
	var audio_take := {}
	while Time.get_ticks_msec() < take_until:
		await process_frame
		var takes: Array = speaker_shared.clips.filter(func(c): return str(c.get("kind", "")) == "audio" and str(c.get("file", "")).contains("Guest"))
		if not takes.is_empty() and FileAccess.file_exists(timeline.file_path(takes.back())) and keys_shared.clips.any(func(c): return not keys_takes_before.has(hash(c))):
			audio_take = takes.back()
			break
	var is_new_take := func(c) -> bool:
		return not keys_takes_before.has(hash(c)) and str(c.get("kind", "")) == "midi" and c.notes.any(func(n): return int(n.note) == 64)
	var midi_take: Array = keys_shared.clips.filter(is_new_take)
	check(bool(recording_there.get("recording", false)) and playing_here and not midi_take.is_empty() and not audio_take.is_empty() and
		float(midi_take[0].start) >= 15.0 and not timeline.playing,
		"recording, started here, records their armed tracks there (this player's plays on): their notes, and their audio, its file sent here",
		"%s, %s" % [str(audio_take.get("file", "no audio take")), "a MIDI take from step %.1f" % float(midi_take[0].start) if not midi_take.is_empty() else "no MIDI take"])
	# Punching in and out over bar 2, after a bar's count-in (theirs to hear, recording): the session stops by itself once
	# punched out, back where it started; what they recorded is that bar's.
	main.settings.punch = true
	main.settings.count_in_bars = 1
	timeline.set_loop(true, 16.0, 32.0)
	await seconds(0.6)
	var punch_before: Array = keys_shared.clips.map(func(c): return hash(c))
	timeline.toggle_record()
	await seconds(3.2)
	main.net.report({"ask": "play", "id": sync.id_of(keys_shared), "note": 67})
	await wait_for.call("played", 10.0)
	var stop_until := Time.get_ticks_msec() + 10000
	while timeline.playing and Time.get_ticks_msec() < stop_until:
		await process_frame
	var stopped_itself: bool = not timeline.playing
	var punched := {}
	var punched_until := Time.get_ticks_msec() + 10000
	while punched.is_empty() and Time.get_ticks_msec() < punched_until:
		await process_frame
		for c in keys_shared.clips:
			if not punch_before.has(hash(c)) and str(c.get("kind", "")) == "midi" and c.notes.any(func(n): return int(n.note) == 67):
				punched = c
	main.settings.punch = false
	main.settings.count_in_bars = 0
	check(stopped_itself and not punched.is_empty() and float(punched.start) >= 15.9 and float(punched.start) + float(punched.length) <= 32.5 and
		is_equal_approx(timeline.playhead, 16.0),
		"punched in over bar 2 after a count-in, they record that bar alone, and the session stops by itself once punched out",
		"steps %.1f to %.1f" % [float(punched.get("start", -1.0)), float(punched.get("start", -1.0)) + float(punched.get("length", 0.0))])
	main.net.report({"ask": "arm", "id": sync.id_of(keys_shared), "on": false})
	await wait_for.call("arm", 10.0)
	main.net.report({"ask": "arm", "id": sync.id_of(speaker_shared), "on": false})
	await wait_for.call("arm", 10.0)
	# The timeline played from the playhead, in step there, round the loop.
	timeline.set_loop(true, 0.0, 32.0)
	timeline.locate(4.0)
	await seconds(0.4)
	timeline.toggle_play()
	await seconds(4.0)
	main.net.report({"ask": "step"})
	var timeline_here: float = await TogetherGuest.ahead_of_session(main)
	var timeline_there: Dictionary = await wait_for.call("step", 10.0)
	timeline.toggle_play()
	check(absf(float(timeline_there.get("ahead", 99.0)) - timeline_here) < 8.0 and absf(timeline_here) < 8.0,
		"played from the playhead here, the timeline plays there at the same moment, and in step round the loop",
		"%+.1f ms apart (here %+.1f ms off the session's clock)" % [float(timeline_there.get("ahead", 99.0)) - timeline_here, timeline_here])
	await seconds(0.5)
	timeline.set_mode("jam")
	await seconds(0.6)
	# Their connection lost (the host drops it, as a network can): they come back in by themselves.
	(main.net.multiplayer.multiplayer_peer as ENetMultiplayerPeer).disconnect_peer(guest_id)
	var back_until := Time.get_ticks_msec() + 30000
	var back_as := 0
	while Time.get_ticks_msec() < back_until and back_as == 0:
		await process_frame
		for player_id in main.net.players:
			if int(player_id) != 1 and int(player_id) != guest_id and str(main.net.players[player_id].name) == "Guest":
				back_as = int(player_id)
	await seconds(1.5)
	main.net.report({"ask": "transport"})
	var back_there: Dictionary = await wait_for.call("transport", 10.0)
	check(back_as != 0 and main.net.players.size() == 2 and not back_there.is_empty() and main.net.body_of(back_as) != null,
		"their connection lost, they come back in by themselves", "back as player %d" % back_as)
	if back_as != 0:
		guest_id = back_as
	# They leave: their body goes.
	main.net.report({"ask": "leave"})
	var left_until := Time.get_ticks_msec() + 8000
	while main.net.players.size() > 1 and Time.get_ticks_msec() < left_until:
		await process_frame
	check(main.net.players.size() == 1 and main.net.body_of(guest_id) == null, "when they leave, their body goes")
	main.net.leave()
	await seconds(0.5)
	if OS.is_process_running(guest_run):
		OS.kill(guest_run)
	check(main.net.role == "" and not main.net.is_playing_together(), "and the session ends")
	# Meeting through a session server (one started here, on this computer alone, as someone would run one on a machine
	# the internet reaches): hosted over the internet, the room is given a code; a player joins with it, the two
	# computers talking directly, and another by way of the server's relay, as where they can't, the sound too.
	var server_program := ProjectSettings.globalize_path("res://").path_join("../audio_core/build/studiosim-session-server" +
		(".exe" if OS.get_name() == "Windows" else "")).simplify_path()
	var server_port := port + 10
	var server_run := OS.create_process(server_program, ["--port", str(server_port), "--bind", "127.0.0.1", "--quiet"]) if \
		FileAccess.file_exists(server_program) else -1
	# And a room list of the checks' own (services/room-list's stand-in, on this computer): hosted over the internet,
	# the room is put on it, for every player's room browser.
	var list_port := port + 20
	var list_run := OS.create_process("python" if OS.get_name() == "Windows" else "python3", ["-I", ProjectSettings.globalize_path("res://").path_join(
		"../services/room-list/stand_in.py").simplify_path(), "--port", str(list_port)])
	main.net.room_list.address = "http://127.0.0.1:%d" % list_port
	await seconds(0.6)
	main.settings.session_server = "127.0.0.1:%d" % server_port
	main.together_page._internet.button_pressed = true
	hosted = main.together_page.host(port, "127.0.0.1")
	main.together_page._internet.button_pressed = false
	var code_until := Time.get_ticks_msec() + 10000
	while main.net.meeting != null and main.net.meeting.state not in ["hosted", ""] and Time.get_ticks_msec() < code_until:
		await process_frame
	var code: String = main.net.meeting.code if main.net.meeting != null else ""
	main.together_page._refresh()
	check(server_run > 0 and hosted == "" and preload("res://scripts/meeting.gd").is_code(code) and main.together_page._where.text.contains(code) and
		main.net.router == "", "hosted over the internet with a session server, the room is given a code to join with (no router asked, in these runs)",
		code if code != "" else (main.net.meeting.problem if main.net.meeting != null else server_program))
	var meet_args := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "--script", "res://tests/together_guest.gd", "--", "--silent",
		"--join=" + code.to_lower(), "--server=127.0.0.1:%d" % server_port, "--room-list=http://127.0.0.1:%d" % list_port]
	guest_run = OS.create_process(OS.get_executable_path(), meet_args)
	joined = await wait_for.call("joined", 45.0)
	check(not joined.is_empty() and not bool(joined.get("by_relay", true)) and main.net.players.size() == 2,
		"another player joins with the code (typed in small letters), the two computers talking directly", str(joined.get("status", "")))
	main.net.report({"ask": "browse"})
	browsed = await wait_for.call("browse", 10.0)
	var internet_rooms: Array = browsed.get("internet", [])
	check(list_run > 0 and main.net.room_list.listed and internet_rooms.size() == 1 and str(internet_rooms[0].name) == str(main.net.rules.name) and
		str(internet_rooms[0].address) == "127.0.0.1" and int(internet_rooms[0].port) == port and int(internet_rooms[0].players) == 2 and
		not bool(internet_rooms[0].open), "hosted over the internet, the room is on the internet's room list for every player's browser (its router not asked, in these runs)",
		str(internet_rooms) + str(browsed.get("internet_problem", "")))
	# The room full (two at most, and two in it): another player is turned away. And a player the host asks to leave
	# is out of the session, their copy of the game knowing it.
	main.net.set_rules({"most": 2})
	var third := OS.create_process(OS.get_executable_path(), guest_args)
	var third_until := Time.get_ticks_msec() + 45000
	while OS.is_process_running(third) and Time.get_ticks_msec() < third_until:
		await process_frame
	check(not OS.is_process_running(third) and OS.get_process_exit_code(third) == 3 and main.net.players.size() == 2,
		"with the room full, another player is turned away", "it ended with %d" % OS.get_process_exit_code(third))
	main.net.set_rules({"most": 8})
	main.net.remove_player(int(joined.get("me", 0)))
	left_until = Time.get_ticks_msec() + 10000
	while (main.net.players.size() > 1 or OS.is_process_running(guest_run)) and Time.get_ticks_msec() < left_until:
		await process_frame
	check(main.net.players.size() == 1 and not OS.is_process_running(guest_run), "a player the host asks to leave is out of the session",
		"%d in it" % main.net.players.size())
	if OS.is_process_running(guest_run):
		OS.kill(guest_run)
	guest_run = OS.create_process(OS.get_executable_path(), meet_args + ["--relay"])
	joined = await wait_for.call("joined", 45.0)
	guest_id = int(joined.get("me", 0))
	var relay_seen := -1
	if main.net.players.has(guest_id):
		relay_seen = (main.net.multiplayer.multiplayer_peer as ENetMultiplayerPeer).get_peer(guest_id).get_remote_port()
	var relays: Array = main.net.meeting._relays if main.net.meeting != null else []
	main.net.report({"ask": "input", "id": sync.id_of(main.speaker), "on": true})
	await wait_for.call("input", 10.0)
	await seconds(1.2)
	flowing = audio.get_net_stats(main.speaker.source_id)
	check(not joined.is_empty() and bool(joined.get("by_relay", false)) and relays.size() == 1 and relay_seen == int(relays[0][0]) and
		int(flowing.get("frames", 0)) > 100,
		"and another by way of the session server's relay, as where the two can't reach each other: the session, and its sound",
		"from the relay's port %d; %d frames came, %d lost" % [relay_seen, int(flowing.get("frames", 0)), int(flowing.get("lost", 0))])
	main.net.report({"ask": "input", "id": sync.id_of(main.speaker), "on": false})
	await wait_for.call("input", 10.0)
	main.net.report({"ask": "leave"})
	left_until = Time.get_ticks_msec() + 8000
	while main.net.players.size() > 1 and Time.get_ticks_msec() < left_until:
		await process_frame
	main.net.leave()
	main.settings.session_server = ""
	main.net.room_list.look(true)
	var off_until := Time.get_ticks_msec() + 8000  # (a fetch can go out before the room is taken off: the next comes 5 s later)
	await seconds(1.0)
	while not main.net.room_list.found().is_empty() and Time.get_ticks_msec() < off_until:
		await process_frame
	check(main.net.room_list.problem == "" and main.net.room_list.found().is_empty(), "the session over, the room is taken off the room list",
		str(main.net.room_list.found()) + main.net.room_list.problem)
	main.net.room_list.look(false)
	main.net.room_list.address = ""
	await seconds(0.5)
	for each in [guest_run, server_run, list_run]:
		if each > 0 and OS.is_process_running(each):
			OS.kill(each)
	timeline.set_mode("record")
	main.show_title()
	await frames(3)
	await click(title.buttons.new.get_global_rect().get_center())
	await frames(2)
	rooms._name.text = "Empty recording room"
	rooms._check_name()
	rooms._record.button_pressed = true
	rooms._template_list.select(1)
	rooms._on_template_chosen()
	await click(rooms._create.get_global_rect().get_center())
	if session.is_asking():
		session._confirm.custom_action.emit(&"discard")
	await seconds(0.8)
	check(session.room_name == "Empty recording room" and timeline.is_record() and not timeline.playing and not timeline.loop_on and
		is_equal_approx(main.tempo, 90.0) and main.instruments.is_empty(), "the empty room in Record mode starts stopped, nothing looping, at 90 BPM",
		"%.0f BPM" % main.tempo)

	await _check_inputs_kept()
	print("The tutorial")
	var tutorial = main.tutorial
	var step_named := func(title: String) -> int: return tutorial._steps.map(func(s): return s.title).find(title)
	main.show_title()
	await frames(3)
	await click(title.buttons.tutorial.get_global_rect().get_center())
	await frames(3)
	check(tutorial.is_running() and tutorial.step_title() == "Make a room" and rooms.is_open() and rooms._name.text.begins_with("Tutorial room") and
		rooms._record.button_pressed and rooms._chosen_template().get("path", "") == main.library.EMPTY_TEMPLATE and tutorial._card.visible,
		"Tutorial on the title screen starts it: the New room page filled in, a Record room from the empty template", rooms._name.text)
	var card_clear: bool = not tutorial._card.get_global_rect().intersects(rooms._name.get_global_rect()) and \
		not tutorial._card.get_global_rect().intersects(rooms._create.get_global_rect())
	await click(rooms._create.get_global_rect().get_center())
	if session.is_asking():
		session._confirm.custom_action.emit(&"discard")
	await seconds(2.0)  # (into the room, the step shown done a moment)
	check(card_clear and session.room_name.begins_with("Tutorial room") and tutorial.step_title() == "Look and walk",
		"its card clear of the name and Create room; made, the room is the tutorial's, and it goes on to looking and walking", tutorial.step_title())
	player.place(player.global_position + Vector3(2.0, 0.0, 0.0), player.yaw)
	await seconds(1.2)
	check(tutorial.step_title() == "Add an instrument" and tutorial._text.text.contains(main.bindings.label("add")),
		"walked a little way, it goes on to adding an instrument, naming the key as it is bound", tutorial._text.text)
	main.instrument_menu.create("drums")
	await seconds(1.2)
	var asked_put_down: bool = tutorial.step_title() == "Put it down"
	player._grab_or_drop()
	await seconds(1.2)
	check(asked_put_down and tutorial.step_title() == "Play it" and main.instruments.size() == 1, "picked, then put down, it goes on to playing it",
		tutorial.step_title())
	tutorial._skip.pressed.emit()
	await frames(2)
	var skipped: String = tutorial.step_title()
	tutorial._back.pressed.emit()
	await frames(2)
	check(skipped == "Give it a pattern" and tutorial.step_title() == "Play it", "Skip goes on a step, Back goes back one")
	main.mixer.open()
	tutorial._go(step_named.call("Mix"))
	await frames(3)
	var mix_card: Rect2 = tutorial._card.get_global_rect()
	main.set_instrument_level(main.instruments[0], -6.0)
	await seconds(1.2)
	check(mix_card.position.y < 10.0 and tutorial._small_title.visible and tutorial.step_title() == "Back to the room",
		"over the mix window its card is smaller, at the top; a fader moved, it goes on", tutorial.step_title())
	main.mixer.close()
	timeline.set_mode("jam")
	tutorial._go(step_named.call("The edit window"))
	var jam_skips: String = tutorial.step_title()
	timeline.set_mode("record")
	tutorial._go(step_named.call("Save it"))
	session.save()
	await seconds(1.2)
	check(jam_skips == "Save it" and tutorial.step_title() == "That's the tour", "in a Jam room the recording steps are passed over; saved, it goes on to the end",
		jam_skips)
	tutorial._end.pressed.emit()
	check(not tutorial.is_running() and not tutorial._card.visible, "End puts the tutorial away")

	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(failures)
