#!/usr/bin/env python3
"""Check public source boundary and native runner evidence."""
from pathlib import Path
import re
import sys
import subprocess

root = Path(__file__).resolve().parents[1]
if len(sys.argv) == 3 and sys.argv[1] == '--native-log':
    log = Path(sys.argv[2]).read_text()
    m = re.search(r'Total assertions failed for all test suit[e]?s:\s*0\s*/\s*([\d,]+)', log, re.I)
    if not m or int(m.group(1).replace(',', '')) < 1 or 'All tests passed successfully' not in log:
        raise SystemExit('FAIL: missing successful native assertion summary')
    print('NATIVE_RESULT assertions=' + m.group(1) + ' failed=0')
    sys.exit(0)
if len(sys.argv) != 1:
    raise SystemExit('Usage: preflight.py [--native-log LOG]')
expected = {'core', 'delivery', 'outbox', 'outbox.sqlite', 'identity', 'validation', 'worker', 'smtp', 'smtp.endpoint', 'smtp.diagnostics'}
units = set()
for p in sorted((root / 'src').glob('*.pas')):
    s = p.read_text()
    unit = re.search(r'(?im)^unit\s+([\w.]+);', s)
    if not unit or unit.group(1) + '.pas' != p.name:
        raise SystemExit('FAIL: invalid unit namespace: ' + p.name)
    units.add(unit.group(1).removeprefix('mormot.ext.email.'))
    if re.search(r'(?i)heartbeat|infrasentinel|hestix|coachdiary|/home/|PrepareMailTest|IMailQueueAdministration', s):
        raise SystemExit('FAIL: product or transport coupling: ' + p.name)
    if not p.name.startswith('mormot.ext.email.smtp') and re.search(r'(?i)mormot\.ext\.smtp\.', s):
        raise SystemExit('FAIL: transport dependency outside adapter: ' + p.name)
    if p.name != 'mormot.ext.email.outbox.sqlite.pas' and re.search(r'(?i)mormot\.(db|orm|rest|soa|net)\.', s):
        raise SystemExit('FAIL: forbidden core import: ' + p.name)
if units != expected:
    raise SystemExit('FAIL: unexpected source inventory')
for p in (root / 'scripts').glob('*.sh'):
    subprocess.run(['bash','-n',str(p)], check=True)
for p in list((root / 'scripts').glob('*.py')) + list((root / 'tests/integration').glob('*.py')):
    compile(p.read_text(), str(p), 'exec')
print('===== STATIC PREFLIGHT PASS =====')
