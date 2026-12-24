"""Draws the pixel backgrounds and crabs that theme.json lists, and the nginx configuration that picks one (README.md).

    draw.py <out> <the path nginx serves it from>

Backgrounds are 640x360 and crabs 40x28 pixels, the pages show each pixel at 4 CSS pixels or more.
Always the same pictures: every random choice has a fixed seed.

    <out>/{background,crab}/<name>.png         the picture, an animated PNG when it moves
    <out>/still/{background,crab}/<name>.png   its first frame
    <out>/strip/<name>.webp                    a background's frames in columns of 16, for background.js
    <out>/theme.json, <out>/nginx/             what there is, and how nginx picks one
"""

import colorsys
import json
import math
import random
import sys
from concurrent.futures import ProcessPoolExecutor
from itertools import pairwise
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

W, H = 640, 360
CX, CY = W // 2, H // 2
NIGHT = "0b0c09"
FRAMES = 16  # of a loop
LONG = 64  # of one that turns or tells a story
FRAME_MS = 125
TURN = 2 * math.pi / FRAMES

BAYER = np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]) / 16 + 1 / 32
DITHER = np.tile(BAYER, (H // 4, W // 4))
YY, XX = np.mgrid[0:H, 0:W] + 0.5


def rgb(colour):
    return tuple(int(colour[i : i + 2], 16) for i in (0, 2, 4))


def ramp(value, colours):
    """0..1 to a palette, with an ordered dither between its steps."""
    steps = len(colours) - 1
    index = np.clip(np.floor(np.clip(value, 0, 1) * steps + DITHER), 0, steps).astype(int)
    return np.array([rgb(c) for c in colours], np.uint8)[index]


def noise(seed, cell, octaves=4):
    """Smooth noise, 0..1, its largest shapes `cell` pixels wide."""
    rng = np.random.default_rng(seed)
    total, weight = np.zeros((H, W)), 0
    for octave in range(octaves):
        size = max(2, cell >> octave)
        grid = rng.random((H // size + 2, W // size + 2))
        gy, gx = YY / size, XX / size
        iy, ix = gy.astype(int), gx.astype(int)
        fy, fx = gy - iy, gx - ix
        fy, fx = fy * fy * (3 - 2 * fy), fx * fx * (3 - 2 * fx)
        top = grid[iy, ix] * (1 - fx) + grid[iy, ix + 1] * fx
        low = grid[iy + 1, ix] * (1 - fx) + grid[iy + 1, ix + 1] * fx
        total += (top * (1 - fy) + low * fy) / 2**octave
        weight += 1 / 2**octave
    return total / weight


def stars(img, seed, count, taken=None, frame=0, loop=3 * FRAMES):
    """They twinkle, each once in `loop` frames. In a shorter loop only some get to."""
    r = random.Random(seed)
    for _ in range(count):
        x, y = r.randrange(W), r.randrange(H)
        colour = rgb(r.choice(["2b3440", "475569", "475569", "64748b", "cbd5e1"]))
        big, dim = r.random() < 0.05, r.random() * loop
        if taken is not None and taken[y, x]:
            continue
        if (frame - dim) % loop < 3 or abs(frame - dim) < 2:
            colour, big = rgb("1c222b"), False
        img[y, x] = colour
        if big and 1 < x < W - 2 and 1 < y < H - 2:
            img[y, x] = rgb("ecede7")
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                img[y + dy, x + dx] = rgb("475569")


# Backgrounds. Each returns its frames, one if it does not move. A sign-in card covers about 90x95 in the middle, a
# phone shows about 98x211 around it.


def hole():
    """The disk flows into it."""
    x, y = XX - CX, YY - CY
    r, a = np.hypot(x, y), np.arctan2(y, x)
    flat = np.hypot(x, y * 7.5)  # the disk, nearly edge on
    edge = 62
    frames = []
    for f in range(FRAMES):
        light = np.exp(-(((r - edge - 3) / 2.2) ** 2)) * 1.1
        bent = np.where(r > edge, np.exp(-(r - edge) / 15), 0) * 0.62 * (0.6 + 0.4 * np.abs(np.sin(a)))
        light += bent * (0.75 + 0.25 * np.sin(r * 0.55 + 3 * np.sin(a * 2) + f * TURN))
        disk = np.where(flat > edge + 6, np.exp(-(flat - edge) / 105), 0) * (0.8 + 0.2 * np.sin(flat * 0.33 + f * TURN)) * 1.05
        disk *= 1 - 0.35 * x / 300  # the side that comes towards you is brighter
        light = np.where((y > -3) | (r > edge), np.maximum(light, disk), light)
        img = ramp(light, [NIGHT, "1d120a", "3f200e", "7a3a14", "bf641f", "f2a45c", "fde3b8"])
        stars(img, 3, 420, (light > 0.05) | (r < edge), f)
        frames.append(img)
    return frames


def two_holes():
    """Two black holes circle each other and merge. The waves run out, and the one that is left fades for the next pair."""
    joined = 40  # the frame they touch
    big, small, whole = 34, 25, 58  # less than both together: the waves carry some away

    def body(light, cx, cy, edge, phase, power=1.0):
        """Draws one over `light`, as hole() does but with a smaller disk."""
        x, y = XX - cx, YY - cy
        r, a = np.hypot(x, y), np.arctan2(y, x)
        flat = np.hypot(x, y * 6)
        own = np.exp(-(((r - edge - 2) / 1.9) ** 2)) * 1.1
        bent = np.where(r > edge, np.exp(-(r - edge) / (edge * 0.24)), 0) * 0.62 * (0.6 + 0.4 * np.abs(np.sin(a)))
        own += bent * (0.8 + 0.2 * np.sin(r * 0.55 + phase))
        disk = np.where(flat > edge * 1.1, np.exp(-(flat - edge) / (edge * 1.15)), 0) * (1 - 0.35 * x / (edge * 5))
        disk *= 0.85 + 0.2 * np.sin(flat * 0.4 + phase)
        own = np.where((y > -2) | (r > edge), np.maximum(own, disk), own) * power
        return np.where(r < edge, light * (1 - power) + own, np.maximum(light, own))

    frames = []
    far = np.hypot(XX - CX, (YY - CY) * 1.25)
    angle = np.arctan2((YY - CY) * 1.25, XX - CX)
    for f in range(LONG):
        phase = f * TURN * 2
        light, waves = np.zeros((H, W)), np.zeros((H, W))
        if f < joined or f >= LONG - 6:
            t = f if f < joined else f - LONG  # the pair is there before the loop starts over
            left = (joined - t) / joined
            apart = 172 * max(left, 0) ** 0.42
            turn = 0.35 + 7.6 * (1 - max(left, 0) ** 0.6 if left <= 1 else -(left - 1) * 0.6)
            power = min(1, (t + 7) / 7)
            pair = []
            for edge, share, side in ((big, 0.85, 0), (small, 1.1, math.pi)):
                px, py = math.cos(turn + side) * apart * share, math.sin(turn + side) * apart * share * 0.62
                pair.append((py, CX + px, CY + py, edge))
            # The gas between them, and the waves that they stir up, both wound by the turning.
            wound = 0.5 + 0.5 * np.cos(2 * (angle - turn) + far * 0.085)
            waves = wound**3 * np.clip((far - apart * 0.7) / 60, 0, 1) * np.exp(-far / 260) * (0.2 + 0.5 * (1 - left)) * power
            light = wound**5 * np.exp(-(((far - apart * 0.8) / (18 + apart * 0.2)) ** 2)) * 0.42 * power
            for _, px, py, edge in sorted(pair):  # the nearer one last
                light = body(light, px, py, edge, phase, power)
        if f >= joined:
            since = f - joined
            shake = 9 * math.exp(-since / 4) * math.cos(since * 1.9)  # it rings like a bell
            power = min(1, (LONG - f) / 7)
            light = np.maximum(light, body(np.zeros((H, W)), CX, CY, whole + shake, phase, power))
            light += np.exp(-since / 2) * np.exp(-((far / 115) ** 2)) * (np.hypot(XX - CX, YY - CY) > whole + shake)
            for late, strength in ((0, 1.0), (4, 0.75), (8, 0.5)):
                if since >= late:
                    front = 60 + (since - late) * 21
                    ring = np.exp(-(((far - front) / 7) ** 2)) * strength * math.exp(-(since - late) / 14)
                    waves = np.maximum(waves, ring)
        img = ramp(waves, [NIGHT, "10161f", "1b2947", "2f4a7a", "5f8fc0", "bfe0f4"])
        stars(img, 13, 420, (light > 0.05) | (waves > 0.25), f, LONG)
        glow = ramp(light, [NIGHT, "1d120a", "3f200e", "7a3a14", "bf641f", "f2a45c", "fde3b8"])
        hidden = np.zeros((H, W), bool)
        on = light > 0.06
        if f < joined:
            for _, px, py, edge in pair:
                hidden |= np.hypot(XX - px, YY - py) < edge
        else:
            hidden = (np.hypot(XX - CX, YY - CY) < whole + shake) & (power > DITHER)
        img[hidden] = rgb(NIGHT)
        img[on] = glow[on]
        frames.append(img)
    return frames


def galaxy():
    """It turns once in two loops: its two arms are the same."""
    tilt, squash, size = -0.42, 0.5, 235
    c, s = math.cos(tilt), math.sin(tilt)

    def spiral(cx, cy, size, tilt, squash, wind, phase, turn=0.0, clumps=None):
        c, s = math.cos(tilt), math.sin(tilt)
        x, y = XX - cx, YY - cy
        u, v = (x * c + y * s) / size, (-x * s + y * c) / (size * squash)
        r, a = np.hypot(u, v) + 1e-6, np.arctan2(v, u) + turn
        arm = (0.5 + 0.5 * np.cos(2 * (a - wind * np.log(r + 0.08)) + phase)) ** 2.2
        if clumps is None:
            grain = np.random.default_rng(int(size)).random((H, W))
        else:  # they turn with the arms
            up, across = CY + r * np.sin(a) * 160, CX + r * np.cos(a) * 160
            grain = clumps[np.clip(up, 0, H - 1).astype(int), np.clip(across, 0, W - 1).astype(int)]
        return np.exp(-r * 2.3) * (0.18 + 1.25 * arm) * (0.8 + 0.4 * grain) + np.exp(-((r / 0.16) ** 2)) * 0.35

    clumps = noise(235, 10, 3)
    clumps = np.clip((clumps + clumps[::-1, ::-1] - 1) * 1.6 + 0.5, 0, 1)
    far = np.maximum(spiral(150, 78, 34, 0.6, 0.45, 2.2, 0), spiral(505, 290, 30, -0.9, 0.6, 2.4, 1)) * 0.8
    rng = np.random.default_rng(4)
    own = [(*p, "ee9ac0" if p[2] < 0.5 else "ecede7") for p in zip(rng.random(900), rng.random(900), rng.random(900), strict=True)]
    frames = []
    for f in range(LONG):
        turn = math.pi * f / LONG
        near = spiral(CX, CY, size, tilt, squash, 2.5, 0.6, turn, clumps)
        near = np.minimum(near, 0.6 + near * 0.12)  # a page lies over the core
        light = np.maximum(near, far)
        img = ramp(light, [NIGHT, "14161f", "232a44", "3b4a78", "5f78b0", "9db4dc", "e6edf7"])
        stars(img, 8, 520, light > 0.12, f, LONG)
        for out, at, _, colour in own:
            r = 0.1 + 1.0 * out
            for side in (0, math.pi):
                a = at * math.pi + side - turn
                u, v = r * math.cos(a) * size, r * math.sin(a) * size * squash
                x, y = int(CX + u * c - v * s), int(CY + u * s + v * c)
                if 0 <= x < W and 0 <= y < H and 0.2 < near[y, x] < 0.62:
                    img[y, x] = rgb(colour)
        frames.append(img)
    return frames


PEACOCK = dict(barbs=("12332c", "0e2622"), stem="3f6b4a", eye=("1f5a45", "8a6a2c", "1f9a8f", "2447a8", "10163c"), glint="8be0d0")
WHITE_PEACOCK = dict(
    barbs=("2b3038", "20242a"), stem="8a94a3", eye=("76808f", "aab4c2", "dfe6ee", "ffffff", "c9b46a"), glint="fff6cf"
)


def feathers(colours=PEACOCK, shine=1.35, night=8):
    """A light runs out along the feathers."""
    im = Image.new("RGB", (W, H), rgb(NIGHT))
    d = ImageDraw.Draw(im)
    ox, oy = CX, CY + 30

    def feather(angle, length, size):
        ca, sa = math.cos(angle), math.sin(angle)

        def at(along, across):
            return (ox + along * ca - across * sa, oy + along * sa + across * ca)

        for t in range(8, int(length), 3):
            wide = (5 + t * 0.035) * min(1, (length - t) / 18 + 0.35)
            for side in (-1, 1):
                d.line([at(t, 0), at(t + wide * 0.9, side * wide)], fill=rgb(colours["barbs"][t // 3 % 2 == 0]))
        d.line([at(8, 0), at(length, 0)], fill=rgb(colours["stem"]))
        rings = ((0, 13, 9.5), (0, 11, 7.8), (-0.5, 8.5, 6), (-1.5, 5.6, 4.2), (-3, 3, 2.4))
        for (shift, long, wide), colour in zip(rings, colours["eye"], strict=True):
            egg = []
            for i in range(28):
                b = 2 * math.pi * i / 28
                egg.append(at(length + shift + long * size * math.cos(b), wide * size * math.sin(b) * (1 + 0.18 * math.cos(b))))
            d.polygon(egg, fill=rgb(colour))
        d.point(at(length + 4.5 * size, -1.5 * size), fill=rgb(colours["glint"]))

    for row, (length, count, size) in enumerate(
        ((330, 34, 1.3), (272, 30, 1.2), (216, 26, 1.1), (163, 22, 1.0), (114, 17, 0.85))
    ):
        for i in range(count + 1):
            feather(math.pi * (0.88 + (i + row % 2 * 0.5) * 1.24 / count), length, size)
    img = np.array(im)
    r = np.hypot(XX - ox, YY - oy)
    dark = np.clip((r - 215) / 190, 0, 0.8) > DITHER
    img[dark] = (img[dark] * 0.45).astype(np.uint8)
    empty = np.all(img == rgb(NIGHT), axis=2)
    eyes = img.max(2) > 95
    lit = np.clip(img * shine + night, 0, 255).astype(np.uint8)
    frames = []
    for f in range(FRAMES):
        gap = np.abs((r - f * 420 / FRAMES + 210) % 420 - 210)
        frame = np.where((eyes & (gap < 26))[..., None], lit, img)
        stars(frame, 5, 160, ~empty, f)
        frames.append(frame)
    return frames


def racks(leds=("5cc491", "5cc491", "5cc491", "cbd5e1", "f2a45c"), screen="5cc491"):
    r = random.Random(12)
    im = Image.new("RGB", (W, H), rgb(NIGHT))
    d = ImageDraw.Draw(im)
    top, bottom = 64, 282
    lights = []

    def led(x, y, on=0.85):
        lights.append((x, y, rgb(r.choice(leds)) if r.random() < on else None, r.random(), r.randrange(FRAMES)))

    for x in range(0, W, 8):
        d.line([(x, 34), (x + 4, 34)], fill=rgb("2e3029"))
    d.rectangle([0, 38, W, 41], fill=rgb("22241e"))
    d.line([(0, 38), (W, 38)], fill=rgb("3a3d34"))
    heights = {"server": 7, "disks": 13, "switch": 7, "gap": 5, "patch": 8, "screen": 18}
    for x in range(-8, W, 52):
        for k in range(r.randint(2, 4)):
            cx, lean = x + 12 + k * 6, r.randint(-3, 3)
            d.line([(cx, 41), (cx + lean, 52), (cx + lean, top)], fill=rgb(r.choice(["334155", "475569", "64748b", "7a3a14"])))
        d.rectangle([x, top, x + 47, bottom], fill=rgb("171813"), outline=rgb("3a3d34"))
        d.rectangle([x + 3, top + 4, x + 44, bottom - 5], fill=rgb("0d0e0b"))
        y, cords = top + 6, []
        while y < bottom - 14:
            unit = r.choice(["server", "server", "disks", "switch", "gap", "patch", "screen"])
            h = heights[unit]
            if y + h > bottom - 7:
                break
            if unit != "gap":
                d.rectangle([x + 5, y, x + 42, y + h - 2], fill=rgb("22241e"))
                d.line([(x + 5, y), (x + 42, y)], fill=rgb("33362d"))
            if unit == "server":
                for q in range(x + 8, x + 28, 2):
                    d.point((q, y + 3), fill=rgb("0d0e0b"))
                led(x + 36, y + 3)
                led(x + 39, y + 3)
            elif unit == "disks":
                for q in range(x + 7, x + 40, 5):
                    d.rectangle([q, y + 2, q + 3, y + 9], fill=rgb("14150f"), outline=rgb("3a3d34"))
                    led(q + 1, y + 8, 0.7)
            elif unit == "switch":
                for q in range(x + 8, x + 40, 2):
                    led(q, y + 2, 0.55)
                    d.point((q, y + 4), fill=rgb("0d0e0b"))
            elif unit == "patch":
                for q in range(x + 8, x + 40, 4):
                    d.point((q, y + 3), fill=rgb("64748b"))
                    if r.random() < 0.45:
                        box = [q, y - 4, min(q + r.choice([8, 12]), x + 40), y + r.randint(9, 15)]
                        cords.append((box, r.choice(["475569", "64748b", "94a3b8"])))
            elif unit == "screen":
                d.rectangle([x + 8, y + 3, x + 26, y + 13], fill=rgb("0b1512"), outline=rgb("3a3d34"))
                for q in range(5, 12, 2):
                    d.line([(x + 10, y + q), (x + 10 + r.randint(3, 13), y + q)], fill=rgb(screen))
                led(x + 36, y + 4)
                led(x + 36, y + 8)
            y += h
        for box, colour in cords:
            d.arc(box, 0, 180, fill=rgb(colour))
    room = np.array(im)
    rows = H - bottom - 3
    frames = []
    for f in range(FRAMES):
        img = room.copy()
        for x, y, colour, habit, phase in lights:
            if not 0 <= x < W:
                continue
            if habit < 0.1:  # a slow blink
                on = (f + phase) % FRAMES < FRAMES // 2
            elif habit < 0.32:  # traffic
                on = (f * 7 + phase * 5) % 11 > 3
            else:
                on = True
            if tuple(img[y, x]) in (rgb("22241e"), rgb("14150f"), rgb("3a3d34")):  # not one that a cord hangs over
                img[y, x] = colour if colour and on else rgb("2e3029")
        mirror = img[bottom - rows + 1 : bottom + 1][::-1] * 0.5  # the floor
        seen = np.linspace(0.5, 0, rows)[:, None] > DITHER[bottom + 3 :]
        img[bottom + 3 :] = np.where(seen[..., None], mirror, rgb(NIGHT)).astype(np.uint8)
        img[bottom + 1 : bottom + 3] = rgb("22241e")
        frames.append(img)
    return frames


def racks_on_fire():
    """The same racks on a bad day. The flames are the old Doom fire: heat rises, drifts and cools."""
    rooms = racks(("ff5a4d", "ff5a4d", "ff8a80", "f2a45c"), "ff5a4d")
    rng = np.random.default_rng(6)
    colours = ["2a0f08", "4a160a", "7a240c", "a8380f", "d45a14", "f08a24", "f9b949", "fde9a8"]
    heat = np.zeros((H, W))
    frames = []
    column = np.arange(W)
    source = 0.75 + 0.5 * noise(9, 48, 2)[0]
    for step in range(260 + FRAMES * 3):
        heat[-1] = source
        drift = rng.integers(-1, 2, (H - 1, W))
        heat[:-1] = np.maximum(0, heat[1:][np.arange(H - 1)[:, None], (column + drift) % W] - rng.random((H - 1, W)) * 0.0135)
        if step >= 260 and (step - 260) % 3 == 0:
            flame = ramp(heat, colours)
            glow = np.clip(
                rooms[len(frames)] * (1 + 0.9 * np.clip((YY - 60) / 240, 0, 1))[..., None] * (1.12, 0.95, 0.85), 0, 255
            )
            frames.append(np.where((heat > 0.1 + 0.12 * DITHER)[..., None], flame, glow).astype(np.uint8))
    return frames


def ridge(seed, base, height, rough, octaves=5):
    """A jagged skyline, the y of each column."""
    rng = np.random.default_rng(seed)
    line = np.zeros(W)
    for octave in range(octaves):
        points = int(5 * rough * 2**octave) + 2
        line += np.interp(np.arange(W), np.linspace(0, W, points), rng.uniform(-1, 1, points)) / 1.9**octave
    return base - line * height


def mountains(aurora=False):
    sky = ["0b0c09", "0d1118", "121a2b", "1b2947", "2b3f66", "4a5f8c"]
    img = ramp(np.clip((YY - 40) / 250, 0, 1) * (0.62 if aurora else 1), sky)
    night = YY > 230
    if not aurora:
        x, y = XX - 452, YY - 112
        halo = np.exp(-np.hypot(x, y) / 34) * 0.55
        lit = halo > DITHER * 0.9
        img[lit] = np.clip(img[lit] + np.array((22, 28, 40)), 0, 255)
        moon = np.hypot(x, y) < 21
        img[moon] = ramp(0.95 - (x + y) / 75 - 0.3 * (noise(3, 14, 2) > 0.6), ["64748b", "94a3b8", "cbd5e1", "f4f1e4"])[moon]
        night = night | moon
    skies = []
    for f in range(FRAMES):
        t = f * TURN
        frame = img.copy()
        stars(frame, 21, 520, night, f)
        if aurora:
            for k, (low, tall, colours) in enumerate(
                ((182, 95, ("0f3b33", "1a6b52", "2fae78", "8af0b4")), (150, 120, ("241a45", "4a2c78", "8a4ab0", "d890e0")))
            ):
                x = XX / W * 2 * math.pi
                foot = low + 24 * np.sin(x * 1.5 + k * 2 + 0.5 * np.sin(t)) + 9 * np.sin(x * 4 + t + k)
                rays = 0.62 + 0.38 * np.sin(x * 34 + 5 * np.sin(x * 3 + t) + k) * np.sin(x * 13 - t + k)
                up = foot - YY
                light = np.where(up > 0, np.exp(-up / tall * 2.4), np.exp(up / 4)) * rays * (0.9 if k == 0 else 0.62)
                on = light > 0.14 + 0.2 * DITHER
                frame[on] = ramp(light, colours)[on]
        skies.append(frame)
    layers = (
        (31, 196, 40, 1.6, "24304a", "3a4a6a"),
        (32, 232, 26, 1.8, "182134", "243049"),
        (33, 264, 15, 2.2, "10161f", "18202c"),
    )
    for frame in skies:
        for seed, base, height, rough, dark, light in layers:
            line = ridge(seed, base, height, rough)
            depth = YY - line[None, :]
            slope = np.gradient(np.convolve(np.pad(line, 3, mode="edge"), np.ones(7) / 7, "valid"))[None, :]
            face = np.clip(0.55 - depth / 90 - slope * 0.5, 0, 1)
            frame[depth > 0] = ramp(face, [dark, light])[depth > 0]
            if seed == 31:
                snow = (depth > 0) & (depth < (200 - line[None, :]) * 0.42 * (0.35 + 1.3 * noise(5, 9, 2)))
                frame[snow] = ramp(0.62 - slope * 0.7, ["64748b", "94a3b8", "cbd5e1"])[snow]
        r = random.Random(4)
        ground = ridge(34, 300, 5, 1.2, 2)
        frame[YY > ground[None, :]] = rgb("07090a")
        for x in range(-4, W + 4, 5):
            px, tall = x + r.randint(-2, 2), r.randint(13, 34)
            foot = int(ground[min(max(px, 0), W - 1)]) + 3
            for i in range(tall):
                half = int((i % 6) * 0.55 + i * 0.17)
                yy = foot - tall + i
                if 0 <= yy < H:
                    frame[yy, max(0, px - half) : max(0, px + half + 1)] = rgb("07090a")
    return skies


def city():
    img = ramp(np.clip((YY - 30) / 235, 0, 1), ["0b0c09", "10101c", "1b1733", "33204f", "5c2c62", "96435f", "d0705a"])
    stars(img, 44, 260, YY > 150)
    im = Image.fromarray(img)
    d = ImageDraw.Draw(im)
    r = random.Random(27)
    water = 268
    beacons = []
    for low, high, wall, edge, windows, lit in (
        (70, 130, "2a1c40", "35244d", ("5c4a66",), 0.16),
        (45, 125, "17142a", "211c38", ("c98a4a", "8a6a8a"), 0.3),
        (22, 92, "0d0d17", "191827", ("f9c96a", "f2a45c", "9db4dc"), 0.42),
    ):
        x = -6
        while x < W:
            wide, tall = r.randint(16, 38), r.randint(low, high)
            top = water - tall
            d.rectangle([x, top, x + wide, water], fill=rgb(wall))
            d.line([(x, top), (x, water)], fill=rgb(edge))
            d.line([(x, top), (x + wide, top)], fill=rgb(edge))
            roof = r.random()
            if roof < 0.22:
                d.line([(x + wide // 2, top - r.randint(8, 18)), (x + wide // 2, top)], fill=rgb(edge))
                beacons.append((x + wide // 2, top - 8))
            elif roof < 0.4:
                d.rectangle([x + 4, top - 5, x + wide - 6, top], fill=rgb(wall))
            for wy in range(top + 4, water - 3, 5):
                for wx in range(x + 3, x + wide - 2, 4):
                    if r.random() < lit:
                        d.rectangle([wx, wy, wx + 1, wy + 1], fill=rgb(r.choice(windows)))
            x += wide + r.choice([0, 1, 1, 5])
    dry = np.array(im)
    rows = H - water
    glint = np.random.default_rng(2).random((rows, W))
    frames = []
    for f in range(FRAMES):
        img = dry.copy()
        for i, (x, y) in enumerate(beacons):
            if 0 <= x < W and (f + i * 5) % FRAMES < FRAMES // 2:
                img[y, x] = rgb("ff5a4d")
        shift = np.round(np.sin(np.arange(rows) * 1.1 + f * TURN) * np.linspace(1, 3.4, rows)).astype(int)
        for i in range(rows):
            line = np.roll(img[water - 1 - i], shift[i], axis=0) * (0.62 - 0.35 * i / rows)
            img[water + i] = np.where((glint[i] < 0.06)[:, None], line * 1.6 + 8, line).clip(0, 255)
        frames.append(img)
    return frames


def reef():
    return [reef_frame(f * TURN, f / FRAMES) for f in range(FRAMES)]


def reef_frame(t, step):
    light = np.clip(1 - YY / 300, 0, 1) ** 1.35
    fan = (XX - 250) / (YY + 90)
    beams = np.clip(np.sin(fan * 21 + 0.5 * math.sin(t)) * np.sin(fan * 9 + 1 + 0.4 * math.cos(t)), 0, 1) * np.clip(
        1 - YY / 262, 0, 1
    )
    img = ramp(light * 0.72 + beams * 0.32, ["06100f", "08201f", "0b3236", "10505a", "1a7a82", "3fb0ac", "a5e6d2"])
    im = Image.fromarray(img)
    d = ImageDraw.Draw(im)
    r = random.Random(8)
    for x, y, count, colour in ((165, 128, 18, "0a2a30"), (478, 158, 14, "0c363c"), (330, 92, 10, "0c363c")):
        for _ in range(count):
            fx, fy = x + r.randint(-42, 42) + round(2 * math.sin(t)), y + r.randint(-13, 13)
            d.rectangle([fx, fy, fx + 4, fy + 1], fill=rgb(colour))
            d.point([(fx - 1, fy - 1), (fx - 1, fy + 2), (fx + 5, fy)], fill=rgb(colour))
    for _ in range(34):
        x, tall, phase = r.randint(0, W), r.randint(55, 190), r.random() * 6
        dark, leaf = r.choice((("0a2b20", "11402c"), ("0d3a28", "1b5c3a"), ("134a2e", "2b7a48")))
        for i in range(tall):
            px, py = x + (5 * math.sin(i / 17 + phase) + 2.6 * math.sin(t + phase - i / 40)) * i / tall * 1.6, 284 - i
            d.line([(px, py), (px + 1, py)], fill=rgb(dark))
            if i % 7 == 3:
                side = 1 if i % 14 == 3 else -1
                d.polygon([(px, py), (px + side * 7, py - 4), (px + side * 2, py - 4)], fill=rgb(leaf))
    img = np.array(im)
    sand = ridge(61, 270, 4, 1.2, 3)
    under = YY > sand[None, :]
    img[under] = ramp(np.clip(1 - (YY - 254) / 95, 0, 1) * 0.9 + noise(7, 6, 1) * 0.15, ["0c1a18", "1d2f2a", "3a4a3c", "6b6a4c"])[
        under
    ]
    im = Image.fromarray(img)
    d = ImageDraw.Draw(im)
    for _ in range(46):
        x = r.randint(0, W - 1)
        foot, kind = int(sand[x]) + r.randint(0, 12), r.random()
        dark, bright = r.choice((("8a2f4a", "e0567a"), ("a8481f", "f2843c"), ("5b3a86", "a06ad0"), ("a07a1f", "f0c04a")))
        if kind < 0.4:  # a fan of branches
            for k in range(-3, 4):
                tall = r.randint(10, 20)
                d.line([(x, foot), (x + k * 2, foot - tall // 2), (x + k * 3, foot - tall)], fill=rgb(dark))
                d.point((x + k * 3, foot - tall), fill=rgb(bright))
        elif kind < 0.75:  # a brain
            s = r.randint(5, 11)
            d.pieslice([x - s, foot - s, x + s, foot + s], 180, 360, fill=rgb(dark))
            for q in range(-s + 2, s - 1, 3):
                d.point((x + q, foot - r.randint(1, max(1, s - abs(q) - 1))), fill=rgb(bright))
        else:  # tubes
            for k in range(3):
                tall = r.randint(8, 19)
                d.rectangle([x + k * 5, foot - tall, x + k * 5 + 3, foot], fill=rgb(dark))
                d.line([(x + k * 5, foot - tall), (x + k * 5 + 3, foot - tall)], fill=rgb(bright))
    for _ in range(11):  # strings of bubbles
        x, wide, phase = r.randint(0, W), r.choice([1, 2, 3]), r.random()
        for k in range(r.randint(3, 7)):
            y = 262 - (k + step + phase) * 26
            bx = x + 3 * math.sin(y / 15 + phase * 6)
            d.ellipse([bx, y, bx + wide, y + wide], outline=rgb("7fd0c8"))
    return np.array(im)


def circuit():
    im = Image.new("RGB", (W, H), rgb("08130f"))
    d = ImageDraw.Draw(im)
    for x in range(4, W, 8):
        for y in range(4, H, 8):
            d.point((x, y), fill=rgb("0f2119"))
    r = random.Random(17)
    tones = ("1c5a40", "1c5a40", "236e4e", "2f8a62")

    paths = []

    def trace(points, tone):
        paths.append(points)
        d.line(points, fill=rgb(tone), width=2)
        x, y = points[-1]
        d.ellipse([x - 3, y - 3, x + 3, y + 3], fill=rgb("c98a3a"))
        d.ellipse([x - 1, y - 1, x + 1, y + 1], fill=rgb("08130f"))

    # Every trace starts under the card, the chip of this board. The outer ones turn first, so none cross.
    for side in (-1, 1):
        for i in range(-10, 11):
            y, turn = CY + i * 5, 58 + (10 - abs(i)) * 6
            jog = i * 7 + (4 if i > 0 else -4 if i < 0 else 0)
            end = turn + abs(jog) + r.randint(6, 190)
            trace(
                [
                    (CX + side * 30, y),
                    (CX + side * turn, y),
                    (CX + side * (turn + abs(jog)), y + jog),
                    (CX + side * end, y + jog),
                ],
                r.choice(tones),
            )
        for i in range(-9, 10):
            x, turn = CX + i * 5, 58 + (9 - abs(i)) * 5
            jog = i * 5
            end = turn + abs(jog) + r.randint(4, 70)
            trace(
                [
                    (x, CY + side * 30),
                    (x, CY + side * turn),
                    (x + jog, CY + side * (turn + abs(jog))),
                    (x + jog, CY + side * end),
                ],
                r.choice(tones),
            )
    for x, y, wide, tall in (
        (34, 62, 62, 34),
        (540, 70, 56, 56),
        (60, 250, 48, 48),
        (520, 262, 78, 30),
        (22, 158, 34, 46),
        (590, 168, 34, 48),
        (176, 24, 60, 22),
        (404, 318, 70, 24),
        (170, 316, 44, 26),
        (440, 20, 42, 28),
    ):
        for q in range(x + 4, x + wide - 2, 5):
            d.rectangle([q, y - 3, q + 1, y + tall + 3], fill=rgb("b8bcae"))
        for q in range(y + 4, y + tall - 2, 5):
            d.rectangle([x - 3, q, x + wide + 3, q + 1], fill=rgb("b8bcae"))
        d.rectangle([x, y, x + wide, y + tall], fill=rgb("141612"), outline=rgb("2e3029"))
        d.point((x + 4, y + 4), fill=rgb("cbd5e1"))
        for k in range(2):
            d.line([(x + 10, y + tall // 2 - 2 + k * 4), (x + wide - 12 - k * 8, y + tall // 2 - 2 + k * 4)], fill=rgb("3a3d34"))
    for _ in range(70):
        x, y = r.randrange(6, W - 14, 8), r.randrange(6, H - 10, 8)
        if abs(x - CX) < 150 and abs(y - CY) < 110:
            continue
        body = r.choice(["8a6a3a", "1f1f1c", "46566e"])
        if all(im.getpixel((x + a, y + b)) in (rgb("08130f"), rgb("0f2119")) for a in range(-2, 10) for b in range(-2, 6)):
            d.rectangle([x, y, x + 7, y + 3], fill=rgb("b8bcae"))
            d.rectangle([x + 2, y, x + 5, y + 3], fill=rgb(body))
    # Signals: bright spots that run out along a third of the traces.
    board = np.array(im)
    copper = np.any([np.all(board == rgb(tone), axis=2) for tone in set(tones)], axis=0)
    signals = [(p, r.random()) for p in paths if r.random() < 0.36]
    frames = []
    for f in range(FRAMES):
        spots = Image.new("L", (W, H))
        sd = ImageDraw.Draw(spots)
        for points, phase in signals:
            lengths = [math.dist(a, b) for a, b in pairwise(points)]
            for tail in range(9):
                left = ((f / FRAMES + phase) % 1) * (sum(lengths) + 10) - tail
                for (a, b), length in zip(pairwise(points), lengths, strict=True):
                    if 0 <= left <= length and length:
                        x, y = a[0] + (b[0] - a[0]) * left / length, a[1] + (b[1] - a[1]) * left / length
                        sd.rectangle([x - 1, y - 1, x + 1, y + 1], fill=255 - tail * 22)
                        break
                    left -= length
        glow = np.array(spots) / 255
        img = board.copy()
        on = copper & (glow > 0)
        img[on] = ramp(glow, ["2f8a62", "5cc491", "a8f0cc", "effff6"])[on]
        frames.append(img)
    return frames


# Crabs, on 40x28. The left half of the plain one, the right half mirrors it.
CRAB = """
..............
..oo..........
.oh..o........
.oo.oo...ww...
.ooooo...wk...
..ooo.....o...
...o......o...
...oo..ooooooo
....ooohhooooo
......ohoooooo
...oo.oooooooo
..o..oooookooo
..o...ooooookk
...ooo.ooooooo
..o....sssssss
..o..oo.ssssss
....o.........
....o.........
""".split()
LEFT, TOP = 6, 9
INK = "131411"


def crab(o, h, s, w="f4f4ee", k=INK, dy=0, alpha=255, paint=None):
    """The plain crab in colours: body, highlight, shade, eyes, ink. paint(x, y, key, colour) can change a pixel."""
    keys = dict(o=o, h=h, s=s, w=w, k=k)
    im = Image.new("RGBA", (40, 28))
    for y, row in enumerate(CRAB):
        for x, key in enumerate(row + row[::-1]):
            if key != ".":
                colour = rgb(keys[key])
                if paint:
                    colour = paint(x, y, key, colour)
                im.putpixel((LEFT + x, TOP + y + dy), (*colour, alpha))
    return im


def dots(im, pixels, colour, alpha=255):
    for x, y in pixels:
        if 0 <= x < 40 and 0 <= y < 28:
            im.putpixel((x, y), (*rgb(colour), alpha))


def sparkle(im, x, y, phase, colour="fff6cf"):
    if phase in (0, 2):
        dots(im, [(x, y)], colour)
    elif phase == 1:
        dots(im, [(x, y), (x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)], colour)


def orange():
    return [crab("f2742c", "ffb37a", "a8431a")]


def slate():
    return [crab("7d8da5", "cbd5e1", "475569")]


def green():
    return [crab("3f9a5f", "8fddb4", "1f5a3a")]


def violet():
    return [crab("8a62c4", "c9aef0", "533a80")]


def red():
    return [crab("d2433a", "ff9a8a", "821f22")]


def king():
    frames = []
    for f in range(12):
        im = crab("c8323a", "ff8f86", "7a1a26")
        for y, row in enumerate(("g...g...g", "gg.ggg.gg", "ggggggggg", "grgbgbgrg", "ddddddddd")):
            for x, key in enumerate(row):
                if key != ".":
                    colour = dict(g="f6c445", r="e0483e", b="4aa3e0", d="b07a1e")[key]
                    dots(im, [(15 + x + (x > 4), 10 + y)] + ([(20, 10 + y)] if x == 4 else []), colour)
        sparkle(im, 24, 10, f - 3)
        sparkle(im, 15, 12, f - 8)
        frames.append(im)
    return frames


def shades():
    frames = []
    for f in range(14):
        im = crab("f2742c", "ffb37a", "a8431a")
        drop = min(f, 4) if f < 12 else 4
        y = 8 + drop * 2 + 3
        for x0 in (12, 21):
            dots(im, [(x0 + a, y + b) for a in range(7) for b in range(3) if not (b == 2 and a in (0, 6))], "0c0d10")
            if f in (6, 7, 8, 9):
                dots(im, [(x0 + f - 5, y + 1), (x0 + f - 4, y)], "9fd0f0")
        dots(im, [(x, y) for x in range(11, 29)], "0c0d10")  # the frame
        frames.append(im)
    return frames


def ghost():
    frames = []
    for f in range(12):
        up = round(-1.5 + 1.5 * math.sin(f / 12 * 2 * math.pi))
        fade = 150 + round(60 * math.sin(f / 12 * 2 * math.pi + 1))
        im = crab("9fc4e0", "e6f6ff", "6a93b8", w="ffffff", k="22303c", dy=up - 1, alpha=fade)
        for x in range(13, 27):  # a hem in place of the belly
            if (x + f // 3) % 4 < 2:
                dots(im, [(x, 25 + up)], "6a93b8", fade)
        frames.append(im)
    return frames


def peacock():
    frames = []
    for f in range(12):
        im = Image.new("RGBA", (40, 28))
        d = ImageDraw.Draw(im)
        for row, (length, count) in enumerate(((17.5, 11), (12, 8))):
            for i in range(count):
                a = math.pi * (1.04 + 0.92 * i / (count - 1))
                x, y = 19.5 + math.cos(a) * length, 20 + math.sin(a) * length
                d.line([(19.5, 20), (x, y)], fill=(*rgb("2b7a58"), 255))
                shine = (i + row * 2 - f) % 12 == 0
                d.rectangle([x - 1, y - 1, x + 1, y + 1], fill=(*rgb("e8fff4" if shine else "1fa08f"), 255))
                d.point((x, y), fill=(*rgb("2447c8"), 255))
        im.alpha_composite(crab("2456b8", "5fc8e0", "162f78"))
        frames.append(im)
    return frames


def rainbow():
    frames = []
    for f in range(16):

        def paint(x, y, key, colour, f=f):
            if key in "wk":
                return colour
            value = dict(o=0.95, h=1.0, s=0.62)[key]
            hue = (x / 28 + y / 40 - f / 16) % 1
            return tuple(int(c * 255) for c in colorsys.hsv_to_rgb(hue, 0.4 if key == "h" else 0.72, value))

        frames.append(crab("000000", "000000", "000000", paint=paint))
    return frames


def astronaut():
    frames = []
    for f in range(16):
        up = round(math.sin(f / 16 * 2 * math.pi))
        im = crab("d6dbe3", "ffffff", "8a94a3", dy=up - 1)
        glass = Image.new("RGBA", (40, 28))
        d = ImageDraw.Draw(glass)
        d.ellipse([9, 5 + up, 30, 23 + up], fill=(120, 180, 230, 60), outline=(*rgb("9fc4e0"), 255))
        d.arc([12, 8 + up, 27, 20 + up], 195, 245, fill=(255, 255, 255, 255))
        im.alpha_composite(glass)
        dots(im, [(17, 22 + up), (18, 22 + up)], "e0483e")
        dots(im, [(21, 22 + up), (22, 22 + up)], "4aa3e0")
        for x, y, at in ((3, 4, 1), (35, 6, 7), (6, 24, 11)):
            sparkle(im, x, y, f - at, "cbd5e1")
        frames.append(im)
    return frames


def gold():
    frames = []
    for f in range(18):

        def paint(x, y, key, colour, f=f):
            return rgb("fffbe0") if key in "ohs" and 0 <= x + y - (f * 4 - 8) < 4 else colour

        im = crab("f0b428", "ffe98a", "a86f12", paint=paint)
        for x, y, at in ((4, 6, 2), (33, 9, 6), (20, 9, 9), (36, 22, 12), (9, 25, 14)):
            sparkle(im, x, y, f - at)
        frames.append(im)
    return frames


BACKGROUNDS = dict(
    hole=hole,
    galaxy=galaxy,
    peacock=feathers,
    racks=racks,
    mountains=mountains,
    city=city,
    reef=reef,
    circuit=circuit,
    aurora=lambda: mountains(aurora=True),
) | {
    "two-holes": two_holes,
    "white-peacock": lambda: feathers(WHITE_PEACOCK, 1.5, 14),
    "racks-on-fire": racks_on_fire,
}
CRABS = dict(
    orange=orange,
    slate=slate,
    green=green,
    violet=violet,
    red=red,
    king=king,
    shades=shades,
    ghost=ghost,
    peacock=peacock,
    rainbow=rainbow,
    astronaut=astronaut,
    gold=gold,
)


def save(out, kind, name, frames):
    if kind == "background":  # one palette for all frames, a third of the size
        palette = Image.fromarray(np.concatenate(frames)).quantize(128, dither=Image.Dither.NONE)
        strip = Image.fromarray(np.concatenate(frames)).quantize(palette=palette, dither=Image.Dither.NONE)
        frames = [strip.crop((0, i * H, W, i * H + H)) for i in range(len(frames))]
        (out / "strip").mkdir(parents=True, exist_ok=True)
        columns = Image.new("RGB", (W * math.ceil(len(frames) / FRAMES), H * min(len(frames), FRAMES)))  # WebP ends at 16383
        for i, frame in enumerate(frames):
            columns.paste(frame.convert("RGB"), (i // FRAMES * W, i % FRAMES * H))
        columns.save(out / "strip" / f"{name}.webp", lossless=True, quality=60, method=4)
    for folder in (out / kind, out / "still" / kind):
        folder.mkdir(parents=True, exist_ok=True)
    frames[0].save(out / "still" / kind / f"{name}.png", optimize=True)
    animation = dict(save_all=True, append_images=frames[1:], duration=FRAME_MS, loop=0) if len(frames) > 1 else {}
    frames[0].save(out / kind / f"{name}.png", **animation)


def nginx(theme, root):
    """The random pick, as nginx configuration: `http.conf` for the http block, `server.conf` for each site."""
    pick, served = [], []
    for kind, pictures in theme.items():
        total = sum(p["weight"] for p in pictures.values())
        names = list(pictures)
        lines = [f"  {100 * pictures[n]['weight'] / total:.2f}% {n};" for n in names[1:]] + [f"  * {names[0]};"]
        pick.append("\n".join([f'split_clients "{kind}$request_id" $pixel_{kind} {{', *lines, "}"]))
        for still in ("", "still/"):
            served.append(f"""location = /look/random/{still}{kind}.png {{
  alias {root}/{still}{kind}/$pixel_{kind}.png;
  # The same one for a few minutes, so it stays through the steps of a sign-in.
  expires 5m;
}}""")
    served.append(f"location /look/ {{\n  alias {root}/;\n  expires 1h;\n}}")
    return "\n".join(pick) + "\n", "\n".join(served) + "\n"


def main():
    here, out, root = Path(__file__).parent, Path(sys.argv[1]), sys.argv[2]
    theme = json.loads((here / "theme.json").read_text())
    drawn = dict(background=BACKGROUNDS, crab=CRABS)
    frames = {}
    with ProcessPoolExecutor() as pool:
        for kind, pictures in theme.items():
            if set(pictures) != set(drawn[kind]):
                sys.exit(f"theme.json and draw.py differ in {kind}: {sorted(set(pictures) ^ set(drawn[kind]))}")
            for name in pictures:
                frames[kind, name] = pool.submit(draw, out, kind, name)
        for (kind, name), count in frames.items():
            theme[kind][name]["frames"] = count.result()
    (out / "theme.json").write_text(json.dumps(dict(frameMs=FRAME_MS, width=W, height=H, **theme), indent=1) + "\n")
    conf = out / "nginx"
    conf.mkdir()
    http, server = nginx(theme, root)
    (conf / "http.conf").write_text(http)
    (conf / "server.conf").write_text(server)


def draw(out, kind, name):
    frames = dict(background=BACKGROUNDS, crab=CRABS)[kind][name]()
    save(out, kind, name, frames)
    return len(frames)


if __name__ == "__main__":
    main()
