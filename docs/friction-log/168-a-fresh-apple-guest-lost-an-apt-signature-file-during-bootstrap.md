---
type: Friction Entry
title: "A fresh Apple guest lost an apt signature file during bootstrap"
description: "The guest stopped before Nix installation and needed a fresh invocation."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-28T22:33:50Z"
frictionId: FRIC-168
status: "accepted"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://apple/container"
plan: "docs/plans/173-qualify-the-shikigami-ui-contract-and-production-operating-limits.md"
workaround: "Recreate the disposable guest. Signature verification succeeded on the next invocation with no changes."
resolution: "Recreate the short-lived guest if the temporary signature file disappears during bootstrap. Keep package verification enabled."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-28T22:35:13Z"
    change: "The immediately repeated guest installed dependencies successfully without a trust change."
---
# A fresh Apple guest lost an apt signature file during bootstrap

## Attempted

SHIKIGAMI_BUILD_REV=d360c9c6 bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-runtime operations

## Encountered

During apt-get update the signature verifier could not read a temporary apt.sig file. The guest refused the trixie InRelease file.

```text
sqv returned an error code (1), No such file or directory (os error 2)
```

## Workaround

Recreate the disposable guest. Signature verification succeeded on the next invocation with no changes.
