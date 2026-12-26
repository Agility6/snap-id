#!/usr/bin/env python3
"""Compare the same read-only 877-NEF album with two release binaries."""
import argparse
import re
import statistics
import subprocess
import sys
from pathlib import Path


def measure(exe, album):
    def run(*args):
        output = subprocess.check_output([exe, album, *args], text=True)
        print(output, end='', flush=True)
        return output

    def value(pattern, output):
        match = re.search(pattern, output, re.MULTILINE)
        if match is None:
            raise ValueError(f'missing benchmark field: {pattern}')
        return float(match[1])

    scan = run('--scan')
    jpeg = run()
    replay = run('--replay', 'right@30hz', '200')
    focus = run('--focus', '40')
    if 'photos=877 ' not in scan or 'files=877 ok=877 failed=0 ' not in jpeg:
        raise ValueError('incomplete 877-photo sample')
    if 'checked=40 ' not in focus or 'upgrades=0\n' in focus:
        raise ValueError('missing focus upgrades')
    metrics = {
        'scan_ms': value(r'scan_ms=([.\d]+)', scan),
        'extract_p50_ms': value(r'^locate\+read p50=([.\d]+)', jpeg),
        'hits': value(r'hits=(\d+)/200 ', replay),
        'focus_p90_ms': value(r'^full-resolution .*p90=([.\d]+)', focus),
    }
    identity = (scan.split(' scan_ms=')[0], jpeg.splitlines()[0],
                focus.split(' peak_cache_bytes=')[0], replay.split(' hits=')[0])
    return identity, metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ('baseline', 'candidate', 'album'):
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    if args.baseline.samefile(args.candidate):
        parser.error('baseline and candidate must be distinct binaries')
    runs = {'baseline': [], 'candidate': []}
    expected = None
    for trial in range(1, 6):
        for name in runs:
            print(f'\n{name} trial {trial}', flush=True)
            identity, metrics = measure(getattr(args, name).resolve(), args.album)
            if expected is not None and identity != expected:
                raise ValueError('different photos, dimensions, or upgrade counts')
            expected = identity
            runs[name].append(metrics)

    passed = True
    for key, limit in [('scan_ms', 300), ('extract_p50_ms', 2), ('hits', 190), ('focus_p90_ms', 60)]:
        medians = []
        for name, observations in runs.items():
            values = [row[key] for row in observations]
            median = statistics.median(values)
            print(f'{key} {name}: median {median}, range {min(values)} .. {max(values)}')
            medians.append(median)
        base, candidate = medians
        good = (min(medians) >= limit and base - candidate <= 4 if key == 'hits'
                else max(medians) <= limit and candidate <= base * 1.10)
        if not good:
            print(f'FAIL {key}', file=sys.stderr)
            passed = False
    return 0 if passed else 1


if __name__ == '__main__':
    sys.exit(main())
