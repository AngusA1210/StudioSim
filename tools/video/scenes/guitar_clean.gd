extends RefCounted
# The clean guitar demo. Andrew's DI (video/sources/guitar_di.wav: 120 BPM in 4/4, a silent bar, sixteen bars played,
# a silent bar) into a combo amp on its clean head, a mic on its speaker; each four-bar phrase shows one thing.

const Guitar := preload("guitar.gd")


func run(r) -> void:
	var main = r.main
	var g := Guitar.new()
	var amp = await g.stage(r, "clean", {"gain": 4.0, "bass": 5.5, "mid": 5.0, "treble": 5.5, "presence": 5.0, "master": 5.0})
	var mic = g.mic
	main.set_pedalboard_open(false)

	r.camera(g.amp_at + Vector3(-2.4, 1.6, 3.6), g.amp_at + Vector3(0.0, 0.4, 0.0), 50.0)
	await r.frames(10)
	r.start()
	r.live_input(amp, Guitar.DI, Guitar.IN)
	r.caption("A guitar, played into an interface's instrument input")
	await r.glide(g.amp_at + Vector3(-1.4, 1.2, 2.4), g.amp_at + Vector3(0.0, 0.35, 0.0), Guitar.phrase(1) - 0.3)

	await r.until(Guitar.phrase(1))
	r.caption("Into a combo amp on its clean setting, a mic on its speaker")
	await r.glide(g.amp_at + Vector3(-0.85, 0.7, 1.25), g.amp_at + Vector3(0.05, 0.3, 0.0), 6.5, 52.0)

	await r.until(Guitar.phrase(2))
	main.amp_panel.open(amp)
	r.caption("Its head, its cabinet and speaker, and its knobs, as on the amp")
	await r.seconds(1.5)
	var panel = main.amp_panel
	await r.turn(panel._knobs["bass"], func(v: float) -> void: main.set_amp_control(amp, "bass", v), 5.5, 6.5, 1.6)
	await r.seconds(0.8)
	await r.turn(panel._knobs["treble"], func(v: float) -> void: main.set_amp_control(amp, "treble", v), 5.5, 7.0, 1.8)
	await r.until(Guitar.phrase(3) - 0.6)
	r.hide_pointer()
	panel.close()

	await r.until(Guitar.phrase(3))
	main.set_monitor("mix")  # (what the mic hears, alone)
	main.set_input(mic, true)
	main.set_soloed(mic, true)
	main.mic_panel.open(mic)
	r.caption("Heard through the mic: brighter at the speaker's centre, darker toward its edge")
	await r.seconds(1.8)
	await g.slide_mic(r, 0.0, 0.11, 4.0)
	await r.until(Guitar.phrase(4))
	main.mic_panel.close()
	main.set_soloed(mic, false)
	main.set_monitor("room")
	r.camera(g.amp_at + Vector3(0.0, 1.5, 1.4), g.amp_at + Vector3(0.0, 0.45, 0.0), 58.0)
	r.caption("Or heard in the room, from wherever you stand")
	await r.glide(g.amp_at + Vector3(-1.9, 1.6, 3.4), g.amp_at + Vector3(0.0, 0.45, 0.0), 7.6, 56.0)

	await r.until(Guitar.END - 3.0)
	r.caption("")
	await r.until(Guitar.END)
	r.stop()
