#!/usr/bin/env bash
set -euo pipefail
umask 077
mode="${1:-smoke}"
case "$mode" in smoke|load|recovery) ;; *) exit 64;; esac
root="$PWD"
work="$(mktemp -d /tmp/shiki-ops.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
profile=packaged
extra=("PGCONNECT_TIMEOUT=5")
revision="$(git rev-parse HEAD)"
if [[ ${OPERATIONS_DEVELOPMENT:-0} == 1 ]]; then
  profile=development
  extra+=("shikigami_core_datadir=$root/shikigami-core/data")
  binaries="$root/build/cli-bin"
else
  test -z "$(git status --porcelain)" || { echo 'Use a clean candidate for qualification' >&2; exit 1; }
  nix build --no-write-lock-file --out-link "$work/runtime" .#shikigami-runtime
  binaries="$work/runtime/bin"
fi
mkdir -p "$work"/{home,object,agents/proof,agents/skills,socket,web}
cp -R schema "$work/"
cp agents/proof/portable-note.dhall "$work/agents/proof/"
cp -R agents/skills/portable-note "$work/agents/skills/"
cp tests/operations/{*.hurl,run.sh,qualification/browser.html} "$work/web/"
hurlfmt --check "$work"/web/*.hurl
cabal exec -v0 -- ghc -v0 -threaded -Wall -XGHC2021 -XDerivingStrategies -XOverloadedStrings -XOverloadedRecordDot -XBlockArguments -XDuplicateRecordFields -XLambdaCase -ishikigami-server/test -itests/operations/qualification -outputdir "$work/object" tests/operations/qualification/Main.hs -o "$work/driver"
cd "$work"
env -i "${extra[@]}" PATH="$binaries:$PATH" HOME="$work/home" TMPDIR="$work" XDG_CONFIG_HOME="$work/home" XDG_STATE_HOME="$work/home" \
  SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR="$work/home" SHIKIGAMI_BEHAVIOR_PROVIDER=stub \
  LANG=en_US.UTF-8 CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}" \
  "$work/driver" "$mode" "$profile" "$revision" "$binaries"
