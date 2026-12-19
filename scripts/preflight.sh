#!/usr/bin/env bash
# Keep static source boundary checks independent of application code.
set -Eeuo pipefail
export LC_ALL=C
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
if [[ $# == 2 && $1 == --native-log ]]; then
  summary="$(sed -nE 's/^[[:space:]]*Total assertions failed for all test suite?s:[[:space:]]*0[[:space:]]*\/[[:space:]]*([0-9,]+)[[:space:]]*!?[[:space:]]*$/\1/ip' "$2")"
  [[ "$summary" =~ ^[0-9,]+$ ]] || fail 'missing or duplicated native assertion summary'
  digits="${summary//,/}"
  [[ "$digits" =~ [1-9] ]] || fail 'zero native assertions'
  grep -Fq 'All tests passed successfully' "$2" || fail 'missing native success marker'
  printf 'NATIVE_RESULT assertions=%s failed=0\n' "$summary"
  exit 0
fi
[[ $# == 0 ]] || fail 'usage: preflight.sh [--native-log LOG]'
expected=(core delivery identity outbox outbox.sqlite smtp smtp.diagnostics smtp.endpoint validation worker)
shopt -s nullglob
files=(src/*.pas)
[[ ${#files[@]} == ${#expected[@]} ]] || fail 'unexpected source inventory'
for unit in "${expected[@]}"; do
  p="src/mormot.ext.email.$unit.pas"
  [[ -f "$p" ]] || fail "missing unit: $p"
  declaration="$(sed -nE 's/^unit[[:space:]]+([[:alnum:]_.]+);.*/\1/ip' "$p")"
  [[ "$declaration.pas" == "${p##*/}" ]] || fail "invalid unit namespace: $p"
  if grep -Eiq 'heartbeat|infrasentinel|hestix|coachdiary|/home/|PrepareMailTest|IMailQueueAdministration' "$p"; then
    fail "product or transport coupling: $p"
  fi
  if [[ $unit != smtp* ]] && grep -Eiq 'mormot\.ext\.smtp\.' "$p"; then
    fail "transport dependency outside adapter: $p"
  fi
  if [[ $unit != outbox.sqlite ]] && grep -Eiq 'mormot\.(db|orm|rest|soa|net)\.' "$p"; then
    fail "forbidden core import: $p"
  fi
done
for p in scripts/*.sh examples/consumer/*.sh examples/consumer/template/scripts/*.sh; do
  bash -n "$p"
done
printf '===== STATIC PREFLIGHT PASS =====\n'
