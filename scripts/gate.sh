#!/usr/bin/env bash
# Standalone qualification. Synthetic fixtures only. Private evidence.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "$BASH_SOURCE")/.." && pwd)"
cd "$ROOT"
COLOR_MODE="${HB_GATE_COLOR:-auto}"
case "$COLOR_MODE" in auto|always|never) ;; *) echo "Invalid HB_GATE_COLOR"; exit 2;; esac
RENDER=0
if [[ -z "${NO_COLOR+x}" && ( "$COLOR_MODE" == always || ( "$COLOR_MODE" == auto && -t 1 && "${TERM:-dumb}" != dumb ) ) ]]; then RENDER=1; fi
mkdir -p build/evidence build/bin
exec 9>build/evidence/.email-gate.lock
flock -n 9 || { echo "Email gate already running"; exit 1; }
STAGE="$(mktemp -d "$ROOT/build/evidence/.email-01b.XXXXXX")"
FIXTURE="$(mktemp -d "$ROOT/build/.email-fixture.XXXXXX")"
ARCHIVE="$ROOT/build/evidence/EMAIL-01B.tar.xz"
rm -f -- "$ARCHIVE"
publish() {
  local rc=$1 temp
  trap - EXIT
  if (( rc != 0 )); then
    printf '===== EMAIL-01B FAIL (exit=%s) =====\n' "$rc" >> "$STAGE/gate.log"
    if (( RENDER )); then printf '\033[31m===== EMAIL-01B FAIL (exit=%s) =====\033[0m\n' "$rc" >&2
    else printf '===== EMAIL-01B FAIL (exit=%s) =====\n' "$rc" >&2; fi
  fi
  printf 'EXIT=%s\n' "$rc" > "$STAGE/status.log"
  rm -rf -- "$FIXTURE"
  if find "$STAGE" -mindepth 1 ! -type d ! -type f -print -quit | grep -q .; then echo "Unexpected evidence entry"; exit 1; fi
  if find "$STAGE" -type f ! -name '*.log' -print -quit | grep -q .; then echo "Unexpected evidence file"; exit 1; fi
  temp="$(mktemp "$ROOT/build/evidence/.email-archive.XXXXXX")"
  if tar -cJf "$temp" -C "$STAGE" . && mv -f -- "$temp" "$ARCHIVE"; then
    rm -rf -- "$STAGE"
    echo "===== EVIDENCE: $ARCHIVE ====="
    sha256sum "$ARCHIVE"
  else
    rm -f -- "$temp"; echo "Evidence publication failed; staging retained" >&2; rc=1
  fi
  exit "$rc"
}
trap 'publish "$?"' EXIT
run() (
  set -Eeuo pipefail
  echo "===== EMAIL-01B START ====="
  git rev-parse HEAD
  [[ -z "$(git status --porcelain)" ]]
  SMTP_DEP="$ROOT/dependencies/mormot2-smtp-native"
  SMTP_PIN="$(cat scripts/smtp-native.pin)"
  [[ "$(git -C "$SMTP_DEP" rev-parse --show-toplevel)" == "$SMTP_DEP" ]]
  [[ "$(git -C "$SMTP_DEP" rev-parse HEAD)" == "$SMTP_PIN" ]]
  [[ "$(git ls-tree HEAD dependencies/mormot2-smtp-native | awk '{print $1" "$3}')" == "160000 $SMTP_PIN" ]]
  [[ -z "$(git -C "$SMTP_DEP" status --porcelain)" ]]
  echo "SMTP Native=$SMTP_PIN"
  source scripts/mormot-pin.env
  MORMOT="$(realpath -e "${MORMOT_DIR:?Set MORMOT_DIR}")"
  FPC="$(command -v "${FPC_BIN:-fpc}")"
  [[ "$(uname -s)" == Linux && "$(uname -m)" == x86_64 ]]
  [[ "$("$FPC" -iV)" == 3.2.5 ]]
  [[ "$(git -C "$MORMOT" rev-parse HEAD)" == "$MORMOT_SHA" ]]
  [[ -z "$(git -C "$MORMOT" status --porcelain --untracked-files=no)" ]]
  [[ -z "$(git -C "$MORMOT" ls-files --others --exclude-standard -- src)" ]]
  echo "FPC=$("$FPC" -iV) mORMot2=$MORMOT_SHA"
  uname -srmo
  sha256sum "$FPC"
  echo "===== STATIC PREFLIGHT ====="
  bash scripts/preflight.sh
  export EMAIL_TEST_ROOT="$FIXTURE"
  src="$MORMOT/src"
  compile() {
    local name="$1" target="$2" mode="$3" out="$ROOT/build/bin/$1" dir
    rm -rf -- "$out"
    mkdir -p "$out/units"
    local cmd=("$FPC" -MDelphi -O1 -g -gl -gh -Tlinux -Px86_64 -Se10 -B)
    for dir in "$src" "$src/core" "$src/net"; do cmd+=("-Fi$dir"); done
    for dir in core crypt lib net app misc; do cmd+=("-Fu$src/$dir"); done
    if [[ "$mode" != core ]]; then
      cmd+=(-dNOSQLITE3STATIC "-Fu$SMTP_DEP/src" "-Fu$src/db" "-Fu$src/orm" "-Fu$src/rest" "-Fu$src/soa")
    fi
    if [[ "$mode" == native ]]; then cmd+=(-dEMAIL_NATIVE_TESTS); fi
    if [[ "$mode" == fixture ]]; then cmd+=(-dEMAIL_SMTP_RUNTIME_FIXTURE); fi
    cmd+=("-Fl$MORMOT/static/x86_64-linux" "-Fu$ROOT/src" "-Fu$ROOT/tests/native" "-Fu$ROOT/tests/integration" "-FU$out/units" "-FE$out" "-o$out/$name" "$ROOT/$target")
    "${cmd[@]}" 2>&1 | tee "$STAGE/$name-build.log"
    find "$out/units" -name '*.ppu' -printf '%f\n' | sort > "$STAGE/$name-units.log"
    sha256sum "$out/$name"
  }
  echo "===== BUILD CORE ONLY ====="
  compile email-core-probe tests/native/email-core-probe.lpr core
  CORE="$ROOT/build/bin/email-core-probe/email-core-probe"
  for unit in core validation identity delivery outbox; do
    grep -Fxiq "mormot.ext.email.$unit.ppu" "$STAGE/email-core-probe-units.log"
  done
  if grep -Ei '^(mormot\.(db\.|orm\.|net\.|rest\.|soa\.|core\.(mvc|test))|mormot\.ext\.(smtp\.|email\.(outbox\.sqlite|worker|smtp)))' "$STAGE/email-core-probe-units.log"; then
    echo "Forbidden core dependency" >&2; exit 1
  fi
  (cd "$FIXTURE"; HEAPTRC="log=$STAGE/core-heap.log" "$CORE") | tee "$STAGE/core.log"
  grep -Fxq CORE_SMOKE_OK "$STAGE/core.log"
  grep -E '^[[:space:]]*0 unfreed memory blocks' "$STAGE/core-heap.log"
  echo "===== CORE ISOLATION PASS ====="
  echo "===== NATIVE SQLITE AND PORT TESTS ====="
  compile email-tests tests/native/email-tests.lpr native
  TEST="$ROOT/build/bin/email-tests/email-tests"
  VERSION="$(HEAPTRC="log=$STAGE/version-heap.log" "$TEST" --sqlite-version)"
  SOURCE_ID="$(HEAPTRC="log=$STAGE/source-heap.log" "$TEST" --sqlite-source-id)"
  echo "SQLITE_VERSION=$VERSION"
  echo "SQLITE_SOURCE_ID=$SOURCE_ID"
  [[ "$VERSION" == 3.54.1 ]]
  [[ "$SOURCE_ID" == '2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1' ]]
  (cd "$FIXTURE"; HEAPTRC="log=$STAGE/native-heap.log" timeout 120 "$TEST") | tee "$STAGE/native.log"
  bash scripts/preflight.sh --native-log "$STAGE/native.log"
  for f in "$STAGE"/{native,version,source}-heap.log; do
    grep -E '^[[:space:]]*0 unfreed memory blocks' "$f"
  done
  echo "===== BUILD LOOPBACK RUNTIME FIXTURE ====="
  compile email-runtime-fixture tests/integration/email-runtime-fixture.lpr fixture
  echo "===== NATIVE CONSOLE AND WORKER STRESS ====="
  compile email-oracle-tests tests/integration/email-oracle-tests.lpr fixture
  ORACLE="$ROOT/build/bin/email-oracle-tests/email-oracle-tests"
  EMAIL_ORACLE_ROOT="$ROOT" EMAIL_ORACLE_EVIDENCE="$STAGE" \
    EMAIL_ORACLE_FIXTURE="$FIXTURE" \
    EMAIL_ORACLE_BINARY="$ROOT/build/bin/email-runtime-fixture/email-runtime-fixture" \
    HEAPTRC="log=$STAGE/oracle-heap.log" timeout 660 "$ORACLE" | tee "$STAGE/native-oracle.log"
  grep -Fxq 'ORACLE_RESULT assertions=87 failed=0 cases_failed=0' "$STAGE/native-oracle.log"
  grep -E '^[[:space:]]*0 unfreed memory blocks' "$STAGE/oracle-heap.log"
  echo "===== TLS AND SIGKILL RECOVERY (LEGACY ORACLE) ====="
  python3 tests/integration/runtime-oracle.py "$ROOT/build/bin/email-runtime-fixture/email-runtime-fixture" "$STAGE" "$FIXTURE" --wire-only | tee "$STAGE/runtime-oracle.log"
  echo "===== EMAIL-01B PASS ====="
)
# No conditional invocation of run; preserve errexit inside the pipeline.
if (( RENDER )); then
  run 2>&1 | tee "$STAGE/gate.log" | awk -f scripts/color-console.awk
else
  run 2>&1 | tee "$STAGE/gate.log"
fi
