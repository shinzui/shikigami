---
id: 174
slug: implement-osc-7577-reporting-and-protect-the-terminal-token
title: "Implement OSC 7577 reporting and protect the terminal token"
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
      note: "Cover pack bindings and vendor probes before token exposure, plus restored completion and background transitions."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:04:01Z
      mode: "update"
      note: "Specify fresh and restored owners, probe and configuration isolation and the linked test fixture."
---

# Implement OSC 7577 reporting and protect the terminal token

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Give a Shikigami watch a way to tell a supporting terminal how to reopen it. A small
test viewer should emit one authenticated command, report again after suspension and
withdraw it on deliberate exit. A tool launched under the operator's authority must
never receive the terminal's resume token. No production command opts in in this plan.


## Progress

- [ ] M1. A pure Haskell encoder reproduces the published vectors and rejects invalid or oversized commands.
- [ ] M2. A real foreground test process reports, updates and clears selectively under a pseudo-terminal.
- [ ] M3. Child-process and credential fixtures prove the token stays with the terminal owner.


## Surprises & Discoveries

The declared CLI adapter requests every ambient name. The detached attempt launcher
also inherits the default process environment. Filtering only a watch's own children
would miss both paths.


## Decision Log

2026-12-27. Put terminal IO and child environment filtering in the existing host
component. Keep the command allowlist with each watch so parsing a command or opening
a store can never register an action by itself.


## Outcomes & Retrospective


## Context and Orientation

The [Program Resume Protocol, revision 0.6](https://www.superlogical.com/rex/docs/build/program-resume) defines an operating system command (OSC), a control sequence
written to a terminal. The terminal may ignore it, or later start the supplied argument
list in a fresh process. Only the sending side belongs here. [ADR 125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md) assigns process
adapters to `shikigami-core:local-host`. [ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) keeps the front door a router,
including process replacement for admin. [ADR 72](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md) and [ADR 146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md) keep diagnostics and
completion offline. Add no token setting, environment dump or new configuration source.

[ADR 124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md) leaves the local operator in charge of tools. [ADR 140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md) confines model sessions
behind a tool bridge. [ADR 40](../adr/0040-response-options-and-foreground-launches-have-separate-authority.md) separates attended launches from unattended work.
In `shikigami-agent/src/Shikigami/Agent/Command/Launch.hs`, `launchInteractive` hands
the terminal to the vendor, which owns its own session per
[mori://shinzui/baikai/docs/interactive-launches](mori://shinzui/baikai/docs/interactive-launches).
There is no safe parent resume command based on a prompt. An ordinary trusted attended
handoff can leave reporting to the vendor. Restricted launches must strip the token.
Follow [proposed ADR 154](../adr/0154-terminal-resume-reopens-only-a-verified-view.md)
for the reserved environment name and ownership of an inherited record.


## Plan of Work

### M1. Encode reports with fixed inputs

Add `Shikigami.App.Cli.ProgramResume` in
`shikigami-core/local-host/Shikigami/App/Cli/ProgramResume.hs`. Register it in
`shikigami-core/shikigami-core.cabal`. Keep token construction checked and opaque,
without display, serialization or exception instances that expose it. Accept only
22–64 ASCII letters, digits, underscores or hyphens. Use strict bytes and established
libraries. The host component already uses `cryptohash-sha256` and `unix`. Add
`base64-bytestring` as used by `packs/machine-pack/protocol/MachinePack/Protocol.hs`.
Check sources via Mori and verify releases and upstream tags before choosing any bounds.

Encode positive decimal `pid` and whole Unix seconds `time` followed by either
`argv` and optional `cwd` or just `clear=1`. Join fields with colons. Encode each
argument separately as standard padded Base64 of UTF-8 and join with commas.
Allow empty trailing or interior arguments. Require an absolute executable or a
bare command without a leading dash, slash, backslash or drive prefix. Require
absolute cwd when present. Reject invalid Unicode and U+0000–001F, U+007F–009F
before encoding. Never split or evaluate a command string.

Compute the final `mac` as lowercase hex SHA-256 of the exact preceding body bytes,
one colon and the token. Append `:mac=` and those 64 digits. Frame with bytes
`1b 5d`, ASCII `7577;`, the body and `1b 5c`. No whitespace, line break or wrapper
enters the hash. Cap at 64 arguments and 2048 bytes including framing as the
portable sender policy. Return a safe refusal with no input values on failure.

Add `shikigami-core/test/Shikigami/App/Cli/ProgramResumeSpec.hs` to the core test
suite and `shikigami-core/test/Main.hs`. Prove exact frames before adding IO.
With the public example token `dummy-token-replace-me`, PID 74877 and time 1795543200, the
`clear=1` MAC must equal `c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93`.
For argv containing only `lazygit` and cwd `/home/user/src/project`, in pid, time, argv, cwd
order with padding, expect `35cb909805c380336efd3689a125acc774a9dec8422a1d21492ebec06ca758e1`.

### M2. Exercise the real terminal lifecycle

Implement `withReporter` for a single viewer. Detect `OSC7577_TOKEN` alone for
protocol support. Also require interactive stdin and stdout on the same controlling
terminal with the process group in front. Use an inactive reporter when unavailable.
Distinguish initial ineligibility from a foreground viewer temporarily losing
the terminal. Recheck ownership before each write. After a background continue,
retain the latest desired state without writing. While waiting for foreground
return, check the process group periodically so a quiet watch can report
again without another signal or observation. Stop polling at scope exit.
Never reissue a withdrawn command.
Never probe with a query. Keep the token private to the reporter and remove it from
the reporting process environment before any children, using a single-threaded
startup boundary or explicit sanitized child environments. Do not change the
environment around individual concurrent calls.

Write a complete frame to the verified terminal in one serialized bytes operation
and flush, coordinating with ordinary output. Sample the actual owner's PID and
clock for each write. Keep the last eligible target in memory. Replace it on
change, withdraw an obsolete report on an invalid or oversized replacement, and
reissue on foreground return including SIGCONT. Avoid writing from a low-level
signal handler. Serialize notifications with updates and quit, restore previous
handlers, and stop callbacks at scope exit. A new process reports afresh.

Give the scope an initial ownership flag. Ordinary viewers enter with no
record. A validated guarded reopen starts with a possible inherited record
under its new PID. A successful publication also establishes ownership.
Clear an owned record at most once on withdrawal, explicit user interruption
(Ctrl-C) or confirmed completion. A subsequent publication starts a new record.
Finishing before publication is silent for an ordinary viewer and sends one
clear for a guarded reopen. Preserve the original exit status or rethrow the
interrupt. Never clear on SIGHUP, SIGTERM,
terminal loss, unknown interruption or in unconditional cleanup. Suppress failures
of optional reporting only. Exercise this with a child mode of the test executable
and a pseudo-terminal (a test terminal controlled through file descriptors).
Capture frames in memory with a synthetic token. Verify owner, byte boundaries,
freshness, update and clearing using a decoder independent of the encoder. Publish
that fixture for reuse in `shikigami-core/resume-test-support/Shikigami/ProgramResumeFixture.hs`.
Expose it from a test-only `shikigami-core:resume-test-support` sublibrary
following the public test-support component in `shikigami-migrations`. Keep it out
of production dependencies. Consume it from the core test suite as well.
Have it run an arbitrary test executable with literal arguments,
isolated environment, foreground job control, bounded reads and signal delivery.
Provide a helper for linked-route tests. With `SHIKIGAMI_TEST_EXAMPLES_BIN`
unset, register only stock cases. When set, require an absolute executable
path and run the linked cases against that exact file. Fail on a bad path.
Consume this test input in the harness and exclude it from child environments.

### M3. Keep the token out of delegated work

Use one reserved-name filter for inherited, requested and explicitly assembled
environments. Reserve the name independently of whether its value is valid.
Keep the pure name check in core so host code and configuration can share it.
In `shikigami-core/src/Shikigami/App/Config.hs`, reject a pack binding for
the name in `environmentBindingsWith` before reading the environment. A
public pack setting could otherwise display the value during diagnostics.
Filter `captureEnvironment` in the adjacent `Config/Load.hs` before constructing
the unattended launch snapshot. Neither check consumes the viewer's token.

Under `shikigami-core/local-host/Shikigami/` check
`Capability/Declared/Local.hs` and `Workspace/Local/Launcher.hs` (all names or
requested names), `Process/Local.hs` (`launchFresh` inherits by default),
`Capability/Mcp/Local.hs` (`openStdio`), `Behavior/CliSession/Bridge.hs` and
`CodingAgent/Local.hs` (including generated tool settings). Cover the separate
`vendorVersion` child in the bridge and the authentication probes in
`shikigami-agent/src/Shikigami/Agent/Preflight.hs`. They currently inherit
the environment independently of the main vendor process. MCP is the protocol
these tool servers use. Refuse a reference to the token before environment
lookup in `Capability/Mcp/Remote.hs` and audit analogous credential lookups such as
`shikigami-core/src/Shikigami/Objective/Tracker/Provider.hs`. Keep lower-level
guards independent of host imports. Check the agent's `Command/Local.hs` tool
attempts, unattended `Command/Launch.hs` jobs, and restricted or remote launches
for paths bypassing these builders. Sanitize before calling a library that
implicitly inherits at a dedicated process entry point. Preserve other variables
and role replacement in `App/Cli/FrontDoor/Run.hs`. Do not remove the token from
the admin plane before it can report.

Extend `AppConfigSpec.hs`, `LocalHostSpec.hs`, `ProcessLocalSpec.hs`, `StdioMcpSpec.hs`,
`RemoteMcpSpec.hs` and `CliSessionSpec.hs` under `shikigami-core/test/Shikigami/`
where each owns a boundary. Exercise foreground handoff and unattended refusal
in `shikigami-agent/test/Shikigami/Agent/LaunchSpec.hs` using fake executables.
Assert a public probe setting cannot bind the name and neither diagnostics
nor fake vendor probes receive its value. Update ADR 154 with the verified
adapter behavior, leaving the viewer checks proposed until exercised.


## Concrete Steps

From the Shikigami root, initialize an empty schema checkout, then enter the shell.
Run the core suite at each milestone and the remaining commands at M3.

```bash
git submodule update --init
nix develop
cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
git diff --check
```


## Validation and Acceptance

Expect passing suites. Test token lengths 21, 22, 64 and 65, forbidden bytes,
nonpositive numbers, Unicode, empty values, commas, shell punctuation, bad paths,
64/65 arguments and exact 2048/2049 byte frames. In the terminal harness check
changed targets, invalidation, two independent panes, stop/continue in both
foreground and background, first-frame completion with and without prior
ownership, a queued continue racing with finish, deliberate
quit, terminal hangup, TERM and a failed write. With missing or malformed tokens,
a background process or a redirected stream, expect no control bytes. Compare
ordinary output and exit codes. A planted token must be absent even when explicitly
requested by a restricted child or remote credential selector. Verify a harmless
control variable survives. Never print real frames or dump the host environment.


## Idempotence and Recovery

Use only synthetic credentials, temporary directories and subprocesses started
by the fixture. Save their PIDs and reap them on every exit. Repeat with fresh
terminals. If framing is uncertain keep the reporter inactive and retain the
child filters. No durable workflow, database or terminal settings change.


## Interfaces and Dependencies

No prerequisite. Expose an opaque `Reporter`, checked `ResumeCommand` (nonempty
argv and optional cwd), `withReporter` taking `Fresh` or `Restored` initial
ownership, `publish`, `withdraw` and `finish`.
An inactive reporter is a no-op. The caller signals eligibility and completion,
the adapter owns user interruption and terminal lifecycle. Supply an activity
check so callers can skip optional preparation. Keep the fixture test-only.
Consumers are `docs/plans/175-restore-file-backed-directory-watches-in-the-terminal.md` and `docs/plans/176-reopen-a-local-run-watch-against-the-same-store-and-inbox.md`.
Compare the fixed vectors with `docs/plans/177-publish-a-reusable-haskell-program-resume-pattern-in-haskell-jitsurei.md`.

Revision 2026-12-27. Cover configuration and probe paths that precede viewer
startup and distinguish inherited ownership from an ordinary first observation.
