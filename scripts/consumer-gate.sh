#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
cd "$(dirname "$BASH_SOURCE")/.."
ROOT="$PWD"
mkdir -p build/evidence
exec 9>build/evidence/.email-consumer.lock
flock -n 9
E="$(mktemp -d "$ROOT/build/evidence/.email-01c.XXXXXX")"
WORK="$(mktemp -d "$ROOT/build/.consumer.XXXXXX")"
ARCHIVE="$ROOT/build/evidence/EMAIL-01C.tar.xz"
rm -f -- "$ARCHIVE"
publish() {
  local rc=$1 temp
  trap - EXIT
  printf 'EXIT=%s\n' "$rc" > "$E/status.log"
  if (( rc != 0 )); then printf '===== EMAIL-01C FAIL (exit=%s) =====\n' "$rc" >> "$E/gate.log"; echo "EMAIL-01C FAIL (exit=$rc)" >&2; fi
  rm -rf -- "$WORK"
  if find "$E" -mindepth 1 ! -type d ! -type f -print -quit | grep -q .; then exit 1; fi
  if find "$E" -type f ! -name '*.log' -print -quit | grep -q .; then exit 1; fi
  temp="$(mktemp "$ROOT/build/evidence/.archive.XXXXXX")"
  tar -cJf "$temp" -C "$E" . && mv -f "$temp" "$ARCHIVE" || exit 1
  rm -rf -- "$E"
  echo "===== EVIDENCE: $ARCHIVE ====="
  sha256sum "$ARCHIVE"
  exit "$rc"
}
trap 'publish "$?"' EXIT
run() (
  set -Eeuo pipefail
  git rev-parse HEAD
  [[ -z "$(git status --porcelain)" ]]
  echo "===== EMAIL-01C INDEPENDENT CONSUMER ====="
  bash examples/consumer/create-project.sh "$WORK/consumer"
  bash "$WORK/consumer/scripts/gate.sh" "$E"
  echo "===== EMAIL-01C PASS ====="
)
mode="${HB_GATE_COLOR:-auto}"
case "$mode" in auto|always|never) ;; *) exit 2;; esac
if [[ -z "${NO_COLOR+x}" && ( "$mode" == always || ( "$mode" == auto && -t 1 && "${TERM:-dumb}" != dumb ) ) ]]; then
  run 2>&1 | tee "$E/gate.log" | awk -f scripts/color-console.awk
else
  run 2>&1 | tee "$E/gate.log"
fi
