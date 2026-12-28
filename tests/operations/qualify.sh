#!/usr/bin/env bash
set -euo pipefail
umask 077
mode="${1:-smoke}"
case "$mode" in smoke|load|recovery) ;; *) exit 64;; esac
work="$(mktemp -d /tmp/shiki-qualification.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
revision="$(git rev-parse --verify "${OPERATIONS_CANDIDATE:-HEAD}^{commit}")"
runtime() {
  nix build --no-write-lock-file --out-link "$work/$1" "git+file:$PWD?rev=$2#shikigami-runtime"
}
if [[ ${OPERATIONS_DEVELOPMENT:-0} == 1 ]]; then
  export shikigami_core_datadir="$PWD/shikigami-core/data"
  export RUNTIME_BIN="$PWD/build/cli-bin"
else
  test -z "$(git status --porcelain)" || { echo 'Use a clean checkout for qualification' >&2; exit 1; }
  git diff --exit-code --quiet "$revision" HEAD -- . ':!docs' ':!tests' ':!Justfile' \
    ':!api-baseline/goldens/cli/shikigami-machine-admin.txt' \
    ':!api-baseline/goldens/exports/kernel-ports.txt' \
    ':!api-baseline/goldens/exposed/shikigami-core.txt' || {
    echo 'Runtime or contract changed since the named candidate' >&2
    exit 1
  }
  runtime candidate "$revision"
  export RUNTIME_BIN="$work/candidate/bin"
fi
if [[ $mode == recovery ]]; then
  runtime prior b9f2e8f0d93eaa283a6ec86ddb6b9d4459181045
  export PRIOR_BIN="$work/prior/bin"
fi
bash tests/operations/bundle.sh "$work/kit" "$revision"
bash "$work/kit/rehearse.sh" "$mode"
