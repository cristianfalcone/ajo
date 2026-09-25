"""Split a painted vignette into animation layers and displacement fields.

Usage: python art/layers.py <scene> [day]     Scenes live in art/scenes.py.

With `day`, the scene's daytime painting (the source with a -day suffix, the
same drawing in daylight) is cut with the very same measurements into
<scene>-day, so both versions move alike and can cross-fade.

Every layer is cut from the same painting, so compositing them at rest
reproduces it. Each layer is saved cropped to its box, with an optional field
image at half resolution whose channels the WebGL compositor reads as:

  R  motion weight: grass height, how much of a pull a string takes, or the
     position along a hanging part (0 at its root, 1 at its free end)
  G  swash: 1 in the water, fading up the sand
  B  glints: small warm highlights on the water
  A  light, stored inverted (255 - 230 * light) so encoders never drop the RGB
     of unlit pixels: lamps and indicator lights that glow and flicker

public/art/<scene>/layout.json records the painting size and where each layer
sits. Requires numpy, Pillow and scipy (development tools, not site dependencies).
"""
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage as nd

from scenes import SCENES

ROOT = Path(__file__).resolve().parent
OPAQUE = 253  # the generator's matte tops out here
MARGIN = 28   # room around each layer's paint for it to move into


def smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def load(scene):
    image = np.array(Image.open(ROOT / scene['source']).convert('RGBA')).astype(np.float32)
    alpha = np.clip(image[..., 3] / OPAQUE, 0, 1)
    # Stray specks the matte left in empty sky: faint pixels far from any paint.
    alpha[(alpha < 0.08) & (nd.distance_transform_edt(alpha < 0.2) > 6)] = 0
    # Decontaminate edges: the thin band just outside opaque paint takes the
    # color of its nearest opaque pixel, removing the red and yellow fringes the
    # matte left. Translucent paint further away (a beam, spray) keeps its color.
    distance, (iy, ix) = nd.distance_transform_edt(alpha < 0.9, return_indices=True)
    rgb = image[..., :3].copy()
    band = (distance > 0) & (distance <= 3)
    rgb[band] = image[..., :3][iy[band], ix[band]]
    if scene.get('solid'):
        # Everything below the first solid paint of a column is solid (sand under a crest).
        alpha = np.maximum(alpha, np.maximum.accumulate(alpha > 0.6, axis=0).astype(np.float32))
    if scene.get('shear'):
        # A vertical shear lowers the right side: slopes flatten while verticals (grass) stay upright.
        h, w = alpha.shape
        ys, xs = np.mgrid[0:h, 0:w].astype(np.float32)
        source = [ys - scene['shear'] * xs, xs]
        premultiplied = [nd.map_coordinates(rgb[..., i] * alpha, source, order=1, cval=0) for i in range(3)]
        alpha = nd.map_coordinates(alpha, source, order=1, cval=0)
        rgb = np.dstack(premultiplied) / np.maximum(alpha, 1e-3)[..., None]
    if scene.get('horizon'):
        # The top edge is the horizon: it melts into the sky above it.
        rows = np.arange(alpha.shape[0], dtype=np.float32)[:, None]
        alpha = alpha * smoothstep(0, scene['horizon'] * alpha.shape[0], rows)
    if scene.get('blur'):
        # Out of focus: blur the premultiplied paint, so edges soften into transparency without darkening.
        sigma = scene['blur']
        alpha, premultiplied = nd.gaussian_filter(alpha, sigma), np.dstack([nd.gaussian_filter(rgb[..., i] * image[..., 3] / OPAQUE, sigma) for i in range(3)])
        rgb = premultiplied / np.maximum(alpha, 1e-3)[..., None]
    return rgb, alpha


def draw(shape, spec):
    """A mask from a declarative shape: polygon, stroke (polyline with a radius), disc, boxes,
    ellipse (center, radii), ring (center, outer radii, inner radii), union ([shapes]) or
    minus (shape, [shapes])."""
    kind, *args = spec
    if kind == 'union': return np.any([draw(shape, s) for s in args[0]], axis=0)
    if kind == 'spokes':
        # Spokes of a wheel seen as an ellipse: strips along rays in the wheel's own plane,
        # widening where they flare into the hub and the rim. Widths are in units of the radius.
        (cx, cy), (rx, ry), tilt, angles, half, r0, r1 = args
        ys, xs = np.mgrid[0:shape[0], 0:shape[1]]
        c, s_ = np.cos(np.radians(tilt)), np.sin(np.radians(tilt))
        u, v = (c * (xs - cx) + s_ * (ys - cy)) / rx, (-s_ * (xs - cx) + c * (ys - cy)) / ry
        radius = np.hypot(u, v)
        width = half + 0.07 * smoothstep(r1 - 0.12, r1, radius) + 0.07 * (1 - smoothstep(r0, r0 + 0.15, radius))
        near = np.zeros(shape, bool)
        for a in np.radians(angles):
            along, across = u * np.cos(a) + v * np.sin(a), -u * np.sin(a) + v * np.cos(a)
            near |= (along > 0) & (np.abs(across) <= width)
        return near & (radius >= r0) & (radius <= r1)
    if kind == 'minus': return draw(shape, args[0]) & ~np.any([draw(shape, s) for s in args[1]], axis=0)
    if kind in ('ellipse', 'ring'):
        ys, xs = np.mgrid[0:shape[0], 0:shape[1]]
        (cx, cy), (rx, ry) = args[0], args[1]
        inside = ((xs - cx) / rx) ** 2 + ((ys - cy) / ry) ** 2 <= 1
        if kind == 'ring': inside &= ((xs - cx) / args[2][0]) ** 2 + ((ys - cy) / args[2][1]) ** 2 > 1
        return inside
    mask = Image.new('L', (shape[1], shape[0]), 0)
    pen = ImageDraw.Draw(mask)
    if kind == 'polygon': pen.polygon(args[0], fill=255)
    elif kind == 'stroke': pen.line(args[0], fill=255, width=args[1] * 2, joint='curve')
    elif kind == 'disc':
        (x, y), r = args
        pen.ellipse((x - r, y - r, x + r, y + r), fill=255)
    elif kind == 'boxes':
        for x, y, r in args[0]: pen.rectangle((x - r, y - r, x + r, y + r), fill=255)
    return np.array(mask) > 127


def along(shape, points, region):
    """Normalized arc length of the nearest point of a polyline, for every pixel in region."""
    points = np.array(points, np.float32)
    lengths = np.r_[0, np.cumsum(np.linalg.norm(np.diff(points, axis=0), axis=1))]
    ys, xs = np.nonzero(region)
    p = np.stack([xs, ys], 1).astype(np.float32)
    best = np.full(len(p), np.inf)
    param = np.zeros(len(p))
    for i in range(len(points) - 1):
        a, b = points[i], points[i + 1]
        ab = b - a
        t = np.clip(((p - a) @ ab) / (ab @ ab), 0, 1)
        d = np.linalg.norm(p - (a + t[:, None] * ab), axis=1)
        closer = d < best
        best[closer] = d[closer]
        param[closer] = (lengths[i] + t[closer] * np.linalg.norm(ab)) / lengths[-1]
    out = np.zeros(shape, np.float32)
    out[ys, xs] = param
    return out


def extend(values, support, reach):
    """Carries field values from where they are defined into nearby empty pixels."""
    distance, (iy, ix) = nd.distance_transform_edt(~support, return_indices=True)
    return np.where(distance <= reach, values[iy, ix], 0)


def brass(rgb, alpha):
    """Warm metal and its ink outline: gold, bronze and brass paint, grown by a few pixels."""
    luma = rgb @ np.array([0.3, 0.59, 0.11], np.float32)
    warm = (rgb[..., 0] - rgb[..., 2] > 40) & (luma > 60) & (alpha > 0.5)
    return nd.binary_dilation(nd.binary_opening(warm, iterations=1), iterations=3)


def masks(scene, shape, rgb, alpha):
    """Claims each actor's pixels in priority order; above the sky line, halos go to the nearest actor.
    An actor given as {'shape': spec, 'paint': 'brass'} keeps only the metal inside its shape."""
    claimed = np.zeros(shape, bool)
    actors = {}
    metal = None
    for name, spec in scene['actors'].items():
        if isinstance(spec, dict) and 'complete' in spec:
            continue  # painted from another layer below; claims nothing
        mask = draw(shape, spec['shape'] if isinstance(spec, dict) else spec)
        if isinstance(spec, dict) and spec.get('paint') == 'brass':
            metal = brass(rgb, alpha) if metal is None else metal
            # only the metal, within `metal` if given (elsewhere the part is seen against empty sky)
            mask &= metal | (~draw(shape, spec['metal']) if 'metal' in spec else False)
        actors[name] = mask & ~claimed
        claimed |= actors[name]
    if 'sky' in scene:
        ys, xs = np.mgrid[0:shape[0], 0:shape[1]]
        sky = np.array(scene['sky'], np.float32)
        above = ys < np.interp(xs[0], sky[:, 0], sky[:, 1])[None, :]
        seeds = np.zeros(shape, np.int32)
        for index, mask in enumerate(actors.values(), 1): seeds[mask] = index
        _, (iy, ix) = nd.distance_transform_edt(seeds == 0, return_indices=True)
        nearest = seeds[iy, ix]
        for index, name in enumerate(actors, 1): actors[name] |= above & (nearest == index) & (seeds == 0)
    ground = ~np.any(list(actors.values()), axis=0) if actors else np.ones(shape, bool)
    return {'ground': ground, **actors}


def completed(spec, source, shape):
    """Completes a wheel. One fully painted spoke, turned in the wheel's own plane, supplies the
    spokes the painting hides behind other parts; painted spoke pixels are never covered."""
    (cx, cy), (rx, ry), tilt = spec['wheel']
    c, s_ = np.cos(np.radians(tilt)), np.sin(np.radians(tilt))
    to_plane = np.array([[c, s_], [-s_, c]]) / np.array([[rx], [ry]])  # image offset → unit circle
    to_image = np.linalg.inv(to_plane)
    rgb, alpha = source
    template = alpha * draw(shape, ('spokes', (cx, cy), (rx, ry), tilt, [spec['template']], spec['half'], *spec['radii']))
    ys, xs = np.mgrid[0:shape[0], 0:shape[1]].astype(np.float32)
    offset = np.stack([xs - cx, ys - cy])
    color, opacity = np.zeros((*shape, 3), np.float32), np.zeros(shape, np.float32)
    for angle in spec['angles']:
        turn = np.radians(spec['template'] - angle)
        rotation = np.array([[np.cos(turn), -np.sin(turn)], [np.sin(turn), np.cos(turn)]])
        m = to_image @ rotation @ to_plane
        sx, sy = m @ offset.reshape(2, -1)
        coords = [sy.reshape(shape) + cy, sx.reshape(shape) + cx]
        a = nd.map_coordinates(template, coords, order=1, cval=0)
        premultiplied = np.dstack([nd.map_coordinates(rgb[..., i] * template, coords, order=1, cval=0) for i in range(3)])
        color = color * (1 - a[..., None]) + premultiplied
        opacity = opacity * (1 - a) + a
    opacity *= alpha < 0.05  # where the painting already shows a spoke, it stays
    return color / np.maximum(opacity, 1e-4)[..., None], opacity


def plane(wheel, shape):
    """Image coordinates and their unit-circle coordinates in a wheel's plane."""
    (cx, cy), (rx, ry), tilt = wheel
    c, s_ = np.cos(np.radians(tilt)), np.sin(np.radians(tilt))
    ys, xs = np.mgrid[0:shape[0], 0:shape[1]].astype(np.float32)
    u, v = (c * (xs - cx) + s_ * (ys - cy)) / rx, (-s_ * (xs - cx) + c * (ys - cy)) / ry
    def image(u, v):
        dx, dy = u * rx, v * ry
        return cx + c * dx - s_ * dy, cy + s_ * dx + c * dy
    return u, v, image


def ring(spec, rgb, alpha, hole):
    """Mends a wheel's rim where spokes met it: for each joint, the rim a fraction of a turn away
    (between spokes) is turned into place. Returns the mended zone and its paint."""
    u, v, image = plane(spec['wheel'], alpha.shape)
    zone = np.zeros(alpha.shape, bool)
    color, opacity = rgb.copy(), alpha.copy()
    for angle, turn in spec['joints']:
        joint = hole & draw(alpha.shape, ('spokes', *spec['wheel'], [angle], 0.2, *spec['radii']))
        t = np.radians(turn)
        x, y = image(u * np.cos(t) - v * np.sin(t), u * np.sin(t) + v * np.cos(t))
        sample = lambda channel: nd.map_coordinates(channel, [y, x], order=1, mode='nearest')
        a = sample(alpha)
        premultiplied = np.dstack([sample(rgb[..., i] * alpha) for i in range(3)])
        color = np.where(joint[..., None], premultiplied / np.maximum(a, 1e-4)[..., None], color)
        opacity = np.where(joint, a, opacity)
        zone |= joint
    return zone, color, opacity


def eye(rgba, box):
    """The eye of a bird facing right: the dark spot ringed by white head feathers."""
    x0, y0, x1, y1 = box
    a = rgba[y0:y1, x0:x1].astype(np.float32)
    luma = a[..., :3] @ np.array([0.3, 0.59, 0.11], np.float32)
    head = np.zeros(luma.shape, bool)
    head[:, int(luma.shape[1] * 0.6):] = True
    dark = (luma < 60) & (a[..., 3] > 200) & head
    labels, count = nd.label(dark)
    def ring(i):
        blob = labels == i + 1
        around = nd.binary_dilation(blob, iterations=3) & ~blob
        return (luma[around] * (a[..., 3][around] > 200)).mean() if blob.sum() >= 3 else 0
    cy, cx = nd.center_of_mass(dark, labels, max(range(count), key=ring) + 1)
    return x0 + cx, y0 + cy


def resample(rgba, source_eye, factor, box, size, eye_at):
    """Draws `rgba` (premultiplied while filtering) into `size` pixels covering `box` of the
    painting, scaled by `factor`, with `source_eye` landing on the painting point `eye_at`."""
    x0, y0, x1, y1 = box
    sx, sy = (x1 - x0) / size[0] / factor, (y1 - y0) / size[1] / factor
    ox = source_eye[0] + (x0 - eye_at[0]) / factor
    oy = source_eye[1] + (y0 - eye_at[1]) / factor
    alpha = rgba[..., 3:4] / 255
    premultiplied = np.dstack([rgba[..., :3] * alpha, rgba[..., 3:4]]).astype(np.float32)
    out = [np.array(Image.fromarray(premultiplied[..., i]).transform(size, Image.AFFINE, (sx, 0, ox, 0, sy, oy), Image.BICUBIC))
           for i in range(4)]
    a = np.clip(out[3], 0, 255)
    color = np.dstack(out[:3]) / np.maximum(a / 255, 1e-3)[..., None]
    return np.dstack([color, a]).clip(0, 255).astype(np.uint8)


def sprite(spec, painted, crop, scale):
    """A strip of frames for a bird: frame 0 is the painted bird, the rest come from a sheet of
    the same bird in flight, scaled to it and aligned by the eye."""
    sheet = np.array(Image.open(ROOT / spec['sheet']).convert('RGBA'))
    labels, _ = nd.label(nd.binary_dilation(sheet[..., 3] > 30, iterations=6))
    birds = sorted([(o[1].start, index + 1, o) for index, o in enumerate(nd.find_objects(labels)) if o[0].stop - o[0].start > 60])
    frames = []
    for _, label, o in birds:
        alone = sheet.copy()
        alone[..., 3] = np.where(labels == label, alone[..., 3], 0)  # only this bird
        box = (o[1].start, o[0].start, o[1].stop, o[0].stop)
        frames.append((alone, eye(alone, box), box))
    rgb, alpha = painted
    rgba = np.dstack([rgb, alpha * 255]).clip(0, 255)
    home = spec['eye']
    # the cell holds every frame around the eye, with a little room to spare
    reach = [(bx0 - ex, by0 - ey, bx1 - ex, by1 - ey) for _, (ex, ey), (bx0, by0, bx1, by1) in frames]
    f = spec['scale']
    left, top = min(r[0] for r in reach) * f - 3, min(r[1] for r in reach) * f - 3
    right, bottom = max(r[2] for r in reach) * f + 3, max(r[3] for r in reach) * f + 3
    ax0, ay0 = int(np.floor((home[0] + left - crop[0]) * scale)), int(np.floor((home[1] + top - crop[1]) * scale))
    ax1, ay1 = int(np.ceil((home[0] + right - crop[0]) * scale)), int(np.ceil((home[1] + bottom - crop[1]) * scale))
    size = (ax1 - ax0, ay1 - ay0)
    box = (crop[0] + ax0 / scale, crop[1] + ay0 / scale, crop[0] + ax1 / scale, crop[1] + ay1 / scale)
    cells = [resample(rgba, home, 1, box, size, home)]
    cells += [resample(image, frame_eye, f, box, size, home) for image, frame_eye, _ in frames]
    return np.hstack(cells), [ax0, ay0, *size], len(cells)


def strip(name, spec):
    """A sprite strip made only of a sheet's frames (a bird that exists only in motion), all
    aligned by the eye at the same place of every cell."""
    sheet = np.array(Image.open(ROOT / spec['sheet']).convert('RGBA'))
    labels, _ = nd.label(nd.binary_dilation(sheet[..., 3] > 30, iterations=6))
    birds = sorted([(o[1].start, index + 1, o) for index, o in enumerate(nd.find_objects(labels)) if o[0].stop - o[0].start > 60])
    frames = []
    for _, label, o in birds:
        alone = sheet.copy()
        alone[..., 3] = np.where(labels == label, alone[..., 3], 0)
        box = (o[1].start, o[0].start, o[1].stop, o[0].stop)
        frames.append((alone, eye(alone, box), box))
    reach = [(bx0 - ex, by0 - ey, bx1 - ex, by1 - ey) for _, (ex, ey), (bx0, by0, bx1, by1) in frames]
    left, top = min(r[0] for r in reach) - 4, min(r[1] for r in reach) - 4
    right, bottom = max(r[2] for r in reach) + 4, max(r[3] for r in reach) + 4
    f = spec['height'] / (bottom - top)
    size = (int(np.ceil((right - left) * f)), spec['height'])
    box = (left * f, top * f, left * f + size[0], top * f + size[1])
    cells = [resample(image, frame_eye, f, box, size, (0, 0)) for image, frame_eye, _ in frames]
    out = ROOT.parent / 'public' / 'art' / name
    out.mkdir(parents=True, exist_ok=True)
    Image.fromarray(np.hstack(cells), 'RGBA').save(out / 'gull.webp', 'WEBP', quality=90, method=6)
    # where the feet are in the sitting frame (the last), relative to the eye
    sitting, (ex, ey), _ = frames[-1]
    ys, xs = np.nonzero(sitting[..., 3] > 128)
    feet = (xs[ys >= ys.max() - 3].mean() - ex, ys.max() - ey)
    layout = {'size': list(size), 'layers': {'gull': [0, 0, *size]}, 'frames': {'gull': len(cells)},
              'eye': [round(-left * f, 2), round(-top * f, 2)], 'feet': [round(feet[0] * f, 2), round(feet[1] * f, 2)]}
    (out / 'layout.json').write_text(json.dumps(layout))
    print(json.dumps(layout))


def inpaint(rgb, alpha, hole):
    """Fills the paint behind a moving part by harmonic diffusion from its surroundings,
    coarse to fine, in premultiplied color so empty sky stays empty."""
    known = np.dstack([rgb * alpha[..., None], alpha]).astype(np.float32)
    def solve(values, missing, steps):
        if missing.shape[0] > 32:
            small = solve(values[::2, ::2], missing[::2, ::2], steps)
            guess = np.kron(small, np.ones((2, 2, 1), np.float32))[:values.shape[0], :values.shape[1]]
            guess = np.pad(guess, ((0, values.shape[0] - guess.shape[0]), (0, values.shape[1] - guess.shape[1]), (0, 0)), mode='edge')
            values = np.where(missing[..., None], guess, values)
        for _ in range(steps):
            blurred = nd.uniform_filter(values, size=(3, 3, 1))
            values = np.where(missing[..., None], blurred, values)
        return values
    filled = solve(np.where(hole[..., None], 0, known), hole, 40)
    a = filled[..., 3].clip(0, 1)
    color = np.where(a[..., None] > 1e-3, filled[..., :3] / np.maximum(a[..., None], 1e-3), rgb)
    return np.where(hole[..., None], color, rgb), np.where(hole, a, alpha)


def layer_fields(spec, rgb, alpha, mask, shape):
    """The field of one layer from its declarative spec (see art/scenes.py)."""
    ys, xs = np.mgrid[0:shape[0], 0:shape[1]].astype(np.float32)
    luma = rgb @ np.array([0.3, 0.59, 0.11], np.float32)
    chroma = rgb.max(-1) - rgb.min(-1)
    zero = np.zeros(shape, np.float32)
    motion = swash = glint = light = zero

    if 'sway' in spec:
        # Height above the ground line, with a dead zone that keeps rocks and posts still.
        s = spec['sway']
        if s['ground_line'] == 'crest':
            # the top of the solid paint, with narrow things on it (tufts) filtered out
            top = np.argmax(alpha > 0.5, axis=0).astype(np.float32)
            top = nd.median_filter(top, size=151, mode='nearest')
            line = np.stack([np.arange(shape[1], dtype=np.float32), top], 1)[::8]
        else: line = np.array(s['ground_line'], np.float32)
        height = np.interp(xs[0], line[:, 0], line[:, 1])[None, :] - ys
        motion = smoothstep(s['dead_zone'], s['blade'], height)
        motion[(luma > 180) & (chroma > 45)] = 0  # lit sand never moves
        for region in s.get('still', []): motion = motion * (1 - nd.gaussian_filter(draw(shape, region).astype(np.float32), 6))
        if 'only' in s: motion = motion * nd.gaussian_filter(np.any([draw(shape, r) for r in s['only']], axis=0).astype(np.float32), 4)
        motion = motion * (alpha > 0.02) * mask
        motion = nd.gaussian_filter(extend(motion, motion > 0, 18), 3)

    for kind in ('follow', 'along'):
        if kind in spec:
            near = nd.binary_dilation(mask, iterations=10)
            param = along(shape, spec[kind], near)
            # a string eases out of the ground with an unbroken tangent; a hanging part grows toward its tip
            motion = np.where(near, smoothstep(0, 1, 1 - param) if kind == 'follow' else param, 0)

    if 'swash' in spec:
        s = spec['swash']
        water = draw(shape, s['water'])
        swash = 1 - smoothstep(0, s['shore'], nd.distance_transform_edt(~water))
        swash = swash * smoothstep(4, 22, nd.distance_transform_edt(alpha > 0.5))  # the silhouette stays put
        swash = nd.gaussian_filter(swash, 2)
        if spec.get('glint'):
            warm = smoothstep(8, 40, rgb[..., 0] - rgb[..., 2])
            local = luma - nd.gaussian_filter(luma, 5)
            glint = smoothstep(6, 28, local) * smoothstep(175, 235, luma) * warm * water * alpha
            glint = nd.gaussian_filter(glint, 0.8)

    if 'wobble' in spec:
        # Open water: blue paint and the warm reflections in it, never the piles standing in it.
        region = draw(shape, spec['wobble'])
        water = np.maximum(smoothstep(0, 18, rgb[..., 2] - rgb[..., 0]), smoothstep(150, 210, luma) * smoothstep(15, 40, rgb[..., 0] - rgb[..., 2]))
        swash = nd.gaussian_filter(region * water * (alpha > 0.3), 1.5)
        if spec.get('glint'):
            warm = smoothstep(8, 40, rgb[..., 0] - rgb[..., 2])
            local = luma - nd.gaussian_filter(luma, 5)
            glint = smoothstep(6, 28, local) * smoothstep(150, 225, luma) * warm * region * alpha
            glint = nd.gaussian_filter(glint, 0.8)

    if 'metal' in spec:
        # Polished metal that catches a passing sheen of light.
        region = np.any([draw(shape, r) for r in spec['metal']], axis=0)
        # saturated warm paint only: brass and gold, not parchment, shells or sand
        saturated = smoothstep(50, 90, rgb[..., 0] - rgb[..., 2]) * smoothstep(25, 55, rgb[..., 1] - rgb[..., 2])
        light = saturated * smoothstep(60, 170, luma) * region * mask * alpha

    if 'lights' in spec:
        # Lamps: bright warm pixels inside the declared regions, with a soft halo.
        region = np.any([draw(shape, r) for r in spec['lights']], axis=0) & mask
        warm = smoothstep(10, 50, rgb[..., 0] - rgb[..., 2])
        light = smoothstep(150, 230, luma) * warm * region * alpha
        light = np.maximum(light, nd.gaussian_filter(light, 3) * 0.8)

    return np.stack([motion, swash, glint, light], -1)


def publish(name, rgb, alpha, size, crop):
    """Writes the poster: the whole painting, cleaned and framed."""
    poster = np.dstack([rgb, alpha * 255]).clip(0, 255).astype(np.uint8)
    Image.fromarray(poster).resize(tuple(size), Image.LANCZOS, box=crop).save(ROOT.parent / 'public' / 'art' / f'{name}.webp', 'WEBP', quality=84, method=6)


def main(name, day=False):
    scene = dict(SCENES[name])
    if 'strip' in scene: return strip(name, scene['strip'])
    if day:
        scene['source'] = scene['source'].replace('.png', '-day.png')
        name = f'{name}-day'
    rgb, alpha = load(scene)
    shape = alpha.shape
    scene.setdefault('crop', (0, 0, shape[1], shape[0]))
    scene.setdefault('actors', {})
    cx0, cy0, cx1, cy1 = scene['crop']
    scale = scene['width'] / (cx1 - cx0)
    size = [scene['width'], round((cy1 - cy0) * scale)]
    if scene.get('still'): return publish(name, rgb, alpha, size, scene['crop'])
    out = ROOT.parent / 'public' / 'art' / name
    out.mkdir(parents=True, exist_ok=True)

    layers = masks(scene, shape, rgb, alpha)
    # The ground keeps its paint under parts that never move, so no seam opens where they meet.
    for actor in scene.get('static', []): layers['ground'] = layers['ground'] | layers[actor]
    paint = {layer: (rgb, alpha * mask) for layer, mask in layers.items()}
    if scene.get('reveal') or scene.get('remove'):
        hole = np.any([layers[actor] for actor in scene.get('reveal', []) + scene.get('remove', [])], axis=0)
        # Metal next to the hole is not a source: the paint behind a spoke is not brass.
        ignore = hole | (brass(rgb, alpha) & nd.binary_dilation(hole, iterations=40))
        fill_rgb, fill_alpha = inpaint(rgb, alpha, ignore)
        fill_rgb, fill_alpha = np.where(hole[..., None], fill_rgb, rgb), np.where(hole, fill_alpha, alpha)
        if 'ring' in scene:
            zone, mended_rgb, mended_alpha = ring(scene['ring'], rgb, alpha, hole)
            fill_rgb, fill_alpha = np.where(zone[..., None], mended_rgb, fill_rgb), np.where(zone, mended_alpha, fill_alpha)
        layers['ground'] = layers['ground'] | hole
        paint['ground'] = (fill_rgb, fill_alpha * layers['ground'])
    for actor, spec in scene['actors'].items():
        if isinstance(spec, dict) and 'complete' in spec:
            paint[actor] = completed(spec['complete'], paint[spec['complete']['of']], shape)
            layers[actor] = paint[actor][1] > 0
    fields = {layer: layer_fields(spec, rgb, alpha, layers[layer], shape) for layer, spec in scene.get('fields', {}).items()}
    # A thin string fades with distance, the way it does against a night sky.
    for layer in scene.get('fade', []):
        color, opacity = paint[layer]
        paint[layer] = (color, opacity * smoothstep(0.02, 0.75, fields[layer][..., 0]))

    layout = {'size': size, 'layers': {}}
    sprites = {actor: spec['sprite'] for actor, spec in scene['actors'].items() if isinstance(spec, dict) and 'sprite' in spec}
    for layer, spec in sprites.items():
        frames, rect, count = sprite(spec, paint[layer], scene['crop'], scale)
        Image.fromarray(frames, 'RGBA').save(out / f'{layer}.webp', 'WEBP', quality=90, method=6)
        layout['layers'][layer] = rect
        layout.setdefault('frames', {})[layer] = count
    for layer, mask in layers.items():
        if layer in sprites: continue
        color, opacity = paint[layer]
        ys, xs = np.nonzero(opacity > 0.004)
        if not len(xs):  # nothing painted there in this version (stars by day): an empty pixel
            Image.new('RGBA', (1, 1)).save(out / f'{layer}.webp', 'WEBP', lossless=True)
            layout['layers'][layer] = [0, 0, 1, 1]
            if layer in fields: Image.new('RGBA', (1, 1), (0, 0, 0, 255)).save(out / f'{layer}-field.webp', 'WEBP', lossless=True)
            continue
        x0 = max(cx0, xs.min() - MARGIN); y0 = max(cy0, ys.min() - MARGIN)
        x1 = min(cx1, xs.max() + MARGIN + 1); y1 = min(cy1, ys.max() + MARGIN + 1)
        # snap to whole art pixels so layers stay registered with each other
        ax0, ay0 = int((x0 - cx0) * scale), int((y0 - cy0) * scale)
        ax1, ay1 = int(np.ceil((x1 - cx0) * scale)), int(np.ceil((y1 - cy0) * scale))
        box = (cx0 + ax0 / scale, cy0 + ay0 / scale, cx0 + ax1 / scale, cy0 + ay1 / scale)
        pixels = np.dstack([color, opacity * 255]).clip(0, 255).astype(np.uint8)
        image = Image.fromarray(pixels).resize((ax1 - ax0, ay1 - ay0), Image.LANCZOS, box=box)
        image.save(out / f'{layer}.webp', 'WEBP', quality=86, method=6)
        layout['layers'][layer] = [ax0, ay0, ax1 - ax0, ay1 - ay0]
        if layer in fields:
            data = (fields[layer] * 255).clip(0, 255)
            data[..., 3] = 255 - fields[layer][..., 3].clip(0, 1) * 230
            data = data.astype(np.uint8)
            half = (max(1, (ax1 - ax0) // 2), max(1, (ay1 - ay0) // 2))
            Image.fromarray(data, 'RGBA').resize(half, Image.BILINEAR, box=box).save(out / f'{layer}-field.webp', 'WEBP', lossless=True, exact=True)

    # The poster is the same cleaned painting, framed exactly like the layers. When parts were
    # removed or faded, it is composed from the layers themselves, so it matches the animation.
    if scene.get('remove') or scene.get('fade'):
        color, opacity = np.zeros_like(rgb), np.zeros_like(alpha)
        for layer in ['ground', *[a for a in layers if a != 'ground' and a not in scene.get('remove', [])]]:
            c, a = paint[layer]
            color = c * a[..., None] + color * (1 - a[..., None])
            opacity = a + opacity * (1 - a)
        rgb, alpha = color / np.maximum(opacity, 1e-4)[..., None], opacity
    publish(name, rgb, alpha, size, scene['crop'])
    (out / 'layout.json').write_text(json.dumps(layout))
    print(json.dumps({'scale': round(scale, 5), 'crop': scene['crop'], **layout}))


if __name__ == '__main__':
    main(sys.argv[1], day=sys.argv[2:3] == ['day'])
