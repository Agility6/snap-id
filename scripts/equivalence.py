"""Run with python3 -I scripts/equivalence.py [--window] after building release.
No album argument. All writes are in a new private temporary directory.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
from tempfile import TemporaryDirectory

RDF = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#'
XMP = 'http://ns.adobe.com/xap/1.0/'
DM = 'http://ns.adobe.com/xmp/1.0/DynamicMedia/'


def packet(index, rating, pick, good):
    return (f'<rdf:RDF xmlns:rdf="{RDF}">\n <rdf:Description xmlns:xmp="{XMP}" '
            f'xmlns:xmpDM="{DM}" xmp:Label="蓝 {index}"  xmp:Rating="{rating}" '
            f'xmpDM:pick="{pick}" xmpDM:good="{good}"/>\n</rdf:RDF>\n').encode()


def nef(payload, orientation=1, dated=False):
    entries = [(0x112, 3, 1, orientation), (0x201, 4, 1, 128), (0x202, 4, 1, len(payload))]
    if dated:
        entries.append((0x132, 2, 20, 96))
    header = b'II' + struct.pack('<HIH', 42, 8, len(entries))
    header += b''.join(struct.pack('<HHII', *item) for item in entries)
    return header.ljust(96, b'\0') + b'2024:01:01 00:00:00\0'.ljust(32, b'\0') + payload


def equal(actual, expected):
    if actual != expected:
        raise ValueError(f'expected {expected!r}, got {actual!r}')


def must_differ(mutant, expected):
    try:
        equal(mutant, expected)
    except ValueError:
        return
    raise ValueError('mutation was not detected')


def snapshot(bench, folder):
    return json.loads(subprocess.check_output([bench, folder, '--snapshot'], timeout=30))


def check_snapshot(bench, root):
    for name in ['dir10', 'dir2']:
        (root / name).mkdir()
    (root / 'dir2/nested.NEF').write_bytes(b'')
    (root / '2.NEF').write_bytes(nef(b'12345', 6, True))
    (root / '10.nef').write_bytes(nef(b'1234', 8, True))
    (root / '1.NEF').write_bytes(b'II')
    (root / '3.NEF').write_bytes(b'')
    (root / '2.XMP').write_bytes(packet(2, 0, 1, 'True'))
    (root / '10.xmp').write_bytes(packet(10, 3, -1, 'False'))
    (root / '3.xmp').write_bytes(packet(3, 9, 1, 'True'))
    def photo(raw, xmp, state, orientation, date, rating, flag, jpeg):
        return dict(raw=raw, xmp=xmp, state=state, orientation=orientation, dateUTC=date,
                    rating=rating, explicitRating=rating, flag=flag, jpeg=jpeg)
    expected = dict(subfolders=['dir2', 'dir10'], ratingCount=2, issues=[['3.xmp', 'invalidRating']], photos=[
        photo('10.nef', '10.xmp', 'existing', 8, 1704067200, 3, 'reject', [[128, 132]]),
        photo('2.NEF', '2.XMP', 'existing', 6, 1704067200, 0, 'pick', [[128, 133]]),
        photo('1.NEF', '1.xmp', 'missing', 1, None, None, 'none', []),
        photo('3.NEF', '3.xmp', 'blocked', 1, None, None, 'none', [])])
    actual = snapshot(bench, root)
    equal(actual, expected)
    # Exercise the comparator against a wrong order even when no candidate is supplied.
    must_differ(dict(actual, photos=actual['photos'][::-1]), expected)
    print('snapshot OK')


def jpeg(root, i):
    # 24-bit BMP converted by macOS. Every image has a different red channel.
    pixels = bytes([20 + i * 23] * 3) * (1024 * 768)
    bmp = root / 'color.bmp'
    bmp.write_bytes(b'BM' + struct.pack('<III', len(pixels) + 54, 0, 54) +
                    struct.pack('<IIIHHIIIIII', 40, 1024, 768, 1, 24, 0, len(pixels), 0, 0, 0, 0) + pixels)
    out = root / 'color.jpg'
    subprocess.run(['/usr/bin/sips', '-s', 'format', 'jpeg', bmp, '--out', out],
                   stdout=subprocess.DEVNULL, check=True)
    return out.read_bytes()


def check_window(args, root):
    raw = {}
    for i in range(10):
        name = f'frame-{i}.NEF'
        raw[name] = nef(jpeg(root, i))
        (root / name).write_bytes(raw[name])
        if i % 2 == 0:
            (root / f'frame-{i}.xmp').write_bytes(packet(i, 1, 1, 'True'))
    print('raw_sha256', {k: hashlib.sha256(v).hexdigest() for k, v in raw.items()}, flush=True)
    env = dict(os.environ, SNAPID_FOLDER='/SNAPID-SYNTHETIC-ONLY', SNAPID_AUTOPLAY='save-fixture')
    try:
        result = subprocess.run([args.app.resolve()], env=env, cwd=root, stdout=subprocess.PIPE, text=True, timeout=25)
    except subprocess.TimeoutExpired as error:
        print(error.stdout, flush=True)
        raise
    print(result.stdout, flush=True)
    result.check_returncode()
    album = root / 'album'
    equal(sorted(p.name for p in album.iterdir()), sorted(list(raw) + [f'frame-{i}.xmp' for i in range(10)]))
    for name, data in raw.items():
        if (album / name).read_bytes() != data:
            raise ValueError(f'{name} changed')
    for i in range(0, 10, 2):
        actual = (album / f'frame-{i}.xmp').read_bytes()
        expected = packet(i, 4, -1, 'False')
        equal(actual, expected)
        must_differ(actual.replace(b'  ', b' \t', 1), expected)
    for reader in [args.bench] + args.reopen:
        scan = snapshot(reader, album)
        equal(scan['issues'], [])
        equal(scan['ratingCount'], 10)
        equal([(p['raw'], p['state'], p['rating'], p['flag']) for p in scan['photos']],
              [(name, 'existing', 4, 'reject') for name in raw])
    frames = re.findall(r'^frame=(\d+) red=(\d+)$', result.stdout, re.M)
    equal([int(i) for i, _ in frames], list(range(10)))
    # Frozen Swift layer samples after sips BMP conversion and ImageIO decoding.
    expected = [26, 57, 84, 108, 131, 153, 174, 194, 214, 233]
    red = [int(value) for _, value in frames]
    equal(red, expected)
    must_differ(red[1:] + red[:1], expected)
    events = re.findall(r'^edit=(\d+) key=(\S+) rating_ms=([\d.]+)$', result.stdout, re.M)
    equal([(int(i), key) for i, key, _ in events], [(i, k) for i in range(10) for k in '4X'])
    p90 = sorted(float(ms) for _, _, ms in events)[17]
    drain, = re.findall(r'^drain_ms=([\d.]+)$', result.stdout, re.M)
    first, = re.findall(r'^first_frame_ms=([\d.]+)$', result.stdout, re.M)
    print(f'W verified=10 edits=20 rating_p90_ms={p90:.3f} drain_ms={drain} first_frame_ms={first}')
    if p90 > 16:
        raise ValueError('rating p90 exceeds 16 ms')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bench', type=Path, default=Path('.build/release/snapid-bench'))
    parser.add_argument('--app', type=Path, default=Path('build/SnapID.app/Contents/MacOS/SnapID'))
    parser.add_argument('--reopen', type=Path, action='append', default=[], help='also check output with this baseline bench')
    parser.add_argument('--window', action='store_true')
    options = parser.parse_args()
    with TemporaryDirectory() as directory:
        check_snapshot(options.bench, Path(directory))
    if options.window:
        with TemporaryDirectory() as directory:
            check_window(options, Path(directory))
