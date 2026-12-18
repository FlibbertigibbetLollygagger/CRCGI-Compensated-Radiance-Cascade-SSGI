"""One ordered ReShade technique, one shared uniform set and six source modules."""
from pathlib import Path


def emit_pixel(directory, entry, source):
    def split_at(text, marker):
        if text.count(marker) != 1:
            raise ValueError('Expected exactly one pixel module boundary: ' + marker)
        i = text.index(marker)
        return text[:i], text[i:]

    # Move whole function groups only. Helpers precede their first caller.
    common, rest = split_at(source, '// Pass: probe tables (one per cascade level')
    tables, rest = split_at(rest, '// Pass: once-per-frame sky tint')
    sky, rest = split_at(rest, '// Pass: off-screen canvas, a radiance cache')
    canvas_a, rest = split_at(rest, '// Camera cut and camera speed, from a 3 x 3')
    cut, rest = split_at(rest, '// Trust lost per frame to camera speed')
    canvas_b, rest = split_at(rest, 'bool FlowNeeded()')
    motion, rest = split_at(rest, '// Min / max depth pyramid of the geometry')
    pyramid, rest = split_at(rest, '// Pass: geometry and hit light at cascade resolution')
    prep, rest = split_at(rest, '// Per-cascade temporal accumulation of the far cascades')
    cascades, rest = split_at(rest, '// Screen statistics, from a 16 x 9 grid')
    statistics, rest = split_at(rest, '// Per cascade-0 probe:')
    gather, rest = split_at(rest, '// Pass: full-resolution geometry. The upsample')
    geometry, rest = split_at(rest, '// Upsample to full resolution:')
    upsample, rest = split_at(rest, '// One mask per slice.')
    ao, final = split_at(rest, '// The filtered contact transmittance')

    # The 9x9 camera fit runs on six pixels. Keep these nested loops compact
    # instead of forcing the FX back end to expand every matrix operation.
    search, solve = split_at(motion, 'void CamSolve(')
    motion = search + solve.replace('[unroll]', '[loop]')
    modules = [
        ('Setup', common),
        ('SkyMotion', sky + cut + motion),
        ('Geometry', geometry + prep + pyramid + canvas_a + canvas_b + statistics),
        ('Radiance', tables + cascades + gather),
        ('Occlusion', ao),
        ('Resolve', upsample + final),
    ]
    root = Path(directory)
    root.mkdir(exist_ok=True)
    names = []
    for index, (name, body) in enumerate(modules, 1):
        file = 'CRCGI_v4_0_%02d_%s.fxh' % (index, name)
        names.append(file)
        with (root / file).open('w', encoding='utf-8', newline='\n') as out:
            out.write(body.strip() + '\n')
    with (root / entry).open('w', encoding='utf-8', newline='\n') as out:
        out.write('// CRCGI v4.0 pixel effect. Keep all six modules beside this file.\n')
        out.writelines('#include "%s"\n' % name for name in names)
