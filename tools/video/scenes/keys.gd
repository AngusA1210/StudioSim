extends RefCounted
# The keys demo. The default room's band loops A minor, F, C and G at 92 BPM with its Keys pattern left empty, to be
# played over; an electric piano part (tools/video/keys_part.mid, written by keys_part.py) is played into the Keys as
# if from a MIDI keyboard: four bars alone, four with the band's patterns in under it, four from where you would sit to
# play it, and a last chord.

const PART := "keys_part.mid"
const IN := 1.0  # where the part starts, seconds into the video
const BAR := 4 * 60.0 / 92.0


## Where bar n (1 to 13) of the part begins, seconds into the video.
static func bar_at(n: int) -> float:
	return IN + (n - 1) * BAR


func run(r) -> void:
	var main = r.main
	main.title.enter()
	await r.seconds(1.0)
	main.set_sequence_running(false)
	main.set_tempo(92.0)
	main.set_room_brightness(3.0)
	var keys = main.find_instrument("keys")
	var at: Vector3 = keys.global_position
	var front: Vector3 = keys.global_transform.basis.z.normalized()  # (the side it is played from)
	var side := front.cross(Vector3.UP).normalized()
	main.player.avatar.visible = false
	main.player.place(Vector3(at.x, 0.0, at.z) + front * 0.85, atan2(front.x, front.z))
	await r.seconds(0.5)

	r.camera(at + front * 1.7 + side * 0.7 + Vector3(0.0, 0.55, 0.0), at, 50.0)
	await r.frames(10)
	r.start()
	r.play_midi(keys, PART, IN)
	r.at_time(bar_at(5), func() -> void: main.set_sequence_running(true))
	r.at_time(bar_at(13), func() -> void: main.set_sequence_running(false))
	r.caption("An electric piano, played from a MIDI keyboard")
	await r.glide(at + front * 1.1 + side * 0.35 + Vector3(0.0, 0.4, 0.0), at + Vector3(0.0, -0.1, 0.0), bar_at(5) - 0.4, 46.0)

	await r.until(bar_at(5))
	r.caption("The room's band in with it, playing its patterns in time")
	await r.glide(Vector3(5.6, 2.0, 4.4), Vector3(0.2, 0.7, -2.2), 4 * BAR - 0.4, 60.0)

	await r.until(bar_at(9))
	main.player.start_playing(keys)
	main.player.pitch = -0.32  # (looking down at the keys, the band beyond them)
	main.player._apply_look()
	r.player_view()
	r.caption_at_top(true)
	r.caption("As you'd hear it, sat at the keys")

	await r.until(bar_at(13))
	r.caption("")
	await r.until(bar_at(13) + 4.0)
	r.stop()
