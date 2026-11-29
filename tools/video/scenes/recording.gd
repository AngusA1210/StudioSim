extends RefCounted
# The recording and editing demo, in a Record room at the tempo of Andrew's DI (120 BPM): the drum machine's groove as
# a MIDI clip, and a guitar combo armed to record, its DI kept as well. The guitar recorded (video/sources/
# guitar_di.wav, played into it as it records: a silent bar, then a phrase), its clip trimmed to the phrase, copied
# after itself and faded out; then played back, re-amped from its DI, the amp's head changed to crunch for the copy.

const DI := "guitar_di.wav"
const BAR := 2.0  # seconds, at 120 BPM


func run(r) -> void:
	var main = r.main
	var timeline = main.timeline
	await r.seconds(1.0)
	var folder: String = r.out + "rooms"
	DirAccess.make_dir_recursive_absolute(folder)
	var problem: String = main.session.create("Recording demo %d" % int(Time.get_unix_time_from_system()), folder,
		main.library.DEFAULT_TEMPLATE, {}, null, "record")
	if problem != "":
		r._fail("the room couldn't be made: " + problem)
		return
	await r.seconds(0.5)
	main.title.enter()
	while main.title.is_open():
		await r.process_frame
	await r.seconds(0.6)

	# The room: the drum machine alone of the band, its groove written out as a clip of three times round (twelve bars);
	# a guitar combo beside it.
	var drums = main.find_instrument("drums")
	for inst in main.instruments.duplicate():
		if inst != drums:
			main.remove_instrument(inst)
	main.set_tempo(120.0)
	main.set_room_brightness(3.0)
	main.player.avatar.visible = false
	for setting in [["count_in_bars", 0], ["preroll_bars", 0], ["postroll_bars", 0], ["loop_record", false], ["punch", false],
			["insertion_follows", false], ["click", false]]:
		main.settings.set(setting[0], setting[1])
	if timeline.playing:  # (a Record room plays as it is entered)
		timeline.stop()
	timeline.locate(0.0)
	timeline.set_loop(false)
	timeline.grid = 4
	var groove: Array = main.audio.get_pattern(drums.source_id)
	var notes := []
	for round in 3:
		for n in groove:
			if float(n.get("chance", 1.0)) >= 1.0:  # (the hits it always plays)
				notes.append({"step": float(n.step) + round * 64.0, "length": float(n.length), "note": int(n.note),
					"velocity": float(n.velocity)})
	main.audio.set_pattern(drums.source_id, [])
	drums.clips = [{"kind": "midi", "name": "Drums 1", "start": 0.0, "length": 192.0, "notes": notes}]
	timeline.sync(drums)
	var amp = main.add_instrument("guitar_combo", Vector3(2.4, 0.0, -2.8))
	amp.face(Vector3(0.5, 0.0, 2.5))
	main.set_amp_voice(amp, "clean", true, "1x12", true, "american_vintage")
	var knobs := {"gain": 4.0, "bass": 5.5, "mid": 5.0, "treble": 6.0, "presence": 5.0, "master": 5.0}
	for knob in knobs:
		main.set_amp_control(amp, knob, knobs[knob])
	main.set_keep_di(amp, true)
	main.set_input_channel(amp, 0)
	main.set_pedalboard_open(false)
	r.camera(Vector3(1.5, 2.4, 2.0), Vector3(1.5, -0.5, -2.1), 62.0)  # (the drums and the amp above the window)
	main.edit_window.open()
	var view = main.edit_window.view
	await r.seconds(0.5)

	r.start()
	r.caption("A Record room: tracks and clips on a timeline, as in a DAW")
	await r.seconds(1.6)
	var row: int = view.tracks().find(amp)
	var arm_at: Vector2 = view.get_global_rect().position + Vector2(88.0, view.row_top(row) + 37.5)
	await r.click_at(arm_at, func() -> void: timeline.set_armed(amp, true))
	r.caption("Arm a track, and record")
	await r.seconds(0.6)
	var record_at := [0.0]
	await r.click(main.edit_window._record, func() -> void:
		var why: String = timeline.start_recording()
		if why != "":
			print("RECORDING DIDN'T START: ", why)
		r.live_input(amp, DI, 0.0, 0.0, -1.0, false)  # (armed: heard as it records, its input switch left off)
		record_at[0] = r.frame / float(r.fps))
	await r.seconds(1.2)
	r.caption("The guitar recorded as it's played, its DI kept as well")
	r.hide_pointer()
	await r.until(record_at[0] + 5 * BAR + 0.3)
	await r.click(main.edit_window._record, func() -> void: timeline.toggle_record())
	for wait in 60:
		await r.frames(2)
		if not timeline._taking and not amp.clips.is_empty():
			break
	timeline.set_armed(amp, false)
	if amp.clips.is_empty():
		r._fail("nothing was recorded")
		return

	# Edited: chosen, its silent bar trimmed off the front and its ring off the end, copied after itself, faded out.
	r.caption("Then edit it: trim, copy, split and fade clips, and undo any of it")
	await r.click_at(_clip_point(r, amp, 0, 0.6), func() -> void: view.chosen = [{"inst": amp, "clip": amp.clips[0]}])
	await r.seconds(0.3)
	var span: Vector2 = timeline.clip_steps(amp.clips[0])
	await r.drag(_edge_point(r, amp, span.x, 3.0), _edge_point(r, amp, 16.0, 3.0), func(t: float) -> void:
		timeline.trim_clip(amp, 0, "start", lerpf(span.x, 16.0, t), false), 1.0)
	timeline.trim_clip(amp, 0, "start", 16.0)
	span = timeline.clip_steps(amp.clips[0])
	await r.drag(_edge_point(r, amp, span.y, -3.0), _edge_point(r, amp, 80.0, -3.0), func(t: float) -> void:
		timeline.trim_clip(amp, 0, "end", lerpf(span.y, 80.0, t), false), 0.6)
	timeline.trim_clip(amp, 0, "end", 80.0)
	await r.seconds(0.3)
	view.chosen = [{"inst": amp, "clip": amp.clips[0]}]
	main.edit_window.duplicate_selected()  # (Cmd-D)
	r.caption("Then edit it: trim, copy, split and fade clips, and undo any of it")
	await r.seconds(0.9)
	var copy: int = amp.clips.size() - 1
	var end_step: float = timeline.clip_steps(amp.clips[copy]).y
	var corner: Vector2 = view.get_global_rect().position + Vector2(view.x_of(end_step) - 4.0, view.row_top(row) + 6.0)
	await r.drag(corner, corner - Vector2(view.zoom * 6.0, 0.0), func(t: float) -> void:
		timeline.set_fade(amp, copy, "fade_out", 1.5 * t, false), 0.9)
	timeline.set_fade(amp, copy, "fade_out", 1.5)
	await r.seconds(0.5)

	# Played back from bar 2, re-amped from its DI; the head changed to crunch as the copy starts.
	main.set_reamp(amp, true)
	timeline.locate(16.0)
	view.chosen = []
	var play_at := [0.0]
	await r.click(main.edit_window._play, func() -> void:
		main.toggle_transport()
		play_at[0] = r.frame / float(r.fps))
	r.caption("Played back through the amp from its DI: re-amped, as it is now")
	await r.until(play_at[0] + 4 * BAR - 2.2)
	main.edit_window.close()  # (the amp's panel in its place for a moment: the window would cover it)
	main.amp_panel.open(amp)
	await r.until(play_at[0] + 4 * BAR - 0.75)
	await r.click(main.amp_panel._head_choice, func() -> void:
		main.set_amp_voice(amp, "crunch", true, "1x12", true, "american_vintage"))
	r.caption("So the amp can change after it's recorded: the copy, now through its crunch head")
	await r.turn(main.amp_panel._knobs["gain"], func(v: float) -> void: main.set_amp_control(amp, "gain", v), 4.0, 6.5, 1.2)
	await r.until(play_at[0] + 8 * BAR - 1.4)
	r.hide_pointer()
	main.amp_panel.close()
	main.edit_window.open()
	await r.until(play_at[0] + 8 * BAR + 0.6)
	main.toggle_transport()
	r.caption("")
	await r.seconds(1.0)
	r.stop()


## A point on a clip, `along` the way from its start to its end, in its row: on the screen, for the pointer.
static func _clip_point(r, inst, index: int, along: float) -> Vector2:
	var view = r.main.edit_window.view
	var span: Vector2 = r.main.timeline.clip_steps(inst.clips[index])
	var row: int = view.tracks().find(inst)
	return view.get_global_rect().position + Vector2(lerpf(view.x_of(span.x), view.x_of(span.y), along),
		view.row_top(row) + view.ROW * 0.62)


## A point at a step on a track's row (`inward` pixels from it, toward the clip), where its edge is taken hold of.
static func _edge_point(r, inst, step: float, inward: float) -> Vector2:
	var view = r.main.edit_window.view
	var row: int = view.tracks().find(inst)
	return view.get_global_rect().position + Vector2(view.x_of(step) + inward, view.row_top(row) + view.ROW * 0.62)
