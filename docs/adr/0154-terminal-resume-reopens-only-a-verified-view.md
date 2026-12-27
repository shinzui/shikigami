# 0154. Terminal resume reopens only a verified view

Date: 2026-12-27

Status: Proposed under [MasterPlan 31](../masterplans/31-support-the-program-resume-protocol-for-shikigami-terminal-watches.md).

## Context

The [Program Resume Protocol](https://www.superlogical.com/rex/docs/build/program-resume)
lets a terminal start a command again in a different environment. The terminal
may run it several times. A watch can safely read current state again, but the
same run ID can exist in another database, and a different inbox can change
which approval actions appear. A saved prompt or workflow resume can start work.

## Decision

The command that owns the view chooses the executable, route and literal
arguments. The router and configuration loader never register a command.
Follow [ADR 145](0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md)
across process replacement and linked distributions. Report only after the first
successful, flushed observation of a continuing foreground text watch.

The directory check pins the absolute file path, subject, display options,
refresh interval and any configured freshness bound. A guarded local run watch
rechecks the selected endpoint, database, user, absolute inbox path and run ID
before accessing the store or inbox, even without terminal support. Decline
automatic reporting when effective coordinates are ambiguous, including
ambient PostgreSQL options that can change the role or schema search path.
Reapply [current visibility rules](0152-live-run-graphs-share-only-authorized-observations.md)
on each open. Save no credentials, actions or stream position.

The [host adapter](0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)
owns terminal writes and job control. A restored owner can clear a completed
view before publishing anything new. Ordinary one-shot observations stay
silent. Clear on deliberate exit or invalidation of an owned target. Never
clear because of hangup, termination or terminal loss.

Reserve `OSC7577_TOKEN` before configuration binding, credential selection
and delegated execution, including probes. Preserve it through trusted plane
replacement and allow a trusted attended vendor to own its session. Remove
it from reporting programs' children and restricted or remote work.

## Alternatives rejected

Replaying the original arguments could repeat a mutation or save a secret.
Reopening by run ID alone could display unrelated evidence. Clearing on every
exit would erase the hint during the restart it was meant to survive.

## Consequences

Ordinary commands continue to work when reporting is unavailable. A guarded
reopen fails closed if the coordinates change. The comparison grants no
authority and cannot detect a replacement behind the same address or path.
Restoration remains the terminal's choice. No journal or workflow changes.
