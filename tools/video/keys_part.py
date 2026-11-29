#!/usr/bin/env python3
"""Writes tools/video/keys_part.mid: the electric piano part the keys demo plays as if from a MIDI keyboard, over the
default room's groove (A minor, F, C, G, a bar each, at 92 BPM; its Keys pattern is left empty for you to play).

Thirteen bars: four of chords alone (a root in the left hand), four of chords stabbed with the groove once the band
comes in, four of a melody over them, and a last chord left to ring. Written on the grid, velocities and all, rather
than played: it is there to be heard and shown, not to sound like a person.

    python3 tools/video/keys_part.py
"""
import os
import struct

BPM = 92
PPQ = 480
STEP = PPQ // 4  # a sixteenth

# Each bar's chord: the left hand's root, the right hand's voicing (comping, and lower under the melody).
CHORDS = [
    (45, [57, 60, 64, 67], [57, 60, 64]),  # A minor 7
    (41, [53, 57, 60, 64], [53, 57, 60]),  # F major 7
    (48, [55, 60, 62, 64], [52, 55, 60]),  # C, with a ninth
    (43, [55, 59, 62, 67], [50, 55, 59]),  # G
]
LIFTS = [72, 69, 67, 71]  # a note on four, alone, leading into the next bar
# The melody of bars 9 to 12: (step in the bar, note, length in steps), A minor pentatonic over the chords.
MELODY = [
    [(0, 76, 3), (3, 79, 1), (4, 81, 4), (8, 79, 2), (10, 76, 2), (12, 74, 4)],
    [(0, 72, 4), (4, 69, 2), (6, 72, 2), (8, 74, 4), (12, 72, 2), (14, 69, 2)],
    [(0, 76, 4), (4, 79, 4), (8, 76, 2), (10, 74, 2), (12, 72, 4)],
    [(0, 74, 6), (6, 71, 2), (8, 74, 4), (12, 79, 4)],
]

notes = []  # (start step, note, length in steps, velocity 1-127)
pedal = []  # (step, down)

for bar in range(12):
    at = bar * 16
    root, voicing, low = CHORDS[bar % 4]
    if bar < 4:  # alone: the root held, the chord on one and on the and of two, a lift on four
        notes.append((at, root, 15, 78))
        for n in voicing:
            notes.append((at, n, 5, 72))
            notes.append((at + 6, n, 6, 60))
        notes.append((at + 12, LIFTS[bar % 4], 3, 64))
    elif bar < 8:  # with the band: short stabs that sit with the kick and the snare
        for step, length, velocity in [(0, 3, 78), (3, 2, 58), (6, 3, 70), (10, 2, 62), (12, 3, 74)]:
            for n in voicing:
                notes.append((at + step, n, length, velocity))
    else:  # a melody on top, the chords under it on one and three
        for step, length in [(0, 7), (8, 7)]:
            for n in low:
                notes.append((at + step, n, length, 56))
        for step, n, length in MELODY[bar % 4]:
            notes.append((at + step, n, length, 84))
    if not 4 <= bar < 8:  # (the stabs left dry)
        pedal.append((at + 1, True))
        pedal.append((at + 15, False))

# Bar 13: A minor 9, the root under it, held with the pedal down.
end = 12 * 16
for n in [45, 57, 60, 64, 67, 71, 76]:
    notes.append((end, n, 24, 70))
pedal.append((end + 1, True))
pedal.append((end + 28, False))

events = []  # (tick, order, bytes): note offs before note ons at the same tick
for start, n, length, velocity in notes:
    events.append((start * STEP, 1, bytes([0x90, n, velocity])))
    events.append(((start + length) * STEP - 10, 0, bytes([0x80, n, 0])))
for step, down in pedal:
    events.append((step * STEP, 0 if not down else 2, bytes([0xB0, 64, 127 if down else 0])))
events.sort()


def vlq(n):
    out = [n & 0x7F]
    n >>= 7
    while n:
        out.insert(0, (n & 0x7F) | 0x80)
        n >>= 7
    return bytes(out)


def chunk(kind, data):
    return kind + struct.pack(">I", len(data)) + data


tempo = vlq(0) + b"\xff\x51\x03" + (60_000_000 // BPM).to_bytes(3, "big") + vlq(0) + b"\xff\x58\x04\x04\x02\x18\x08"
tempo += vlq(0) + b"\xff\x03" + vlq(5) + b"Tempo" + vlq(0) + b"\xff\x2f\x00"
track = vlq(0) + b"\xff\x03" + vlq(4) + b"Keys"
last = 0
for tick, _, message in events:
    track += vlq(tick - last) + message
    last = tick
track += vlq(0) + b"\xff\x2f\x00"
path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "keys_part.mid")
with open(path, "wb") as f:
    f.write(chunk(b"MThd", struct.pack(">HHH", 1, 2, PPQ)) + chunk(b"MTrk", tempo) + chunk(b"MTrk", track))
print("wrote %s: %d notes over %d bars at %d BPM" % (path, len(notes), 13, BPM))
