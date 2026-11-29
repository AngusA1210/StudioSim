extends SceneTree
# The demo videos, recorded from the real app rather than from the screen: each one a scene (tools/video/scenes/
# <name>.gd) set up and played through the app's own functions, as the website's screenshots are, drawn off-screen at
# 1920x1080 a frame at a time, with its sound rendered by the audio core in step with each frame (main.gd's --offline:
# no sound card, and no clock but the frames'). However long a frame takes to draw, picture and sound stay together.
#
# Into video/_out/<name>/ (video/ is not kept in git): frames/, a JPEG for each frame, and sound.wav. tools/video/
# record.sh runs this and then makes the MP4 of them (tools/video/encode.swift):
#   tools/video/record.sh <name>
#
# A guitar or a keyboard is played from files rather than by hand, as they would be played live (in video/sources/):
# a DI recording as an amp's or a Speaker's input (live_input), a MIDI file's notes on an instrument as a controller
# plays them (play_midi), each note at its own sample.

const UI := preload("res://scripts/ui.gd")
const SIZE := Vector2i(1920, 1080)
const SCALE := 1.25  # the interface at 125 %, as in the screenshots
const RATE := 48000  # the audio core's rate, offline
const INPUTS := 2    # the inputs a live input has offline (the audio core's kOfflineInputs)

var here := ""     # tools/video/
var sources := ""  # video/sources/: the DI and MIDI files played
var out := ""      # video/_out/<scene>/
var fps := 30
var per_frame := RATE / 30  # samples
var main
var view: SubViewport
var cam: Camera3D

var recording := false
var _ticks := 0  # frames run in all, for the watchdog
## Kept to the clock on the wall (a scene sets it): a frame's sound rendered no sooner than it is due, so that what is
## timed by the wall clock (another copy of the game playing together with this one) keeps in step with what is heard.
var realtime := false
var _wall_from := -1      # (the wall clock, and the samples rendered, when keeping to it began)
var _rendered_from := 0
var _most_behind := 0.0   # how far behind the wall clock it fell, at most (seconds)
const MOST_TICKS := 30 * 60 * 6  # (six minutes of frames: a scene that stopped on an error never ends otherwise)
var frame := 0                       # frames saved
var at := 0                          # samples rendered
var sound := PackedFloat32Array()    # what was heard while recording (interleaved stereo)
var events: Array = []               # [[sample, Callable]] in order: notes, each at its own sample
var input := PackedFloat32Array()    # a live input's audio (mono), from sample input_start (-1: none)
var input_start := -1

var hear_from_camera := true  # while the video's camera is the one looked through, the room heard from it too
var hide_labels := true       # the names over the instruments left out of the video's camera and a mic's view
var loudness := -18.0         # dBFS RMS that a video's sound is brought to while something plays (peaks under -1 dBFS)
const LABELS_LAYER := 20      # (the layer a mic's panel leaves out of its view: mic_panel.gd's HIDDEN_LAYER)
var _look := Vector3.ZERO  # what the camera looks at
var _caption: PanelContainer
var _caption_text: Label
var _caption_tween: Tween
var _pointer: Pointer


## The pointer drawn over the video, where a viewer would see a mouse: an arrow, and a ring spreading as it clicks.
class Pointer extends Node2D:
	var ring := 0.0  # how far a click's ring has spread (0 to 1; 0, none)
	var ring_color := Color.WHITE

	func _draw() -> void:
		if ring > 0.0:
			draw_arc(Vector2.ZERO, 5.0 + 24.0 * ring, 0.0, TAU, 48, Color(ring_color, 1.0 - ring), 3.0, true)
		var arrow := PackedVector2Array([Vector2(0, 0), Vector2(0, 23), Vector2(5.6, 17.6), Vector2(9.6, 26.4), Vector2(13.4, 24.8),
			Vector2(9.4, 16.2), Vector2(16.6, 16.2)])
		draw_colored_polygon(arrow, Color(0.98, 0.98, 1.0))
		arrow.append(arrow[0])
		draw_polyline(arrow, Color(0.02, 0.03, 0.05, 0.9), 1.6, true)


func _initialize() -> void:
	here = ProjectSettings.globalize_path("res://").path_join("../tools/video").simplify_path()
	sources = here.path_join("../../video/sources").simplify_path() + "/"
	var scene_name := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--scene="):
			scene_name = arg.trim_prefix("--scene=")
		elif arg.begins_with("--fps="):
			fps = int(arg.trim_prefix("--fps="))
	per_frame = RATE / fps
	var script_path := here.path_join("scenes/%s.gd" % scene_name)
	if scene_name == "" or not FileAccess.file_exists(script_path):
		_fail("no scene \"%s\": give --scene=<name>, one of tools/video/scenes/" % scene_name)
		return
	out = here.path_join("../../video/_out/" + scene_name).simplify_path() + "/"
	DirAccess.make_dir_recursive_absolute(out + "frames")
	for old in DirAccess.get_files_at(out + "frames"):
		DirAccess.remove_absolute(out + "frames/" + old)

	view = SubViewport.new()
	view.size = SIZE
	view.size_2d_override = Vector2i(Vector2(SIZE) / SCALE)
	view.size_2d_override_stretch = true
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	view.msaa_3d = Viewport.MSAA_4X
	root.add_child(view)
	main = load("res://main.tscn").instantiate()
	view.add_child(main)
	view.notification(Node.NOTIFICATION_VP_MOUSE_ENTER)
	_build_caption()
	process_frame.connect(_tick)
	var scene_script: GDScript = load(script_path)
	if scene_script == null or not scene_script.can_instantiate():
		_fail("the scene tools/video/scenes/%s.gd has an error (see above)" % scene_name)
		return
	_run(scene_script.new())


func _run(scene) -> void:
	await frames(30)
	if not main.audio.get_device_config().get("offline", false):
		_fail("run with --offline (tools/video/record.sh does)")
		return
	cam = Camera3D.new()
	cam.near = 0.05
	if hide_labels:
		cam.cull_mask = 0xFFFFF & ~(1 << (LABELS_LAYER - 1))
		main.player.camera.cull_mask = cam.cull_mask  # (and from your own eyes, when the video looks through them)
		main.player.fly_camera.cull_mask = cam.cull_mask
		main.title.camera.cull_mask = cam.cull_mask
	main.add_child(cam)
	await scene.run(self)
	if recording:
		stop()
	quit(0)


func _fail(why: String) -> void:
	printerr("RECORD FAILED: ", why)
	quit(1)


# ── Each frame: the picture drawn last saved, and the sound heard over it rendered ───────────────────────────

func _tick() -> void:
	_ticks += 1
	if _ticks == MOST_TICKS:
		_fail("the scene never finished (stopped on an error?)")
	if main == null or main.audio == null:
		return
	if recording:
		view.get_texture().get_image().save_jpg(out + "frames/%05d.jpg" % frame, 0.92)
		frame += 1
	if hide_labels:  # (each frame: an instrument added, or a mic's panel closed, puts its name back)
		for inst in main.instruments:
			inst.set_hidden_layer(LABELS_LAYER, true)
	if hear_from_camera and cam != null and cam.current:  # (after the player's own, which it then stands in for)
		main.audio.set_listener(cam.global_transform)
	_render(per_frame)
	if realtime:
		if _wall_from < 0:
			_wall_from = Time.get_ticks_usec()
			_rendered_from = at
		var ahead := (at - _rendered_from) * 1000000 / RATE - (Time.get_ticks_usec() - _wall_from)
		if ahead > 0:
			OS.delay_usec(ahead)
		else:
			_most_behind = maxf(_most_behind, -ahead / 1e6)


## Renders `n` samples, stopping at each event's sample to send it (so that a note sounds where it was played, to
## within the audio core's block of 128).
func _render(n: int) -> void:
	var end := at + n
	while not events.is_empty() and events[0][0] < end:
		var event: Array = events.pop_front()
		if event[0] > at:
			_chunk(event[0] - at)
		event[1].call()
	if end > at:
		_chunk(end - at)


func _chunk(n: int) -> void:
	var feed := PackedFloat32Array()
	if main.live_input:  # (always handed in while the input is open, silent or not, as an interface's would be)
		feed.resize(n * INPUTS)
		if input_start >= 0:
			for i in n:
				var k := at + i - input_start
				if k >= 0 and k < input.size():
					feed[i * INPUTS] = input[k]
	var got: PackedFloat32Array = main.audio.render_offline(n, feed, INPUTS if main.live_input else 0)
	if recording:
		sound.append_array(got)
	at += n


# ── For the scenes ─────────────────────────────────────────────────────────────────────────────────────────

func frames(n: int) -> void:
	for i in n:
		await process_frame


func seconds(t: float) -> void:
	await frames(maxi(1, roundi(t * fps)))


## Waits until `t` seconds into the recording.
func until(t: float) -> void:
	while frame < roundi(t * fps):
		await process_frame


## The pointer moved, eased, to the middle of `target` (a control) over `duration` seconds; shown first, coming in from
## below and to the right, if it wasn't.
func point(target: Control, duration := 0.6) -> void:
	await point_to(target.get_global_rect().get_center(), duration)


## The pointer moved, eased, to a point on the screen (in the interface's own units) over `duration` seconds.
func point_to(to: Vector2, duration := 0.6) -> void:
	if not _pointer.visible:
		_pointer.position = to + Vector2(120.0, 160.0)
		_pointer.visible = true
	var from := _pointer.position
	var n := maxi(1, roundi(duration * fps))
	for i in n:
		_pointer.position = from.lerp(to, smoothstep(0.0, 1.0, float(i + 1) / n))
		await process_frame


## A click at a point on the screen: the pointer moved there, `action` done, and a ring spread from it.
func click_at(to: Vector2, action: Callable, duration := 0.6) -> void:
	await point_to(to, duration)
	action.call()
	await _ring()


## A drag from one point to another over `duration` seconds, `moved` called with how far along it is (0 to 1) each
## frame of it: the pointer pressed at `from` (a ring there), and carried to `to`.
func drag(from: Vector2, to: Vector2, moved: Callable, duration := 1.2) -> void:
	await point_to(from)
	_pointer.ring = 0.35
	_pointer.queue_redraw()
	var n := maxi(1, roundi(duration * fps))
	for i in n:
		var t := smoothstep(0.0, 1.0, float(i + 1) / n)
		_pointer.position = from.lerp(to, t)
		moved.call(t)
		await process_frame
	_pointer.ring = 0.0
	_pointer.queue_redraw()


func _ring() -> void:
	for i in 12:
		_pointer.ring = (i + 1) / 12.0
		_pointer.queue_redraw()
		await process_frame
	_pointer.ring = 0.0
	_pointer.queue_redraw()


## A click on `target`: the pointer moved to it, `action` done, and a ring spread from it.
func click(target: Control, action: Callable, duration := 0.6) -> void:
	await click_at(target.get_global_rect().get_center(), action, duration)


## A knob turned: the pointer moved to it, and `set` called with each value from `from` to `to` over `duration`.
func turn(target: Control, set: Callable, from: float, to: float, duration := 1.5) -> void:
	await point(target)
	var n := maxi(1, roundi(duration * fps))
	for i in n:
		set.call(lerpf(from, to, smoothstep(0.0, 1.0, float(i + 1) / n)))
		await process_frame


func hide_pointer() -> void:
	_pointer.visible = false


## Starts the recording: from the next frame, each one saved, and the sound.
func start() -> void:
	recording = true
	frame = 0
	sound = PackedFloat32Array()
	print("RECORDING")


## Stops it, and writes its sound.
func stop() -> void:
	recording = false
	_write_wav(out + "sound.wav", _levelled(sound))
	print("RECORDED %d frames at %d fps (%.1f s) into %s" % [frame, fps, frame / float(fps), out])
	if realtime:
		print("(kept to the wall clock: at most %.0f ms behind it)" % (_most_behind * 1000.0))


## The room from the video's own camera, the screen's readouts put away.
func camera(from: Vector3, look: Vector3, fov := 60.0) -> void:
	cam.fov = fov
	cam.look_at_from_position(from, look, Vector3.UP)
	cam.make_current()
	_look = look
	main.hud.visible = false


## The camera moved, eased, from where it is to `from`, looking at `look`, over `duration` seconds.
func glide(from: Vector3, look: Vector3, duration: float, fov := -1.0) -> void:
	var from_0 := cam.global_position
	var look_0 := _look
	var fov_0 := cam.fov
	var fov_1 := fov_0 if fov < 0.0 else fov
	var n := maxi(1, roundi(duration * fps))
	for i in n:
		var t := smoothstep(0.0, 1.0, float(i + 1) / n)
		cam.fov = lerpf(fov_0, fov_1, t)
		cam.look_at_from_position(from_0.lerp(from, t), look_0.lerp(look, t), Vector3.UP)
		await process_frame
	_look = look


## The camera round `centre` at `distance` and `height`, from `from_degrees` to `to_degrees`, over `duration`.
func orbit(centre: Vector3, distance: float, height: float, from_degrees: float, to_degrees: float, duration: float, fov := 60.0) -> void:
	cam.fov = fov
	cam.make_current()
	main.hud.visible = false
	var n := maxi(1, roundi(duration * fps))
	for i in n + 1:
		var a := deg_to_rad(lerpf(from_degrees, to_degrees, smoothstep(0.0, 1.0, float(i) / n)))
		cam.look_at_from_position(centre + Vector3(sin(a) * distance, height, cos(a) * distance), centre, Vector3.UP)
		if i < n:
			await process_frame
	_look = centre


## Back to the player's own view, with the screen's readouts.
func player_view() -> void:
	main.hud.visible = true
	main.player.look_through()


## Captions along the top of the view rather than the bottom (where the keyboard is shown while you play).
func caption_at_top(top: bool) -> void:
	_caption.size_flags_vertical = Control.SIZE_SHRINK_BEGIN if top else Control.SIZE_SHRINK_END


## A caption along the bottom ("" puts it away), faded in.
func caption(text: String) -> void:
	if _caption_tween != null:
		_caption_tween.kill()
	_caption_tween = create_tween()
	if text == "":
		_caption_tween.tween_property(_caption, "modulate:a", 0.0, 0.3)
		return
	_caption_text.text = text
	_caption.modulate.a = 0.0
	_caption_tween.tween_property(_caption, "modulate:a", 1.0, 0.3)


## Calls `action` `after` seconds from now, at its exact sample (the sound rendered up to it first).
func at_time(after: float, action: Callable) -> void:
	events.append([at + roundi(after * RATE), action])
	events.sort_custom(func(a, b): return a[0] < b[0])


## A MIDI file's notes and sustain pedal (video/sources/<name>, or tools/video/<name>) on an instrument, from `after`
## seconds from now, each at its own sample, as a controller plays them: the whole file, or the part of it from `from`
## to `to` seconds in (whatever is still held at `to` let go there, the pedal too). Returns the file's {events, bpm,
## length}.
func play_midi(inst, name: String, after := 0.0, from := 0.0, to := INF) -> Dictionary:
	var path := sources + name if FileAccess.file_exists(sources + name) else here.path_join(name)
	var song: Dictionary = load(here.path_join("midi_file.gd")).read(path)
	if song.is_empty():
		_fail("could not read the MIDI file " + path)
		return song
	var id: int = inst.source_id
	var audio = main.audio
	var start := at + roundi(after * RATE)
	var held := {}
	var pedal := false
	for e in song.events:
		if e[0] < from or e[0] >= to:
			continue
		var sample: int = start + roundi((e[0] - from) * RATE)
		match e[1]:
			"on":
				held[e[2]] = true
				events.append([sample, func() -> void: audio.note_on(id, e[2], e[3])])
			"off":
				held.erase(e[2])
				events.append([sample, func() -> void: audio.note_off(id, e[2])])
			"sustain":
				pedal = e[2] == 1
				events.append([sample, func() -> void: audio.set_sustain(id, e[2] == 1)])
	if to < INF:
		var end: int = start + roundi((to - from) * RATE)
		for note in held:
			events.append([end, func() -> void: audio.note_off(id, note)])
		if pedal:
			events.append([end, func() -> void: audio.set_sustain(id, false)])
	events.sort_custom(func(a, b): return a[0] < b[0])
	return song


## A DI recording (video/sources/<name>, a WAV) as an amp's or a Speaker's input, on the interface's input 1, from
## `after` seconds from now, as if played into it there and then: the whole of it, or `length` seconds of it from
## `from` seconds in, faded in and out a little at its ends. Its input is switched on, unless `switch_on` is false (an
## armed track, which hears its input while recording anyway). Returns how long it lasts (seconds).
func live_input(inst, name: String, after := 0.0, from := 0.0, length := -1.0, switch_on := true) -> float:
	input = _read_wav(sources + name)
	if input.is_empty():
		_fail("could not read the DI recording " + sources + name)
		return 0.0
	if from > 0.0 or length > 0.0:
		var first := clampi(roundi(from * RATE), 0, input.size())
		var last := input.size() if length <= 0.0 else mini(first + roundi(length * RATE), input.size())
		input = input.slice(first, last)
		var fade_in := mini(RATE / 30, input.size())
		var fade_out := mini(RATE * 3 / 10, input.size())
		for i in fade_in:
			input[i] *= float(i) / fade_in
		for i in fade_out:
			input[input.size() - 1 - i] *= float(i) / fade_out
	main.set_input_channel(inst, 0)
	if switch_on:
		main.set_input(inst, true)
	input_start = at + roundi(after * RATE)
	return input.size() / float(RATE)


## The sound made as loud as the other videos': its RMS while something plays (50 ms at a time, louder than -50 dBFS)
## brought to `loudness`, unless that would take its peaks over -1 dBFS.
func _levelled(data: PackedFloat32Array) -> PackedFloat32Array:
	var window := RATE / 20 * 2
	var energy := 0.0
	var counted := 0
	var peak := 0.0
	var i := 0
	while i + window <= data.size():
		var e := 0.0
		for k in range(i, i + window):
			var v := data[k]
			e += v * v
			peak = maxf(peak, absf(v))
		if e / window > 1e-5:
			energy += e
			counted += window
		i += window
	if counted == 0 or peak <= 0.0:
		return data
	var rms_db := 10.0 * log(energy / counted) / log(10.0)
	var gain_db := minf(loudness - rms_db, -1.0 - linear_to_db(peak))
	var gain := db_to_linear(gain_db)
	for k in data.size():
		data[k] *= gain
	print("LEVEL %.1f dBFS RMS, peaks %.1f dBFS: %+.1f dB" % [rms_db, linear_to_db(peak), gain_db])
	return data


# ── WAV files ──────────────────────────────────────────────────────────────────────────────────────────────

## Interleaved stereo, written as 32-bit floats.
func _write_wav(path: String, data: PackedFloat32Array) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	var bytes := data.size() * 4
	f.store_buffer("RIFF".to_ascii_buffer())
	f.store_32(4 + 26 + 12 + 8 + bytes)
	f.store_buffer("WAVE".to_ascii_buffer())
	f.store_buffer("fmt ".to_ascii_buffer())
	f.store_32(18)
	f.store_16(3)  # IEEE float
	f.store_16(2)
	f.store_32(RATE)
	f.store_32(RATE * 8)
	f.store_16(8)
	f.store_16(32)
	f.store_16(0)
	f.store_buffer("fact".to_ascii_buffer())
	f.store_32(4)
	f.store_32(data.size() / 2)
	f.store_buffer("data".to_ascii_buffer())
	f.store_32(bytes)
	f.store_buffer(data.to_byte_array())
	f.close()


## A WAV's first channel as floats, at 48 kHz (16-, 24- or 32-bit, or 32-bit float; another rate converted, simply).
func _read_wav(path: String) -> PackedFloat32Array:
	var none := PackedFloat32Array()
	var b := FileAccess.get_file_as_bytes(path)
	if b.size() < 12 or b.slice(0, 4).get_string_from_ascii() != "RIFF" or b.slice(8, 12).get_string_from_ascii() != "WAVE":
		return none
	var format := 0
	var channels := 0
	var rate := 0
	var bits := 0
	var data_at := -1
	var data_size := 0
	var pos := 12
	while pos + 8 <= b.size():
		var id := b.slice(pos, pos + 4).get_string_from_ascii()
		var size := b.decode_u32(pos + 4)
		if id == "fmt ":
			format = b.decode_u16(pos + 8)
			channels = b.decode_u16(pos + 10)
			rate = b.decode_u32(pos + 12)
			bits = b.decode_u16(pos + 22)
			if format == 0xFFFE and size >= 40:  # (extensible: its real format further on)
				format = b.decode_u16(pos + 32)
		elif id == "data":
			data_at = pos + 8
			data_size = mini(size, b.size() - data_at)
			break
		pos += 8 + size + (size & 1)
	if data_at < 0 or channels < 1 or not (format == 1 and bits in [16, 24, 32] or format == 3 and bits == 32):
		return none
	var step: int = channels * bits / 8
	var n: int = data_size / step
	var mono := PackedFloat32Array()
	mono.resize(n)
	for i in n:
		var p := data_at + i * step
		if format == 3:
			mono[i] = b.decode_float(p)
		elif bits == 16:
			mono[i] = b.decode_s16(p) / 32768.0
		elif bits == 24:
			var v := b[p] | (b[p + 1] << 8) | (b[p + 2] << 16)
			mono[i] = (v - 16777216 if v >= 8388608 else v) / 8388608.0
		else:
			mono[i] = b.decode_s32(p) / 2147483648.0
	if rate == RATE:
		return mono
	print("(the DI recording is at %d Hz: converted to %d)" % [rate, RATE])
	var ratio := float(rate) / RATE
	var converted := PackedFloat32Array()
	converted.resize(int(n / ratio))
	for i in converted.size():
		var x := i * ratio
		var k := int(x)
		converted[i] = lerpf(mono[k], mono[mini(k + 1, n - 1)], x - k)
	return converted


func _build_caption() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 120
	view.add_child(layer)
	var holder := MarginContainer.new()
	holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	holder.add_theme_constant_override("margin_bottom", 54)
	holder.add_theme_constant_override("margin_top", 40)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(holder)
	_caption = PanelContainer.new()
	_caption.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_caption.size_flags_vertical = Control.SIZE_SHRINK_END
	_caption.add_theme_stylebox_override("panel", UI.box(Color(UI.WINDOW, 0.92), UI.LINE_STRONG, UI.PANEL_RADIUS, 26.0, 14.0))
	_caption.modulate.a = 0.0
	holder.add_child(_caption)
	_caption_text = Label.new()
	_caption_text.add_theme_font_size_override("font_size", 24)
	_caption_text.add_theme_color_override("font_color", UI.INK)
	_caption_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_caption.add_child(_caption_text)
	_pointer = Pointer.new()
	_pointer.ring_color = UI.ACCENT
	_pointer.visible = false
	layer.add_child(_pointer)
