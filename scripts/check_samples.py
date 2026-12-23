#!/usr/bin/env python3
"""Compares recorded samples with what TestDAW really played, bit by bit.

check_samples.py <folder with samples> <truth.json> [--trigger midiKey|anySound]
                 [--lead 0.5] [--stop 0.5] [--muted]
"""
import argparse, datetime, json, pathlib, re, struct, sys

options = argparse.ArgumentParser()
options.add_argument("folder", type=pathlib.Path)
options.add_argument("truth", type=pathlib.Path)
options.add_argument("--trigger", default="midiKey")
options.add_argument("--lead", type=float, default=0.5)
options.add_argument("--stop", type=float, default=0.5)
options.add_argument("--muted", action="store_true")
options = options.parse_args()

problems = []
def check(fine, text):
    print(("  ok    " if fine else "  WRONG ") + text)
    if not fine: problems.append(text)


def noise(seed, count):
    x = seed * 2654435761 & 0xFFFFFFFF | 1
    for _ in range(count):
        x = (x * 1664525 + 1013904223) & 0xFFFFFFFF
        yield (x - (1 << 32) if x >> 31 else x) >> 9


def played(truth):
    """Left and right, as 24-bit numbers."""
    rate = truth["sampleRate"]
    end = max(p["at"] + p["length"] for p in truth["plucks"]) + 5
    sides = [[0] * int(end * rate) for _ in range(2)]
    for pluck in truth["plucks"]:
        start, count = round(pluck["at"] * rate), round(pluck["length"] * rate)
        for side in range(2):
            for i, value in enumerate(noise(pluck["seed"] + side * 1000, count)):
                sides[side][start + i] += value * (65536 * (count - i) // count) >> 16
    return sides


def read_wav(path):
    data = path.read_bytes()
    assert data[:4] == b"RIFF" and data[8:12] == b"WAVE", f"{path.name} is not a WAV file"
    at, chunks = 12, {}
    while at + 8 <= len(data):
        size = struct.unpack("<I", data[at + 4:at + 8])[0]
        chunks[data[at:at + 4]] = data[at + 8:at + 8 + size]
        at += 8 + size + size % 2
    kind, channels, rate, _, _, bits = struct.unpack("<HHIIHH", chunks[b"fmt "][:16])
    assert (kind, channels, bits) == (1, 2, 24), f"{path.name}: format {kind}, {channels} channels, {bits} bits"
    body = chunks[b"data"]
    numbers = [int.from_bytes(body[i:i + 3], "little", signed=True) for i in range(0, len(body), 3)]
    return rate, numbers[0::2], numbers[1::2]


truth = json.loads(options.truth.read_text())
rate = truth["sampleRate"]
left, right = played(truth)
loud = [i for i in range(len(left)) if left[i] or right[i]]

# Stretches of sound with less silence between them than the chosen stop time.
quiet = round(options.stop * rate)
stretches = []
for i in loud:
    if stretches and i - stretches[-1][1] <= quiet: stretches[-1][1] = i
    else: stretches.append([i, i])

expected = []
for first, last in stretches:
    # The start is the first frame anyone could hear, over -80 dB.
    while max(abs(left[first]), abs(right[first])) <= 838: first += 1
    keys = [k["note"] for k in truth["keys"] if first / rate - 0.05 < k["at"] <= last / rate]
    has_key = any(first / rate - 0.05 < k["at"] <= first / rate for k in truth["keys"])
    if options.trigger == "anySound" or has_key: expected.append((first, last, keys))

files = sorted(p for p in options.folder.glob("*") if not p.name.startswith("."))
print(f"{len(files)} files, {len(expected)} expected, {rate:.0f} Hz")
check(len(files) == len(expected), "one file for every sound, and none for anything else")
check(not list(options.folder.glob(".*.recording")), "no unfinished files left behind")

lead = round(options.lead * rate)
for path, (first, last, keys) in zip(files, expected):
    file_rate, file_left, file_right = read_wav(path)
    began = truth["unixTime"] + first / rate
    print(f"{path.name}  ({len(file_left) / file_rate:.3f} s, notes {keys})")
    check(file_rate == rate, f"sample rate {file_rate}")

    wanted = [side[max(0, first - lead):last + 1 + quiet] for side in (left, right)]
    padding = [0] * max(0, lead - first)
    wanted = [padding + side for side in wanted]
    lead_found = next((i for i in range(len(file_left)) if file_left[i] or file_right[i]), len(file_left))
    check(lead_found == lead, f"{lead_found / rate * 1000:.2f} ms before the sound, {options.lead * 1000:.0f} chosen")
    tail = next((i for i in range(len(file_left)) if file_left[-1 - i] or file_right[-1 - i]), len(file_left))
    check(tail == quiet, f"{tail / rate * 1000:.2f} ms of absolute silence at the end, {options.stop * 1000:.0f} chosen")
    if [file_left, file_right] == wanted:
        check(True, "every single bit is what the app played")
    else:
        count = min(len(file_left), len(wanted[0]))
        worst = max((abs(a - b) for a, b in zip(file_left + file_right, wanted[0][:len(file_left)] + wanted[1][:len(file_right)])), default=0)
        energy = sum(b * b for b in wanted[0][:count]) or 1
        gain = sum(a * b for a, b in zip(file_left, wanted[0])) / energy
        check(False, f"differs from what the app played: length {len(file_left)} instead of {len(wanted[0])}, "
                     f"worst error {worst / (1 << 23):.6f}, level {gain:.4f}")

    named = re.fullmatch(r"(\d\d)-(\d\d)-(\d\d)-(\d\d\d)\.wav", path.name)
    if named:
        hour, minute, second, millisecond = map(int, named.groups())
        day = datetime.datetime.fromtimestamp(began).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
        off = day + hour * 3600 + minute * 60 + second + millisecond / 1000 - began
        check(abs(off) < 0.03, f"named after the moment it was heard, {off * 1000:+.1f} ms off")
    else:
        check(False, "named hour-minute-second-millisecond")

heard = truth["heard"]
if heard and any(heard):
    print(f"the audio device heard up to {max(heard):.4f}")
if options.muted: check(max(heard, default=0) == 0, "the app is silent for the audio device while it is recorded")
elif options.muted is False and heard: check(max(heard) > 0.2, "the app can still be heard")

print("ALL GOOD" if not problems else f"{len(problems)} PROBLEMS")
sys.exit(1 if problems else 0)
