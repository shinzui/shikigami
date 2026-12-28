#!/usr/bin/env bash
set -euo pipefail
umask 077
mode="${1:-smoke}"
case "$mode" in smoke|load|recovery) ;; *) exit 64;; esac
kit="$(cd "$(dirname "$0")" && pwd)"
binaries="${RUNTIME_BIN:?set RUNTIME_BIN to the absolute runtime bin directory}"
[[ $binaries == /* ]]
work="$(mktemp -d /tmp/shiki-ops.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
profile=packaged
extra=("PGCONNECT_TIMEOUT=5")
if [[ ${OPERATIONS_DEVELOPMENT:-0} == 1 ]]; then
  profile=development
  extra+=("shikigami_core_datadir=${shikigami_core_datadir:?}")
fi
if [[ $mode == recovery ]]; then
  extra+=("PRIOR_BIN=${PRIOR_BIN:?set PRIOR_BIN to the prior runtime bin directory}")
fi
cp -R "$kit/fixture/." "$work/"
if [[ $mode != smoke ]]; then cp "$kit/heartbeat.dhall" "$work/agents/proof/"; fi
mkdir "$work/home" "$work/socket"
# A desktop Chrome can stall before its first navigation on a
# headless Mac. Prefer the standalone test browser when installed.
chrome="${CHROME:-$(command -v chrome-headless-shell || true)}"
if [[ -z $chrome && $(uname -s) == Darwin ]]; then
  for binary in "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-arm64/chrome-headless-shell; do
    if [[ -x $binary ]]; then chrome="$binary"; fi
  done
fi
cd "$work"
env -i OPERATIONS_HARNESS="$(cat "$kit/harness")" "${extra[@]}" PATH="$binaries:$PATH" HOME="$work/home" TMPDIR="$work" XDG_CONFIG_HOME="$work/home" XDG_STATE_HOME="$work/home" \
  SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR="$work/home" SHIKIGAMI_BEHAVIOR_PROVIDER=stub \
  LANG=en_US.UTF-8 CHROME="${chrome:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}" \
  "$kit/driver" "$mode" "$profile" "$(cat "$kit/candidate")" "$binaries"
