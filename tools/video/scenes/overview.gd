extends RefCounted
# The overview, for the website's home page: about a minute of the default room's band (A minor, F, C, G at 92 BPM),
# its drum machine swapped for a miked studio kit and the keys played over it (tools/video/keys_part.mid), a part of
# the app in each four bars: the title screen and the room, the room's surfaces, the mics, a guitar through an amp
# (Andrew's DI, at its own 120 BPM, the band stopped for it), the mix window, and the last chord.

const KEYS := "keys_part.mid"
const DI := "guitar_di.wav"
const BAR := 4 * 60.0 / 92.0
const IN := 0.5  # where the band starts, seconds into the video
const AU_DELAY := "AU:61756678:64656c79:6170706c"  # (Apple's own plug-ins, on every Mac)
const AU_REVERB := "AU:61756678:72766232:6170706c"
const AU_EQ := "AU:61756678:6e626571:6170706c"
const AU_DYNAMICS := "AU:61756678:64636d70:6170706c"
const GUITAR_FROM := 10.0  # the DI's second phrase (its bars 6 to 9)
const GUITAR_LENGTH := 8.0
const DEFAULT_SURFACES := {"floor": "wood_floor", "ceiling": "ceiling_tile", "north": "brick", "south": "drywall",
	"east": "curtain", "west": "wood"}


## Where bar n of the band begins, seconds into the video (bars 1 to 12, before the guitar).
static func bar_at(n: int) -> float:
	return IN + (n - 1) * BAR


func run(r) -> void:
	var main = r.main
	await r.seconds(1.0)  # (on the title screen, the room behind it)
	main.set_sequence_running(false)
	main.set_tempo(92.0)
	main.set_room_brightness(3.0)
	main.set_mic_view("behind")
	main.mic_panel._guide.visible = false
	main.title._status.visible = false  # (the title's foot: the sound device, and which build this is)
	main.title._version.visible = false
	for surface in DEFAULT_SURFACES:
		main.room.set_surface(surface, DEFAULT_SURFACES[surface])

	# The drum machine's groove on a studio kit, miked close; a guitar combo with pedals and a mic; reverb on an aux.
	var machine = main.find_instrument("drums")
	var groove = main.audio.get_pattern(machine.source_id)
	var groove_steps: int = main.audio.get_pattern_steps(machine.source_id)
	main.remove_instrument(machine)
	var kit = main.add_instrument("studio_drums", Vector3(0.5, 0.0, -3.4), true)
	kit.face(Vector3(0.0, 0.0, 3.6))
	main.audio.set_pattern_steps(kit.source_id, groove_steps)
	main.audio.set_pattern(kit.source_id, groove)
	await r.frames(4)
	var kit_mics: Array = await main.mic_kit(kit, "close")
	main.set_room_level(kit, -14.0)  # (the kit played softer in the room: its close mics were set for that)
	var amp = main.add_instrument("guitar_combo", Vector3(5.6, 0.0, 3.3))
	amp.face(Vector3(1.0, 0.0, 0.8))
	main.set_amp_voice(amp, "crunch", true, "1x12", true, "american_vintage")
	var knobs := {"gain": 6.5, "bass": 5.5, "mid": 6.0, "treble": 6.0, "presence": 5.5, "master": 5.0}
	for knob in knobs:
		main.set_amp_control(amp, knob, knobs[knob])
	var drive: int = main.add_pedal(amp, "overdrive")
	var delay: int = main.add_pedal(amp, "delay", -1, true)
	var verb: int = main.add_pedal(amp, "reverb", -1, true)
	for setting in [[delay, 4, 1.0], [delay, 0, 3.0 / 7.0 * 10.0], [delay, 1, 3.5], [delay, 2, 3.0], [verb, 2, 3.5]]:
		main.set_pedal_control(amp, setting[0], setting[1], setting[2])
	for pedal in [drive, delay, verb]:
		main.set_pedal_on(amp, pedal, true)
	main.set_pedalboard_open(true)
	await r.frames(2)
	var speaker: Dictionary = amp.speakers_in_room()
	var cone: Vector3 = speaker.cones[0]
	var toward: Vector3 = speaker.facing
	var amp_mic = main.add_instrument("mic_dynamic", cone + toward * 0.12)
	await r.frames(2)
	main.set_mic_spot(amp_mic, cone.x + toward.x * 0.12, cone.z + toward.z * 0.12)
	main.set_mic_height(amp_mic, cone.y)
	main.aim_mic_at(amp_mic, cone)
	main.set_muted(amp, true)  # (silent until its turn)
	var keys = main.find_instrument("keys")
	var aux = main.add_aux("Reverb")
	main.set_insert(aux, 0, AU_REVERB)
	main.set_insert(keys, 0, AU_EQ)
	main.set_insert(keys, 1, AU_DELAY)
	main.set_insert(main.find_instrument("bass"), 0, AU_DYNAMICS)
	main.set_send(keys, 0, aux, -12.0)
	main.set_send(main.find_instrument("pad"), 0, aux, -9.0)
	for mic in kit_mics:
		if mic.display_name.begins_with("Snare Top") or mic.display_name.begins_with("OH"):
			main.set_send(mic, 0, aux, -15.0)
	main.set_instrument_level(main.find_instrument("bass"), -3.0)
	main.set_instrument_level(main.find_instrument("pad"), -6.5)
	main.set_instrument_level(main.find_instrument("bells"), -9.0)
	main.player.avatar.visible = false
	await r.seconds(1.0)

	# The music, each part at its own sample: the band, the keys over it, the band stopped for the guitar and back.
	var band_back := bar_at(13) + GUITAR_LENGTH + 0.6
	var last := band_back + 4 * BAR
	r.start()
	r.at_time(IN, func() -> void: main.set_sequence_running(true))
	r.play_midi(keys, KEYS, IN, 4 * BAR, 8 * BAR)  # (its stabs: bars 5 to 8 of the part)
	r.play_midi(keys, KEYS, bar_at(5), 8 * BAR, 12 * BAR)  # (its melody)
	r.play_midi(keys, KEYS, bar_at(9), 4 * BAR, 8 * BAR)
	r.at_time(bar_at(13), func() -> void:
		main.set_sequence_running(false)
		main.set_tempo(120.0)  # (the guitar's, for the delay)
		main.set_muted(amp, false))
	r.live_input(amp, DI, bar_at(13), GUITAR_FROM, GUITAR_LENGTH)
	r.at_time(band_back, func() -> void:
		main.set_muted(amp, true)
		main.set_tempo(92.0)
		main.set_sequence_running(true))
	r.play_midi(keys, KEYS, band_back, 8 * BAR, 12 * BAR)
	r.at_time(last, func() -> void: main.set_sequence_running(false))
	r.play_midi(keys, KEYS, last, 12 * BAR, 14 * BAR)  # (the last chord)

	# The title screen, the band playing behind it; then into the room, among the instruments.
	await r.until(bar_at(2) - 0.3)
	main.title.enter()
	while main.title.is_open():  # (until it cuts to the room, under its fade)
		await r.process_frame
	main.player.place(Vector3(-6.0, 0.0, 4.4), 0.0)
	r.camera(Vector3(-1.4, 1.8, 4.6), Vector3(0.9, 0.9, -2.4), 64.0)
	r.caption("A room of instruments, each heard from where it stands")
	await r.glide(Vector3(2.4, 1.55, 0.7), Vector3(0.3, 0.9, -3.4), bar_at(5) - bar_at(2) - 0.3, 60.0)

	# The room's surfaces made concrete, one by one, on the menu's Room page: the room rings on.
	await r.until(bar_at(5))
	main.menu.open(1)
	r.caption("Shape the room: its size, its walls, what each surface is made of")
	await r.seconds(0.6)
	for surface in ["ceiling", "north", "south"]:  # (those in sight on the page; the others after them)
		var choice: Control = main.menu._surface_choices[surface]
		var make_concrete := func() -> void:
			main.room.set_surface(surface, "concrete")
			main.menu._refresh_room()
		await r.click(choice, make_concrete, 0.5)
		await r.seconds(0.35)
	for surface in ["east", "west"]:
		main.room.set_surface(surface, "concrete")
	await r.until(bar_at(8) - 0.4)
	r.hide_pointer()
	main.menu.close()
	r.camera(Vector3(-6.2, 2.6, 4.4), Vector3(1.5, 0.5, -1.5), 62.0)
	await r.glide(Vector3(-5.0, 2.3, 3.4), Vector3(1.5, 0.5, -1.8), bar_at(9) - bar_at(8), 62.0)

	# The kit's mics, and the view from behind one of its overheads.
	await r.until(bar_at(9))
	for surface in DEFAULT_SURFACES:
		main.room.set_surface(surface, DEFAULT_SURFACES[surface])
	r.camera(Vector3(2.1, 1.6, -0.9), Vector3(0.5, 0.7, -3.4), 54.0)
	r.caption("Mic it as a studio would: real models, patterns and placement")
	await r.glide(Vector3(1.4, 1.35, -1.7), Vector3(0.4, 0.65, -3.5), 1.5 * BAR, 52.0)
	for mic in kit_mics:
		if mic.display_name.begins_with("OH L"):
			main.mic_panel.open(mic)
	await r.until(bar_at(13) - 0.1)
	main.mic_panel.close()

	# A guitar through the amp, its pedals on, the band stopped for it.
	var amp_at: Vector3 = amp.global_position
	r.camera(amp_at + toward * 1.9 + Vector3(0.0, 1.25, 0.0) + toward.cross(Vector3.UP) * 0.6, amp_at + toward * 0.35 + Vector3(0.0, 0.15, 0.0), 54.0)
	await r.until(bar_at(13))
	r.caption("Plug in a guitar: amps, cabinets and pedals")
	await r.seconds(2.0)
	main.amp_panel.open(amp)
	main.amp_panel.selected = delay
	await r.until(band_back - 0.1)
	main.amp_panel.close()

	# The band back, and the mix window: every track, its inserts, sends and meters.
	await r.until(band_back)
	r.camera(Vector3(-0.6, 1.7, 2.2), Vector3(0.3, 0.9, -3.4), 60.0)  # (behind the mix window: the band heard from among it)
	main.mixer.open()
	r.caption_at_top(true)
	r.caption("Mix it as in a DAW: inserts, sends and aux tracks")

	# The last chord, the band stopped on it; the room from across it.
	await r.until(last - 0.1)
	main.mixer.close()
	r.camera(Vector3(4.2, 2.3, 3.2), Vector3(-1.0, 0.6, -1.6), 60.0)
	await r.until(last)
	r.caption_at_top(false)
	r.caption("StudioSim: free, for macOS and Windows")
	await r.glide(Vector3(5.9, 2.9, 4.5), Vector3(-1.0, 0.6, -1.7), 4.5, 62.0)
	await r.seconds(0.6)
	r.stop()
