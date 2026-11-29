extends RefCounted
# The playing-together demo. This copy of the game hosts a room (the default one, saved in the video's own folder),
# on this computer alone, unlisted; a second copy (tools/video/guest.gd, started here) joins it as Sam, walks to the
# keys and plays the keys part (tools/video/keys_part.mid) in step with the room's patterns, each note sent over the
# session as a player's are. This copy keeps to the wall clock meanwhile, as the other does.

const RoomSync := preload("res://scripts/room_sync.gd")
const PORT := 47181
const KEYS := "keys_part.mid"
const BAR := 4 * 60.0 / 92.0

var _guest_pid := -1
var _playing := {}


func run(r) -> void:
	var main = r.main
	await r.seconds(1.0)
	r.realtime = true
	main.settings.session_server = ""  # (no code from a session server, and no internet room list)
	var folder: String = r.out + "rooms/%d" % int(Time.get_unix_time_from_system())
	DirAccess.make_dir_recursive_absolute(folder)
	var problem: String = main.session.create("Friday jam", folder, main.library.DEFAULT_TEMPLATE, {}, null, "jam")
	if problem != "":
		r._fail("the room couldn't be made: " + problem)
		return
	main.set_tempo(92.0)
	main.set_room_brightness(3.0)
	main.player.avatar.visible = false
	main.title._status.visible = false  # (the title's foot: the sound device, and which build this is)
	main.title._version.visible = false
	main.player.place(Vector3(-6.2, 0.0, 4.4), 0.0)
	var page = main.together_page
	page._listed.button_pressed = false  # (not announced on this network)
	page._internet.button_pressed = false
	main.net.reported.connect(func(_from: int, data: Dictionary) -> void:
		if str(data.get("step", "")) == "playing":
			_playing = data)
	var keys = main.find_instrument("keys")
	await r.seconds(1.0)

	# On the title screen: Play together, Host.
	r.start()
	await r.seconds(0.8)
	await r.click(main.title.buttons.together, func() -> void:
		page.open()
		page.show_tab("host"))
	r.caption("Play together: host the room you're in, and others join it")
	await r.seconds(1.8)
	await r.click(page._host_button, func() -> void:
		var why: String = page.host(PORT, "127.0.0.1")
		page.close()  # (before it shows where others join: this computer's addresses)
		if why != "":
			print("HOSTING FAILED: ", why))
	r.hide_pointer()
	_guest_pid = OS.create_process(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"),
		"--script", r.here.path_join("guest.gd"), "--", "--silent", "--join=127.0.0.1:%d" % PORT, "--name=Sam"])
	main.title.enter()
	while main.title.is_open():
		await r.process_frame
	r.camera(Vector3(-2.6, 1.7, 4.6), Vector3(1.3, 0.9, 2.2), 60.0)
	var until: int = r.frame + 20 * r.fps
	while main.net.players.size() < 2 and r.frame < until:
		await r.process_frame
	if main.net.players.size() < 2:
		_end(r)
		r._fail("the other copy never joined")
		return

	# Sam comes in, and walks over to the keys.
	var front: Vector3 = keys.global_transform.basis.z.normalized()
	var side := front.cross(Vector3.UP).normalized()
	var seat: Vector3 = keys.global_position + front * 0.85
	main.net.report({"ask": "walk", "x": -0.2, "z": 3.2, "yaw": atan2(front.x, front.z), "seconds": 0.05})  # (in sight)
	await r.seconds(0.4)
	r.caption("Another player joins, there in the room with you")
	await r.seconds(1.2)
	main.net.report({"ask": "walk", "x": seat.x, "z": seat.z, "yaw": atan2(front.x, front.z), "seconds": 3.0})
	await r.glide(Vector3(-1.2, 1.65, 4.4), keys.global_position + Vector3(-0.4, 0.2, 0.5), 3.4, 56.0)

	# And plays them, in step with the band: the stabs, then the melody.
	main.net.report({"ask": "play", "id": RoomSync.id_of(keys), "file": KEYS, "from": 4 * BAR, "to": 12 * BAR})
	until = r.frame + 5 * r.fps
	while _playing.is_empty() and r.frame < until:
		await r.process_frame
	var start_us: int = int(_playing.get("start_us", main.net.session_us()))
	while main.net.session_us() < start_us:
		await r.process_frame
	r.caption("Playing any instrument, heard by everyone, in step with the room's patterns")
	r.camera(keys.global_position - front * 2.6 + side * 1.2 + Vector3(0.0, 1.15, 0.0), seat + Vector3(0.0, 0.7, 0.0), 52.0)
	await r.glide(keys.global_position - front * 2.3 - side * 0.7 + Vector3(0.0, 1.05, 0.0), seat + Vector3(0.0, 0.7, 0.0),
		4 * BAR - 0.5, 50.0)
	r.camera(Vector3(-1.0, 1.8, -1.8), Vector3(2.8, 0.9, 2.0), 58.0)
	r.caption("Each player hearing the room from where they stand")
	await r.glide(Vector3(-0.2, 1.7, -0.9), Vector3(2.8, 0.9, 2.0), 4 * BAR - 0.4, 56.0)
	r.caption("Talk, share live inputs, and record together, over a network or the internet")
	while main.net.session_us() < start_us + int(8 * BAR * 1e6) + 2500000:
		await r.process_frame
	r.caption("")
	await r.seconds(0.6)
	r.stop()
	_end(r)


func _end(r) -> void:
	r.main.net.report({"ask": "leave"})
	if _guest_pid > 0:
		OS.kill(_guest_pid)
