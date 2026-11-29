extends SceneTree
# The other player in the playing-together demo: a second copy of the game, started by the scene (tools/video/scenes/
# together.gd), which joins the room the recording one hosts, on this computer, and does what that one asks of it over
# the session (as the automated checks' guest does, tests/together_guest.gd): walks somewhere, and plays a MIDI file's
# part of an instrument in step with the room's patterns, each note sent to the others as the computer keyboard's are.
#   godot --headless --path game --script <this> -- --silent --join=127.0.0.1:<port> --name=<theirs>

var main
var view: SubViewport
var here := ""
var address := ""
var player_name := "Sam"
var _part: Array = []      # [[when (µs, the wall clock), callable]] still to send, in order
var _walk := {}            # {from, to, yaw, start (µs), end (µs)} while walking


func _initialize() -> void:
	here = ProjectSettings.globalize_path("res://").path_join("../tools/video").simplify_path()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--join="):
			address = arg.trim_prefix("--join=")
		elif arg.begins_with("--name="):
			player_name = arg.trim_prefix("--name=")
	Engine.max_fps = 500  # (its notes sent within a couple of milliseconds of when they're due)
	view = SubViewport.new()
	view.size = Vector2i(640, 360)
	root.add_child(view)
	main = load("res://main.tscn").instantiate()
	view.add_child(main)
	process_frame.connect(_tick)
	_run()


func _run() -> void:
	for i in 30:
		await process_frame
	main.settings.player_name = player_name
	main.settings.appearance = {"body": "female", "hair": "bun", "hair_color": 2, "shirt_color": 7}
	main.settings.session_server = ""
	main.net.reported.connect(_on_asked)
	main.net.join(address)
	var until := Time.get_ticks_msec() + 20000
	while main.net.role != "guest" and Time.get_ticks_msec() < until:
		await process_frame
	if main.net.role != "guest":
		print("GUEST: couldn't join %s (%s)" % [address, main.net.status])
		quit(1)
		return
	if main.title.is_open():
		main.title.enter()
	print("GUEST: in")
	until = Time.get_ticks_msec() + 300000
	while main.net.role == "guest" and Time.get_ticks_msec() < until:
		await process_frame
	quit(0)


func _tick() -> void:
	var now := Time.get_ticks_usec()
	while not _part.is_empty() and _part[0][0] <= now:
		_part.pop_front()[1].call()
	if not _walk.is_empty():
		var t := clampf(float(now - _walk.start) / float(_walk.end - _walk.start), 0.0, 1.0)
		var at: Vector3 = _walk.from.lerp(_walk.to, smoothstep(0.0, 1.0, t))
		main.player.place(at, _walk.yaw)
		if t >= 1.0:
			_walk = {}


func _on_asked(_from: int, ask: Dictionary) -> void:
	match str(ask.get("ask", "")):
		"walk":  # to (x, z), facing yaw (radians), over `seconds`
			var start := Time.get_ticks_usec()
			_walk = {"from": main.player.global_position, "to": Vector3(float(ask.x), 0.0, float(ask.z)), "yaw": float(ask.yaw),
				"start": start, "end": start + int(float(ask.seconds) * 1e6)}
		"play":  # an instrument's part, from a MIDI file (seconds `from` to `to` of it), from the start of the room's loop
			_play(ask)
		"leave":
			main.player.stop_playing()
			main.net.leave()


## The part, from the next time round the room's four-bar loop (at least half a second away), on the session's clock.
func _play(ask: Dictionary) -> void:
	var inst = main.net.sync.find(str(ask.id))
	if inst == null:
		return
	main.player.start_playing(inst)
	var song: Dictionary = load(here.path_join("midi_file.gd")).read(here.path_join(str(ask.file)))
	var rate: float = float(main.net.clock.bpm) / 15.0  # steps a second
	var step: float = main.net.expected_step()
	var wait := fposmod(-step, 64.0)
	if wait / rate < 0.5:
		wait += 64.0
	var start := Time.get_ticks_usec() + int(wait / rate * 1e6)
	var from := float(ask.get("from", 0.0))
	var to := float(ask.get("to", INF))
	var id: int = inst.source_id
	var audio = main.audio
	var net = main.net
	var held := {}
	for e in song.events:
		if e[0] < from or e[0] >= to:
			continue
		var when := start + int((e[0] - from) * 1e6)
		match e[1]:
			"on":
				held[e[2]] = true
				_part.append([when, func() -> void:
					audio.note_on(id, e[2], e[3])
					net.played(id, "on", e[2], e[3])])
			"off":
				held.erase(e[2])
				_part.append([when, func() -> void:
					audio.note_off(id, e[2])
					net.played(id, "off", e[2])])
			"sustain":
				_part.append([when, func() -> void:
					audio.set_sustain(id, e[2] == 1)
					net.played(id, "sustain", e[2])])
	if to < INF:
		var end := start + int((to - from) * 1e6)
		for note in held:
			_part.append([end, func() -> void:
				audio.note_off(id, note)
				net.played(id, "off", note)])
	_part.sort_custom(func(a, b): return a[0] < b[0])
	var session_start: int = main.net.session_us() + (start - Time.get_ticks_usec())  # (the host's clock, as the session keeps it)
	main.net.report({"step": "playing", "start_us": session_start, "length": minf(to, float(song.length) + 1.0) - from})
