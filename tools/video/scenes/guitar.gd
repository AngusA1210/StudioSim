extends RefCounted
# What the guitar demos share: Andrew's DI, its timing, and the room they are played in (a combo amp against the brick
# wall, a dynamic mic on its speaker, everything else taken out).

const DI := "guitar_di.wav"  # 120 BPM in 4/4: a silent bar, sixteen bars played, a silent bar
const IN := 1.0              # where the DI starts, seconds into the video
const BAR := 2.0             # a bar at 120 BPM
const END := IN + 18 * BAR + 2.0  # its last bar, and the amp left to ring

var amp
var mic
var amp_at := Vector3(0.4, 0.0, -2.2)
var cone := Vector3.ZERO
var facing := Vector3.BACK
var across := Vector3.RIGHT


## Where four-bar phrase n (1 to 4) of the playing begins, seconds into the video.
static func phrase(n: int) -> float:
	return IN + BAR + (n - 1) * 4 * BAR


## The room, the amp (its head, and its knobs as {control: value}) and its mic. Returns the amp.
func stage(r, head: String, knobs: Dictionary):
	var main = r.main
	main.title.enter()
	await r.seconds(1.0)
	for inst in main.instruments.duplicate():
		main.remove_instrument(inst)
	while not main.room.walls.is_empty():
		main.room.remove_wall(0)
	main.room.set_size(Vector3(7.0, 3.2, 6.0))
	main.set_tempo(120.0)
	main.set_mic_view("behind")
	main.mic_panel._guide.visible = false  # (its keys, under the captions)
	main.set_room_brightness(3.0)
	main.room.set_surface("north", "brick")
	main.room.set_surface("west", "wood")
	main.room.set_surface("east", "curtain")
	amp = main.add_instrument("guitar_combo", amp_at)
	amp.face(amp_at + Vector3(0.0, 0.0, 5.0))
	main.set_amp_voice(amp, head, true, "1x12", true, "american_vintage")
	for control in knobs:
		main.set_amp_control(amp, control, knobs[control])
	await r.frames(2)
	var speaker: Dictionary = amp.speakers_in_room()
	cone = speaker.cones[0]
	facing = speaker.facing
	across = facing.cross(Vector3.UP).normalized()
	mic = main.add_instrument("mic_dynamic", cone + facing * 0.12)
	await r.frames(2)
	place_mic(r, 0.0)
	main.set_mic_gain(mic, -9.0)  # (so close, 9 dB hotter than the room heard from a step back: brought down to it)
	main.player.place(Vector3(-3.1, 0.0, 2.7), 0.0)  # (out of the shots: the room is heard from the video's camera)
	main.player.avatar.visible = false
	await r.seconds(0.5)
	return amp


## The mic a few centimetres off the grille, pointing straight in, `off` metres across from the cone's centre.
func place_mic(r, off: float) -> void:
	var main = r.main
	var at: Vector3 = cone + facing * 0.12 + across * off
	main.set_mic_spot(mic, at.x, at.z)
	main.set_mic_height(mic, cone.y)
	main.aim_mic_at(mic, cone + across * off)


## The mic slid across the speaker from `from` to `to` metres off its centre, over `duration` seconds.
func slide_mic(r, from: float, to: float, duration: float) -> void:
	var n := maxi(1, roundi(duration * r.fps))
	for i in n:
		place_mic(r, lerpf(from, to, smoothstep(0.0, 1.0, float(i + 1) / n)))
		await r.process_frame
