#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
cd "$(dirname "$BASH_SOURCE")/.."
ROOT="$PWD"
DEP="$ROOT/dependencies/mormot2-email-manager"
SMTP="$DEP/dependencies/mormot2-smtp-native"
PIN="$(cat email.pin)"
[[ "$(git -C "$DEP" rev-parse HEAD)" == "$PIN" ]]
[[ "$(git ls-tree HEAD dependencies/mormot2-email-manager | awk '{print $1" "$3}')" == "160000 $PIN" ]]
[[ "$(git -C "$SMTP" rev-parse HEAD)" == "$(cat "$DEP/scripts/smtp-native.pin")" ]]
[[ -z "$(git status --porcelain)" && -z "$(git -C "$DEP" status --porcelain)" && -z "$(git -C "$SMTP" status --porcelain)" ]]
source "$DEP/scripts/mormot-pin.env"
MORMOT="$(realpath -e "${MORMOT_DIR:?Set MORMOT_DIR}")"
FPC="$(command -v "${FPC_BIN:-fpc}")"
[[ "$(git -C "$MORMOT" rev-parse HEAD)" == "$MORMOT_SHA" ]]
[[ -z "$(git -C "$MORMOT" status --porcelain --untracked-files=no)" ]]
[[ "$("$FPC" -iV)" == 3.2.5 ]]
[[ $# == 1 ]]
E="$(realpath -e "$1")"
mkdir -p build/units build/fixture
src="$MORMOT/src"
cmd=("$FPC" -MDelphi -O1 -g -gl -gh -Tlinux -Px86_64 -Se10 -B -dNOSQLITE3STATIC -dEMAIL_SMTP_RUNTIME_FIXTURE)
for dir in "$src" "$src/core" "$src/net"; do cmd+=("-Fi$dir"); done
for dir in core crypt lib net app misc db orm rest soa; do cmd+=("-Fu$src/$dir"); done
cmd+=("-Fl$MORMOT/static/x86_64-linux" "-Fu$DEP/src" "-Fu$SMTP/src" "-FU$ROOT/build/units" "-FE$ROOT/build" "-o$ROOT/build/email-demo" "$ROOT/src/email-demo.lpr")
"${cmd[@]}" 2>&1 | tee "$E/consumer-build.log"
find build/units -name '*.ppu' -printf '%f\n' | sort > "$E/consumer-units.log"
mkdir -p build/oracle-units
oracle=("$FPC" -MDelphi -O1 -g -gl -gh -Tlinux -Px86_64 -Se10 -B -dNOSQLITE3STATIC)
for dir in "$src" "$src/core" "$src/net"; do oracle+=("-Fi$dir"); done
for dir in core crypt lib net app misc db orm rest soa; do oracle+=("-Fu$src/$dir"); done
oracle+=("-Fl$MORMOT/static/x86_64-linux" "-Fu$ROOT/scripts" "-FU$ROOT/build/oracle-units" "-FE$ROOT/build" "-o$ROOT/build/email-oracle-tests" "$ROOT/scripts/email-oracle-tests.lpr")
"${oracle[@]}" 2>&1 | tee "$E/consumer-oracle-build.log"
EMAIL_ORACLE_MODE=consumer EMAIL_ORACLE_ROOT="$ROOT" EMAIL_ORACLE_EVIDENCE="$E" \
  EMAIL_ORACLE_FIXTURE="$ROOT/build/fixture" EMAIL_ORACLE_BINARY="$ROOT/build/email-demo" \
  EMAIL_ORACLE_TEMPLATES="$ROOT/templates" HEAPTRC="log=$E/consumer-oracle-heap.log" \
  timeout 300 "$ROOT/build/email-oracle-tests" | tee "$E/consumer-oracle.log"
grep -Fxq 'ORACLE_RESULT assertions=37 failed=0 cases_failed=0' "$E/consumer-oracle.log"
grep -E '^[[:space:]]*0 unfreed memory blocks' "$E/consumer-oracle-heap.log"
echo "===== EMAIL INDEPENDENT CONSUMER PASS ====="

