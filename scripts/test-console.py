#!/usr/bin/env python3
"""Test real AWK renderer and pipefail while keeping the evidence plain."""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
stage = Path(sys.argv[1])
renderer = root / 'scripts/color-console.awk'
samples = [
    ('===== BUILD PASS =====', '32'),
    ('Total assertions failed for all test suits: 0 / 42', '94'),
    ('0 unfreed memory blocks', '94'),
    ('Total assertions failed for all test suits: 1 / 42', '31'),
    ('1 unfreed memory blocks', '31'),
    ('unit.pas(1,2) Error: invalid', '31'),
    ('unit.pas(1,2) Warning: example', '33'),
    ('===== BUILD =====', '36'),
    ('Compiling example.pas', '90'),
]
source = '\n'.join(s for s, _ in samples) + '\n'
p = subprocess.run(['awk','-f',str(renderer)], input=source, text=True, capture_output=True, check=True)
for actual, (s, color) in zip(p.stdout.splitlines(), samples, strict=True):
    assert actual == f'\x1b[{color}m{s}\x1b[0m', repr(actual)
log = stage / 'renderer-pipeline.log'
p = subprocess.run(['bash','-o','pipefail','-c',
    '(printf "%s\\n" "===== FIXTURE FAIL ====="; exit 7) | tee "$1" | awk -f "$2"',
    'renderer-test',str(log),str(renderer)], capture_output=True, text=True)
assert p.returncode == 7, p.returncode
assert log.read_text() == '===== FIXTURE FAIL =====\n'
assert '\x1b[31m' in p.stdout
# Evidence records only actual test result, not a synthetic FAIL marker.
log.write_text('Renderer preserves upstream exit 7 and plain tee output.\n')
print('===== CONSOLE RENDERER PASS =====')
