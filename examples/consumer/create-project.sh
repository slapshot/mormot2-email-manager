#!/usr/bin/env bash
set -Eeuo pipefail
HERE="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
PIN=7e5639b3b9f46742efcd61d48970192d6690c170
[[ $# == 1 && ! -e "$1" && ! -L "$1" ]]
mkdir -p "$1"
DEST="$(realpath -e "$1")"
cp -a "$HERE/template/." "$DEST/"
# Copy the independent native QA harness from this checkout, not from the
# older pinned component under test. The generated consumer owns these tests.
for file in email-oracle-tests.lpr email.tests.oracle.pas email.oracle.peer.pas; do
  cp -- "$HERE/../../tests/integration/$file" "$DEST/scripts/$file"
done
git -C "$DEST" init -b main
git -C "$DEST" submodule add -- https://github.com/slapshot/mormot2-email-manager.git dependencies/mormot2-email-manager
DEP="$DEST/dependencies/mormot2-email-manager"
git -C "$DEP" checkout --detach "$PIN"
# submodule add stages the default branch. Record the qualified gitlink
# BEFORE recursive update, which otherwise restores the old staged commit.
git -C "$DEST" add -- dependencies/mormot2-email-manager
git -C "$DEST" submodule update --init --recursive
[[ "$(git -C "$DEP" rev-parse HEAD)" == "$PIN" ]] || { echo "FAIL: Email Manager checkout pin mismatch" >&2; exit 1; }
[[ "$(git -C "$DEST" ls-files --stage dependencies/mormot2-email-manager | awk '{print $1" "$2}')" == "160000 $PIN" ]] || { echo "FAIL: Email Manager staged gitlink mismatch" >&2; exit 1; }
SMTP="$DEP/dependencies/mormot2-smtp-native"
SMTP_PIN="$(cat "$DEP/scripts/smtp-native.pin")"
[[ "$(git -C "$SMTP" rev-parse --show-toplevel)" == "$SMTP" && "$(git -C "$SMTP" rev-parse HEAD)" == "$SMTP_PIN" ]] || { echo "FAIL: nested SMTP checkout pin mismatch" >&2; exit 1; }
[[ "$(git -C "$DEP" ls-tree HEAD dependencies/mormot2-smtp-native | awk '{print $1" "$3}')" == "160000 $SMTP_PIN" ]] || { echo "FAIL: nested SMTP gitlink mismatch" >&2; exit 1; }
echo "===== CONSUMER SUBMODULE PINS PASS ====="
printf '%s\n' "$PIN" > "$DEST/email.pin"
git -C "$DEST" add -- .gitignore .gitmodules email.pin src templates scripts README.md dependencies/mormot2-email-manager
GIT_AUTHOR_NAME='Email Consumer Fixture' GIT_AUTHOR_EMAIL='fixture@example.invalid' GIT_COMMITTER_NAME='Email Consumer Fixture' GIT_COMMITTER_EMAIL='fixture@example.invalid' git -C "$DEST" commit -m 'Independent Email Manager consumer'
[[ "$(git -C "$DEST" ls-tree HEAD dependencies/mormot2-email-manager | awk '{print $1" "$3}')" == "160000 $PIN" ]]
[[ -z "$(git -C "$DEST" status --porcelain)" ]]
git -C "$DEST" submodule status --recursive

