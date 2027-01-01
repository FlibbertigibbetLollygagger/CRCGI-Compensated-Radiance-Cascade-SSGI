"""Pictures and numbers from the scene harness's .npy files (needs numpy and Pillow; test tooling only).

    python tests/scene/compare.py sheet OUT.png FILE.npy[:gain][@label] ...      a contact sheet, two or more per row
    python tests/scene/compare.py stats DIR ...                                  error against the path-traced picture, per scene
    python tests/scene/compare.py diff DIR_A DIR_B                               largest and mean difference of every shared file
"""
import sys
from pathlib import Path

import numpy as np


def picture(a, gain):
    a = np.nan_to_num(np.asarray(a, np.float32) * gain)
    if a.shape[2] == 1:
        a = a.repeat(3, 2)
    elif a.shape[2] == 2:
        a = np.concatenate([a, np.zeros_like(a[..., :1])], 2)
    return (a[..., :3].clip(0, 1) * 255 + 0.5).astype(np.uint8)


def sheet(out, specs, width=960, columns=2):
    from PIL import Image, ImageDraw
    cells = []
    for spec in specs:
        spec, _, label = spec.partition('@')
        path, gain = spec, 1.0
        if '.npy:' in spec:
            path, gain = spec.rsplit(':', 1)
        im = Image.fromarray(picture(np.load(path), float(gain)))
        im = im.resize((width, round(im.height * width / im.width)), Image.BOX if im.width > width else Image.NEAREST)
        ImageDraw.Draw(im).text((6, 4), label or Path(path).parent.name + '/' + Path(path).stem, fill=(255, 255, 0), stroke_width=1, stroke_fill=(0, 0, 0))
        cells.append(im)
    h = max(c.height for c in cells)
    page = Image.new('RGB', (width * columns, h * ((len(cells) + columns - 1) // columns)))
    for i, c in enumerate(cells):
        page.paste(c, (i % columns * width, i // columns * h))
    page.save(out)


def linear(a):
    return np.where(a <= 0.04045, a / 12.92, ((a + 0.055) / 1.055) ** 2.4)


def luma(a):
    return a[..., :3] @ np.array([0.2126, 0.7152, 0.0722], np.float32)


def stats(directory):
    d = Path(directory)
    for ref in sorted(d.glob('s*_ref.npy')):
        s = ref.name[:-8]
        r, i, z = np.load(ref), np.load(d / (s + '_in.npy')), np.load(d / (s + '_depth.npy'))[..., 0]
        files = sorted(d.glob(s + '_out*.npy'))
        o = np.load(files[-1])
        m = z > 0
        want, got = (luma(linear(r)) - luma(linear(i)))[m], (luma(linear(o)) - luma(linear(i)))[m]
        line = '%s %s  added light: got %.4f, path traced %.4f, correlation %.3f, rmse display %.4f (input %.4f)' % (
            d.name, s, got.mean(), want.mean(), np.corrcoef(got, want)[0, 1],
            np.sqrt(((o - r)[m][:, :3] ** 2).mean()), np.sqrt(((i - r)[m][:, :3] ** 2).mean()))
        if len(files) > 1:
            f = [luma(np.load(x)) for x in files]
            line += ', frame to frame %.5f' % np.mean([np.abs(a - b)[m].mean() for a, b in zip(f, f[1:])])
        print(line)


def diff(a, b):
    for p in sorted(Path(a).glob('*.npy')):
        q = Path(b) / p.name
        if q.exists():
            x, y = np.load(p), np.load(q)
            if x.shape != y.shape:
                print(p.name, 'shapes', x.shape, y.shape)
                continue
            e = np.abs(x - y)
            print('%-24s max %.6f mean %.7f changed %.3f%%' % (p.name, np.nanmax(e), np.nanmean(e), 100 * (e > 0).any(2).mean()))


if __name__ == '__main__':
    if sys.argv[1] == 'sheet':
        sheet(sys.argv[2], sys.argv[3:])
    elif sys.argv[1] == 'stats':
        for x in sys.argv[2:]:
            stats(x)
    else:
        diff(*sys.argv[2:])
