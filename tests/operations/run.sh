#!/usr/bin/env bash
set -euo pipefail
# Pass a secrets file with a disposable operator value. No credentials in argv.
cd "$(dirname "$0")"
hurl --test --jobs 2 --variable "origin=${3:-https://ops.example}" --variable "url=${1:?fixture URL}" --secrets-file "${2:?secrets file}" capabilities.hurl runs.hurl agents.hurl commands.hurl approvals.hurl
