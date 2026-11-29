extends RefCounted
# The crunchy guitar demo: the same DI as the clean one, into the combo's crunch head, its gain turned up as it plays,
# then an overdrive pedal, a delay in its effects loop (in time with the room's 120 BPM) and a reverb switched on, a
# phrase each.

const Guitar := preload("guitar.gd")


func run(r) -> void:
	var main = r.main
	var g := Guitar.new()
	var amp = await g.stage(r, "crunch", {"gain": 3.0, "bass": 5.5, "mid": 6.0, "treble": 6.0, "presence": 5.5, "master": 5.0})
	var drive: int = main.add_pedal(amp, "overdrive")
	var delay: int = main.add_pedal(amp, "delay", -1, true)
	var verb: int = main.add_pedal(amp, "reverb", -1, true)
	for setting in [[drive, 0, 5.5], [drive, 1, 5.5], [drive, 2, 5.0],
			[delay, 4, 1.0], [delay, 0, 3.0 / 7.0 * 10.0], [delay, 1, 3.5], [delay, 2, 3.5],  # (Sync on: a dotted eighth)
			[verb, 0, 5.0], [verb, 2, 3.5]]:
		main.set_pedal_control(amp, setting[0], setting[1], setting[2])
	for pedal in [drive, delay, verb]:
		main.set_pedal_on(amp, pedal, false)
	main.set_pedalboard_open(true)
	var panel = main.amp_panel
	await r.frames(2)

	r.camera(g.amp_at + Vector3(-1.4, 1.2, 2.4), g.amp_at + Vector3(0.0, 0.35, 0.0), 50.0)
	await r.frames(10)
	r.start()
	r.live_input(amp, Guitar.DI, Guitar.IN)
	r.caption("The same guitar, into the amp's crunch setting, with pedals")
	await r.glide(g.amp_at + Vector3(-0.85, 0.7, 1.25), g.amp_at + Vector3(0.05, 0.3, 0.0), Guitar.phrase(1) - 0.6, 52.0)

	await r.until(Guitar.phrase(1) - 0.4)
	panel.open(amp)
	await r.until(Guitar.phrase(1))
	r.caption("Gain up: the amp breaks up into crunch")
	await r.seconds(1.0)
	await r.turn(panel._knobs["gain"], func(v: float) -> void: main.set_amp_control(amp, "gain", v), 3.0, 7.0, 4.5)

	await _switch_on(r, panel, amp, drive, Guitar.phrase(2))
	r.caption("An overdrive pedal in front of it")

	await _switch_on(r, panel, amp, delay, Guitar.phrase(3))
	r.caption("A delay, in time with the tempo")

	await _switch_on(r, panel, amp, verb, Guitar.phrase(4))
	r.caption("And a reverb")
	await r.until(Guitar.phrase(4) + 2.5)
	r.hide_pointer()
	panel.close()
	r.camera(g.amp_at + Vector3(0.0, 1.5, 1.4), g.amp_at + Vector3(0.0, 0.45, 0.0), 58.0)
	r.caption("Heard in the room, from wherever you stand")
	await r.glide(g.amp_at + Vector3(-1.9, 1.6, 3.4), g.amp_at + Vector3(0.0, 0.45, 0.0), 5.5, 56.0)

	await r.until(Guitar.END - 2.0)
	r.caption("")
	await r.until(Guitar.END + 1.0)  # (the delay's and the reverb's tails)
	r.stop()


## A pedal chosen on the board, then switched on just before the phrase starting at `at`.
func _switch_on(r, panel, amp, pedal: int, at: float) -> void:
	await r.until(at - 2.0)
	await r.click(panel._tiles[pedal].panel, func() -> void: panel.selected = pedal)
	await r.until(at - 0.75)
	await r.click(panel._pedal_switch, func() -> void: r.main.set_pedal_on(amp, pedal, true))
