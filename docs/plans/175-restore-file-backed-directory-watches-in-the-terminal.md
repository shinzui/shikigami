---
id: 175
slug: restore-file-backed-directory-watches-in-the-terminal
title: "Restore file-backed directory watches in the terminal"
kind: exec-plan
created_at: 2026-12-27T18:54:22Z
intention: "intention_01mawdgp95ee1ap871peshppwa"
master_plan: "docs/masterplans/31-support-the-program-resume-protocol-for-shikigami-terminal-watches.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-27T18:54:22Z
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:01:27Z
      verdict: "changes-requested"
      note: "Move the host dependency to M1 and isolate the linked distribution test from ordinary server builds."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:04:01Z
      mode: "update"
      note: "Pin direct and linked routes, preserve file path semantics and stage the test dependencies."
---

# Restore file-backed directory watches in the terminal

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An operator watching principal status in a local JSON file can return to the same
file and subject after a terminal restart. The watch reads today's state and keeps
refreshing. A one-off check, a disabled directory or a connection to a live service
emits no resume sequence.


## Progress

- [ ] M1. A file watch produces a literal command that the real admin parser resolves to the same source and options.
- [ ] M2. A restored watch observes subsequent file changes and clears only on deliberate exit.


## Surprises & Discoveries


## Decision Log

2026-12-27. Support file mode first. A registered source can depend on a service,
issuer and credential identity selected by a pack. Replaying its mode name alone
could contact another deployment.


## Outcomes & Retrospective


## Context and Orientation

The prerequisite `docs/plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md` must be Complete. It supplies
`Shikigami.App.Cli.ProgramResume` in `shikigami-core:local-host` and a test-only
`Shikigami.ProgramResumeFixture` in `shikigami-core:resume-test-support`.
The [Program Resume Protocol, revision 0.6](https://www.superlogical.com/rex/docs/build/program-resume) lets a terminal optionally start a fresh process with
the reported arguments, possibly more than once, under changed shell settings.

Use `withReporter Fresh` to scope a viewer per
[proposed ADR 154](../adr/0154-terminal-resume-reopens-only-a-verified-view.md).
It stays inactive without a valid
`OSC7577_TOKEN` or a foreground terminal shared by input and output. Give
`publish` a checked `ResumeCommand` with separate arguments. It owns byte
encoding, size checks, authentication and reissue after SIGCONT. Use `finish`
on confirmed completion and `withdraw` when a previously reported target
becomes invalid. The adapter handles Ctrl-C. Never clear on hangup, TERM, lost
output or generic exception cleanup. No registration failure may fail the watch.
Use the actual executable's absolute path and known route, skipping ambiguous
identities. Never parse display text, trust `SHIKIGAMI_INVOKED_AS` as executable
input, or replay the original argument list.

[ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) keeps the stock admin plane in a separate executable. The stock front
door replaces itself with `shikigami-admin`. Distributions can instead link
admin in process. [ADR 72](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md) preserves ordered configuration and offline diagnostics.
[ADR 24](../adr/0024-a-configured-principal-directory-fails-closed-to-its-last-valid-snapshot.md) requires a valid first snapshot and gives the principal ID priority
over the handle. [ADR 142](../adr/0142-a-directory-snapshot-admits-work-only-within-its-freshness-bound-and-a-live-source-is-a-binding.md) preserves refresh and freshness policy, including
the optional file-mode bound. [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) requires checking the public baseline.

`shikigami-server/src/Shikigami/Server/Command.hs` parses the check in
`directoryInfo`. `runAdminAs` resolves settings before the action.
`shikigami-core/src/Shikigami/App/Config.hs` constructs `DirectoryFile`,
`DirectoryRegistered` or `DirectoryDisabled` in `directorySettingsConfig`.
`shikigami-server/src/Shikigami/Server/Command/Directory.hs` starts the source,
prints an observation and enters `watchLoop` only with a refresh interval.


## Plan of Work

### M1. Reconstruct only the selected file view

Link `shikigami-core:local-host` in the library stanza of
`shikigami-server/shikigami-server.cabal` for the checked command type.
Add a pure builder next to `runDirectoryCheck`. Take the resolved file path,
refresh interval, optional maximum age and parsed `DirectoryCheckOptions`.
Supply the launch directory from the IO boundary. Make the file path absolute
without resolving symlinks or collapsing a symlink followed by `..`. The
watch must keep following replacements at the original path.
Decline unrepresentable paths, control characters, durations that cannot round
trip and unsupported modes. Require `watch` and preserve `--list`, `--principal`
and `--handle` exactly, including existing precedence when both are supplied.
Use attached option values for text that could be mistaken for switches.

Construct only the fixed command `directory check --watch` with those selectors
and freshly generated `--set` pairs for `directory.mode=file`, `directory.file.path`,
`directory.refresh_interval_seconds` and the configured
`directory.max_snapshot_age_seconds` when present. These final overrides pin the
file even under a different environment. A newly supplied freshness limit may
tighten an originally unbounded watch. Never copy arbitrary overrides, config
files, credential paths or snapshot contents. Omit cwd because the path is
absolute. No shell joins the arguments.

Put all generated configuration pairs before `directory check`. For the stock
admin executable after replacement (including legacy invocation) and direct
`packs/machine-distribution/app/admin/Main.hs`, start with the admin options.
For linked front doors in `packs/examples-distribution/app/front-door/Main.hs`
and `packs/kikan-shikigami/app/admin/Main.hs`, prefix those options with
`admin`, even when entered by a legacy verb. Both direct and linked calls
reach `runAdminAs`. Thread route information from the known entry points
through the parser to the check, leaving ambiguous callers silent. Preserve
the existing entry points for callers without route information. See
`shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs` for routing semantics.
Keep the server independent of the agent library. Prove the simple file case
through the real parser and configuration resolver in
`shikigami-server/test/Shikigami/Server/CommandSpec.hs` before adding variants.

### M2. Register a live observation and replay the captured command

Link the fixture only in the server test stanza. In
`runDirectoryCheck` wait until startup and first output succeed, flush and
publish just before entering the refresh loop. Preserve all admission, error
and change detection logic. A transient refresh failure keeps the same file
target. A failed initial load never publishes. Leave disabled and single-read
branches untouched.

Use the existing test build tools `shikigami` and `shikigami-admin`. Drive a
pseudo-terminal, a private terminal created by the fixture, with a dummy token.
Decode and verify the actual report. Terminate that child with SIGHUP, change the
file to paused and start its decoded argv directly with a fresh token, different
working directory and conflicting source environment. Check that the new process
reports again and observes the original file as paused. Replace it with an active
snapshot and wait for the changed decision. Exercise direct and front-door entry,
legacy spelling and the linked examples route. Use the fixture's explicit
examples path for the linked check. Also replace a symlink to the projection
and verify that both the running and reopened watches follow the new file.
Document eligibility and terminal discretion in `docs/operations/operator-cli.md`.


## Concrete Steps

From the Shikigami root initialize the schema if empty, then use the development
shell. Run the server suite for both milestones. At M2 also build the example
distribution for the linked route and run the baseline.

```bash
git submodule update --init
nix develop
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal build exe:shikigami-examples
SHIKIGAMI_TEST_EXAMPLES_BIN="$(cabal list-bin -v0 exe:shikigami-examples)" \
  cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding exe:shikigami-migrate
just cli-bin
just api-baseline
```

At M1 run the server suite without `SHIKIGAMI_TEST_EXAMPLES_BIN`. At M2 require
the linked case by name in the passing output. Ordinary stock tests need no
distribution build. For a visible smoke test in a disposable interactive
terminal use a synthetic file.
Allow the terminal to set its own token. Stop the watch with Ctrl-C.

```bash
trial=$(mktemp -d) || exit 1
printf '%s\n' '[{"principal_id":"agent_01h000000000000000heartbeat","handle":"heartbeat","lifecycle":"active"}]' > "$trial/directory.json"
build/cli-bin/shikigami admin --set directory.mode=file --set "directory.file.path=$trial/directory.json" directory check --handle heartbeat --list --watch
```


## Validation and Acceptance

Expect a file source, the active principal and its admission decision. The suite
must pass with no public help drift. Prove real report ownership after process
replacement, correct argument boundaries for spaces and Unicode, matching
intervals, absent and present age bounds, clean terminal output after removing
only verified frames, and one authenticated clear on Ctrl-C. Check no clear
on TERM or terminal loss. Redirect output, remove the token, omit `--watch`,
supply bad JSON and exercise disabled and stub registered sources. Each must
retain its previous output and status with no OSC 7577. No live account is needed.

For additional evidence when a disposable Rex instance with restore enabled
is available, run the smoke test there, restart only that isolated instance
while the watch is active and check that it shows the same file. After Ctrl-C
the next restart should leave the watch closed. Record the terminal version
and whether it accepted the hint. Never restart a shared terminal or change
the user's restore policy. The deterministic process round trip above remains
the acceptance test when a terminal declines restoration.


## Idempotence and Recovery

Use a fresh temporary file per test and time-bound all reads. Reap only the
fixture's saved child PIDs. Retrying starts a new directory read and changes no
principal. Disable the call to publish to roll back without affecting refresh.


## Interfaces and Dependencies

The only hard dependency is `docs/plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md`.
Consume its reporter and fixture without changing their protocol. Admin owns
the file builder. No new server route, pack setting or stored credential is needed.

Revision 2026-12-27. Wire the checked type when the builder first uses it
and exercise both admin routes without relying on an installed distribution.
