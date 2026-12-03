---
type: Friction Entry
title: "run-apple --workspace-gates intermittently fails one case on a rejected 30-second fixture authority proof"
description: "The workspace Linux fixture's authority issuer mints 30-second proofs, and in the Apple guest one launch per run is sometimes refused as proof_rejected at a different case each time, so a 22-case gate needs reruns to pass."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-03T00:51:07Z"
frictionId: FRIC-143
status: "accepted"
impact: slowdown
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md"
workaround: "Rerun, or run the focused modes. Cause found 2026-12-02: kikan-shikigami-binding now logs the fixed rejection reason, which was 'restriction failed'. En's runRestrictions (mori://shinzui/en, en-biscuit/src/En/Biscuit/Verify.hs, artifact URI pending) calls authorizeBiscuit with biscuit-haskell's default limits, whose maxTime is 1000 microseconds; under Rosetta the authorizer intermittently exceeds 1 ms and the timeout surfaces as RestrictionFailed. The fix belongs in En: authorize restrictions with explicit, larger limits."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-03T01:33:01Z"
    change: "Cause diagnosed: the 1 ms default Biscuit authorizer limit in En's restriction check, not the 30-second proof lifetime."
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-03T09:29:23Z"
    change: "Accepted at plan 121's completion: on 2026-12-03 it cost three --workspace-gates runs and one --git run before 22 and 13 passes; recurring across plans 121 and 122."
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-03T09:30:29Z"
    change: "Correction: it has recurred only under plan 121 so far; plan 122 Milestone 4's --machine-relay mode is exposed to it."
resolution: "Until En authorizes with limits a translated guest meets, a gate run failing on proof_rejected 'restriction failed' is rerun; the fix is En's (mori://shinzui/en, En.Biscuit.Verify uses biscuit-haskell's 1 ms default)."
---
# run-apple --workspace-gates intermittently fails one case on a rejected 30-second fixture authority proof

## Attempted

bash tests/workspace/run-apple.sh --workspace-gates <runtime> for plan 121 Milestone 2 acceptance

## Encountered

Two of three runs failed one case (git-denial at run-linux.sh line 446, cancellation at line 497); each supervisor log holds exactly one decision proof_rejected; the same binary passed those cases in the other runs and in --prototype and --git.

```text
{"decision":"proof_rejected","event":"agent_action.authorization","ts":"2026-12-03T00:48:23.689975668Z"} -- 31 s after the previous guest clock step; Apple container steps guest realtime every 30 s (FRIC-24)
```

## Workaround

Rerun the mode; the client does not report the rejection detail, so expiry under a guest clock step is the likely but unconfirmed cause.
