# Enroll and run machines

An enrolled machine is a second computer, such as a laptop or a build server, that
joins a deployment through the `shikigami-machine` daemon. The daemon connects
outbound to `shikigami-machine-gateway`, so the machine needs no open port. The
machine proves its key at every session
([ADR 0137](../adr/0137-machines-prove-an-ed25519-key-per-session-over-a-pinned-gateway-certificate.md)),
and the daemon holds no central credential
([ADR 0138](../adr/0138-the-machine-daemon-is-a-thin-executor-that-holds-no-central-credential.md)).

A machine has an identity, a session and a local policy:

- It can be offered, enrolled, approved, connected and revoked.
- Its daemon admits or refuses each command against the machine's approvals file
  ([ADR 0139](../adr/0139-a-machine-admits-a-command-only-within-the-intersection-of-its-binding-and-its-approvals-file.md))
  and records every decision and every receipt in a ledger under its state directory.
- It provisions a private copy of an approved repository per workspace, and reads, edits,
  diffs and commits in it.
- A Linux machine whose approvals declare `SystemdProcess` also runs approved command
  rules in contained units (section 6).

A local-operator run reaches a machine through the `machines:<name>` workspace site. So does
a worker run whose agent's workspace grant names that site. A follow-up in the same worker
session resumes the session's workspace on the machine. It is admitted only after the
session's earlier assignments and every effect in that workspace have settled.

A session's transfer to another worker reaches a connected machine as a fence. The worker
freezes the workspace centrally. The machine then settles the workspace, refuses every
later command of the former owner, and answers. Once the machine's earlier answers have
settled every effect, the fence is retained, and the successor resumes the same workspace on
the machine. A transfer away from a machine that is not connected stays unresolved and
changes nothing until an operator supplies a base for it with `machines relocate`
(section 5). The successor then starts in a new workspace at that base, and the former
workspace stays frozen
([MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)).

The machine pack ships in the `machine-distribution` package:

- `shikigami-machine-admin` is the admin command with the `machines` verbs.
- `shikigami-machine-gateway` holds the sessions.
- `shikigami-machine` is the daemon.


## 1. Make the gateway certificate

The daemon pins the gateway certificate's SHA-256 instead of trusting a
certificate authority, so a self-signed certificate is the normal choice. Use
OpenSSL 3. On macOS the system `openssl` is LibreSSL, so run
`nix shell nixpkgs#openssl` first.

```bash
mkdir -p ~/.config/shikigami/gateway && cd ~/.config/shikigami/gateway
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -keyout gateway.key -out gateway.crt -days 825 \
  -subj "/CN=shikigami-machine-gateway" \
  -addext "subjectAltName=DNS:gateway.internal,IP:192.0.2.10"
chmod 600 gateway.key
openssl x509 -in gateway.crt -outform DER | openssl dgst -sha256 -r | cut -d' ' -f1
```

Put the gateway's real name and address in `subjectAltName`. The last line prints
the 64-character fingerprint. Every machine's `machines.daemon.gatewayFingerprint`
must equal it.

Replacing the certificate changes the fingerprint. In this delivery every machine
must then be revoked and enrolled again, so choose a long validity and keep the key
safe.


## 2. Start the gateway

The gateway needs the central database, `PG_CONNECTION_STRING` or
`database.connection_string`, and the `machines.gateway` object. The object can
come from `SHIKIGAMI_MACHINES_GATEWAY`:

```bash
export SHIKIGAMI_MACHINES_GATEWAY='{
  "bind": "0.0.0.0",
  "port": 8443,
  "certificate": "/home/ops/.config/shikigami/gateway/gateway.crt",
  "privateKey": "/home/ops/.config/shikigami/gateway/gateway.key",
  "heartbeatSeconds": 30,
  "maxSessions": 256
}'
shikigami-machine-gateway --check-config
shikigami-machine-gateway
```

| Field | Default | Meaning |
| --- | --- | --- |
| `bind` | `0.0.0.0` | The interface the TLS listener binds |
| `port` | `8443` | The TLS port daemons connect to |
| `certificate` | required | Absolute path to the PEM certificate |
| `privateKey` | required | Absolute path to the PEM private key (mode 0600) |
| `heartbeatSeconds` | `30` | 5 to 300; the gateway sends a heartbeat at this interval |
| `maxSessions` | `256` | Connections the gateway holds at once, authenticated or not |

The gateway serves one WebSocket route, `/machines/v1`. It serves health probes on
`health.port`, default `8095` (see [configuration](configuration.md)). It is ready
when the database answers. `--check-config` without `machines.gateway` exits 4 and
names the key. SIGTERM closes every open session, records the close reason
`gateway-stopping`, and stops.

Give the gateway the workers' agent directory settings (`directory.*`, see
[configuration](configuration.md)). The gateway publishes a receipt that arrives after
its tool stopped waiting, and it does so only for an identity the directory admits at
that moment, as the worker would. With the directory disabled, it admits only the
compatibility identities of local-operator runs. A worker run's late receipts then fail
to publish and are retried (`machine.relay.publication.failed`). If the directory cannot
start, the gateway logs `machine.gateway.directory.unavailable` and exits 1.


## 3. Offer, enroll and approve

On the central host, offer a name. The code is printed once and only its digest is
stored. The offer expires after 15 minutes unless `--expires-minutes` (1 to 1440)
says otherwise. If it expires unclaimed, offer the same name again: the new offer replaces
it, and the old code stays refused. A name whose offer was claimed is not offered again.

```bash
shikigami-machine-admin machines offer --name laptop-a --json
```

Carry the `offerId`, the `code` and the gateway fingerprint to the machine by a
channel you trust.

On the machine, configure the daemon. `stateDirectory` is created with mode 0700.
The daemon refuses one that another user owns or that others can read.

```bash
export SHIKIGAMI_MACHINES_DAEMON='{"stateDirectory":"'"$HOME"'/.local/state/shikigami-machine","approvals":"'"$HOME"'/.config/shikigami/local-operator.dhall","gatewayHost":"gateway.internal","gatewayPort":8443,"gatewayFingerprint":"<fingerprint>"}'
```

`approvals` is optional and defaults to
`$XDG_CONFIG_HOME/shikigami/local-operator.dhall`. `run` and `reload` need that file
to have a `machine` section (see
[Serving a machine](../user/local-operator.md#serving-a-machine)); `enroll` does not
read it.

The daemon must not see a central credential (see
[What the daemon refuses](#what-the-daemon-refuses)). Run every daemon command
through this function, which removes the variables it refuses:

```bash
machine_env() {
  env -u PG_CONNECTION_STRING -u ANTHROPIC_API_KEY -u OPENAI_API_KEY -u TYPESAFE_API_KEY \
    -u SHIKIGAMI_KAFKA_BROKER -u SHIKIGAMI_KAFKA_ACTIVITY_TOPIC -u SHIKIGAMI_KAFKA_EVENTS_TOPIC \
    -u SHIKIGAMI_KAFKA_STREAM_GROUP -u SHIKIGAMI_KAFKA_EVENTS_GROUP \
    -u SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS -u SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE "$@"
}
```

`nix develop` exports `PG_CONNECTION_STRING`, so this matters in a development
shell too.

Enroll with the offer. The daemon reads the code from standard input, so the code
never appears in a process listing. It generates the machine's key, prints the key
fingerprint, claims the offer and exits 0.

```bash
printf '%s\n' '<code>' | machine_env shikigami-machine enroll --offer <offerId>
```

On the central host, compare that fingerprint with the one the machine's owner reads
out, then approve:

```bash
shikigami-machine-admin machines approve laptop-a --fingerprint <fingerprint> --operator <your-name> --json
```

A wrong fingerprint is refused with `machines: fingerprint-mismatch` and exit status 2.


## 4. Run the daemon

```bash
machine_env shikigami-machine run
```

`run` loads the approvals file first. A file without a `machine` section exits 2:

```text
shikigami-machine: the approvals file has no machine section; add one (docs/user/local-operator.md, "Serving a machine")
```

It then opens the ledger in the state directory. Only one daemon may use a state
directory: a second `run` exits 13 because the first holds the ledger.

After editing the approvals file, apply it to the running daemon:

```bash
machine_env shikigami-machine reload --json
```

`reload` checks the file itself and exits 2 if it is refused, without signalling
anything. Otherwise it sends SIGHUP to the daemon that holds the state directory's
ledger and waits up to 10 seconds for it to report the new revision. It prints
`reloaded <revision>`, or `{"revision": …}` with `--json`. It exits 3 when no daemon
is running for the state directory or the daemon did not take the new policy. The
daemon then reconnects, so its next session reports the new revision. Commands
admitted before the reload keep their admission.

The daemon holds one session and answers the gateway's heartbeats. When a session
ends it reconnects:

- The backoff starts at 1 second and doubles to 300 seconds, with full jitter.
- It resets after a successful `Welcome`.
- It keeps retrying while the machine awaits approval and while the gateway is
  unreachable.

For real use, run it under `launchd` or `systemd --user`. List only the daemon's own
variables in the unit (`SHIKIGAMI_MACHINES_DAEMON`, and `HOME` if needed). Do not
inherit a login environment.

On Linux, `nix build .#packages.<system>.shikigami-machine` builds the daemon (section 6).
On macOS, build it on the machine from a checkout:

```bash
cabal install machine-distribution:exe:shikigami-machine
# or
cabal build machine-distribution:exe:shikigami-machine && cabal list-bin shikigami-machine
```

The daemon links `shikigami-workers`' containment library only; it links neither
`shikigami-server` nor any store.


## 5. Revoke

```bash
shikigami-machine-admin machines revoke laptop-a --json
```

Revocation is terminal:

- The gateway closes the machine's session within one heartbeat interval, and the
  daemon exits 10.
- Every later `run` is refused at once, with no backoff.
- To admit the computer again, enroll it as a new machine with a fresh state
  directory.

### Move a session off a machine that is gone

A worker session's transfer away from a machine that is not connected waits. The
former owner may still be writing there, so the workspace cannot be fenced and settled,
and its successor cannot take it over. To let the successor start over, give the transfer
an explicit base:

```bash
shikigami-machine-admin machines relocate \
  --transfer <operation-id> --base <full-commit-id> --operator ops-alice --json
```

- `--transfer` is the operation ID the session's transfer was requested with. The
  session's `TransferStatusChanged` events carry it.
- `--base` is a full commit ID that is one of the repository's approved revisions in the
  worker's `workspace` settings. A reference is refused. The successor's grant must have
  the same approved base.
- The same base again converges. A different base for the same transfer is refused with
  `relocation-conflict` (exit 2).

On its next attempt the transfer does the following:

- It freezes the former workspace under its former owner. No write in it is admitted
  again.
- It records a fence that the machine applies before anything else when it returns.
- It supersedes the former owner's queued and delivered commands. A receipt that arrives
  for one of them later is kept for accounting only.

The successor then starts in a new workspace at the base, on its own grant's site. The
session's later assignments resume that workspace. The former workspace's files stay on
the machine and are never merged back.


## 6. Run commands on a Linux machine

A Linux machine can also run commands: an agent's `workspace.exec` tool runs a rule the
machine's operator approved, in the run's workspace on the machine. Each command runs as a
systemd unit under an unprivileged account of its own, inside an immutable image, with no
network. Only the workspace (`/workspace`) and a scratch directory (`/scratch`) are
writable. A local deadline guard stops it, and every process it started, at its deadline,
whether or not the machine is connected. A machine without this profile keeps serving edits
and Git and refuses `workspace.exec`.

The machine needs Linux with systemd and a writable cgroup v2 hierarchy, and the daemon
runs as root.

**Install the daemon.** `packages.shikigami-machine` builds `shikigami-machine`, the output
collector and the deadline guard together:

```bash
nix build .#packages.x86_64-linux.shikigami-machine     # or aarch64-linux
```

**Check containment.** `containment` prints the properties identity this daemon enforces,
which the approvals file must name, and checks the machine. Run it as root, with the
daemon's configuration:

```bash
machine_env shikigami-machine containment
```

```text
properties sha256:4f6f…
check ready
```

`check` is `ready`, `not-linux`, `not-root`, `systemd-unavailable` or
`cgroup-unavailable`. Any value but `ready` exits 14. `--json` prints
`{"properties": …, "check": …}`.

**Build an image.** The image is the root a command runs in, so it must hold every
program and dependency a rule needs: a contained command cannot download anything.
Build one with Nix from this repository's flake, naming the tools:

```nix
# image.nix
let
  shikigami = builtins.getFlake "git+file:///path/to/shikigami";   # a checkout of this repository
  pkgs = import shikigami.inputs.nixpkgs { system = "x86_64-linux"; };
in shikigami.legacyPackages.x86_64-linux.shikigamiProcessImage {
  tools = [ pkgs.bash pkgs.coreutils (pkgs.haskellPackages.ghcWithPackages (p: [ p.aeson ])) pkgs.cabal-install ];
}
```

```bash
nix build --impure -f image.nix && cat result/image.json
```

The image links each tool's executables into its `/bin`. `result/image.json` is the
daemon's `processImage` setting:

```json
{"stateDirectory": "/var/lib/shikigami-machine", "gatewayHost": "central.example", "gatewayFingerprint": "…",
 "processImage": {"rootDirectory": "/nix/store/…-shikigami-process-image/root", "rootIdentity": "sha256:…",
                  "environmentExecutable": "/bin/env", "deadlineExecutable": "/nix/store/…/bin/shikigami-workspace-deadline",
                  "collectorExecutable": "/nix/store/…/bin/shikigami-workspace-collector"}}
```

**Approve the rules.** In the machine's approvals file, declare `SystemdProcess` with the
printed properties and a range of user ids that no other account uses. Then approve each
rule for the agent. A rule's first argument is the program's path under the image's
`root`; it runs as that path inside the image, with the workspace as its working
directory:

```dhall
, agents =
  [ L.AgentApproval::{
    , agent = "routine-maintainer"
    , repository = "mori://shinzui/fsrs-hs"
    , capabilities = [ "workspace.read", "workspace.edit", "workspace.git", "workspace.exec" ]
    , rules =
      [ L.Rule::{
        , name = "test"
        , argv = [ "/nix/store/…-shikigami-process-image/root/bin/cabal", "test", "--offline" ]
        , inherit = [ "PATH", "HOME", "TMPDIR", "LANG" ]
        , timeoutSeconds = 600
        , outputBytes = 262144
        }
      ]
    }
  ]
, machine = Some L.Machine::{
  , containment = L.Containment.SystemdProcess
      { properties = "sha256:4f6f…", identities = { first = 61000, count = 100 } }
  }
```

`inherit` chooses among the image's own values, never the daemon's environment:
`PATH=/bin`, `HOME=/scratch`, `TMPDIR=/scratch`, `LANG=C.UTF-8` and `LC_ALL=C.UTF-8`.
Any other name refuses the launch.

**Run the daemon as root.** Use a system unit, not `systemd --user`. When the approvals
declare `SystemdProcess`, `run` refuses to start rather than fall back:

- Without `processImage`, it exits 2.
- On a machine that fails a containment check, it exits 14 and logs
  `machine.host.containment_unavailable` with the check.

**Use it from a run.** A local-operator run whose site is the machine
(`machines:<name>`) and whose grant includes `workspace.exec` gets the tool
`workspace.exec` `run`. It takes `{"rule": "test"}`, and optionally `timeoutSeconds`:

- Without `timeoutSeconds` the command runs for the rule's `timeoutSeconds`, capped by
  the machine's `processSeconds` ceiling.
- A shorter `timeoutSeconds` stops it sooner. A longer one is refused as
  `ceiling-exceeded`.

The tool answers with the rule, the outcome, and stdout and stderr, each up to the rule's
`outputBytes` (capped by the `outputBytes` ceiling). The outcome is an exit code,
`deadline expired` or `cancelled`. The run's grant approves the capability; the machine's
approvals file alone approves each rule. A rule the machine does not approve comes back as
the machine's refusal.

A file larger than 1 MiB cannot be read or edited on a contained machine: the machine
refuses it as `ceiling-exceeded`.

A command that outlives the tool's wait keeps running on the machine. Its receipt is
published to the run when it settles, including after a disconnection. If the daemon
restarts while a command runs, it waits for that command again and never launches it a
second time.

## 7. Inspect machines

Both verbs only read, and print one JSON object whether or not `--json` is given.
Neither prints a public key, an enrollment code, a policy body, a command's operation or
a receipt.

```bash
shikigami-machine-admin machines list --json
shikigami-machine-admin machines list --after laptop-a --limit 50 --json
```

```json
{"machines":[{"name":"laptop-a","status":"enrolled","fingerprint":"6b76…","platform":"darwin","containment":{"kind":"no-process-profile"},"policyRevision":"sha256:…","connection":{"state":"disconnected","since":"2026-12-03T09:12:40Z","lastSession":"shikigami_machine_session_…"},"enrolledAt":"2026-12-01T10:00:20Z","revokedAt":null}],"next":"laptop-a"}
```

A page holds `--limit` machines (20 by default, at most 100), ordered by name. Pass `next`
as `--after` for the following page; `next` is `null` on the last.

```bash
shikigami-machine-admin machines inspect laptop-a --json
shikigami-machine-admin machines inspect laptop-a --fail-when-disconnected 900 --json
```

`inspect` prints the machine as `list` does, under `machine`, and its outstanding work
under `work`:

- `commands`: how many of its commands are `queued`, `delivered`, `settled`, `refused`,
  `unresolved` and `superseded`.
- `unresolved`: delivered and unresolved commands, oldest first, with their ID, operation
  class, state and issue time. At most `--limit` are listed; pass `unresolvedNext` as
  `--unresolved-after` for more.
- `pendingFences`: fences recorded for the machine that it has not applied, at most 100.
- `workspaces`: workspaces with unsettled commands, with their assignment and newest
  epoch, at most 100.

`--fail-when-disconnected SECONDS` makes `inspect` exit 2 after printing when the machine
never connected or has been disconnected for longer than that. Use it in a check that pages
someone. An unknown name exits 1 with `machine not found`.

## 8. Check a daemon on its machine

These commands run on the machine. Neither connects to the gateway or changes anything,
so both are safe beside a running daemon.

```bash
shikigami-machine status --json
shikigami-machine check-policy --json
shikigami-machine check-policy --approvals /path/to/next-local-operator.dhall --json
```

`status` prints the machine key's fingerprint, the pinned gateway certificate
(`gatewayPin`), the running daemon's last recorded `connection`, the `policyRevision` it
loaded, its `containment`, and the ledger's counts (`inProgress`, `unacknowledged`,
`acknowledged`, `fencedWorkspaces`). The running daemon records its connection and
containment in `status.json` in the state directory. A daemon that has not run since it
enrolled has none, and reads as never connected.

`check-policy` loads the approvals file exactly as `run` and `reload` do. On success it
prints `{"valid": true, ...}` with the revision, repositories, the number of approved
agents, the containment and ceilings, and exits 0. It never prints a rule's program, an
argument or a source path. When the running daemon loaded another revision it adds
`"reloadRequired": true`; run `shikigami-machine reload`. On a refusal, such as no
`machine` section, it prints `{"valid": false, "error": ...}` and exits 1. It needs no
`machines.daemon` setting; without one it checks `--approvals` or the default file.

## Metrics

A worker that composes the pack samples its gauges every fifteen seconds on
`shikigami.pack.gauges`, with the attributes `pack = machines` and `gauge`:

| Gauge | Level |
| --- | --- |
| `sessions.open` | Open sessions |
| `machines.enrolled` | Enrolled machines |
| `machines.disconnected` | Enrolled machines with no open session |
| `machines.disconnected.oldest_seconds` | Seconds since the oldest of those disconnected, or enrolled if it never connected; 0 when none |
| `commands.queued`, `commands.delivered`, `commands.unresolved` | Commands in each state |
| `fences.pending` | Recorded fences not yet applied |

The gateway counts events on `shikigami.pack.events` with `pack = machines`:

| Event | Attributes |
| --- | --- |
| `session` | `transition`: `opened`, `closed` or `refused`; `reason` when closed |
| `receipt` | `operation.class`, and `outcome`, such as `file-replaced` or `refused` |
| `refusal` | `operation.class`, and `refusal.kind`, such as `stale-epoch` or `ceiling-exceeded` |

Every attribute value comes from a closed set. No metric carries a machine name, an
identifier, a path or an error text; read a machine's own state with `machines inspect`.
The daemon exports no metrics; its state is `shikigami-machine status`.

## Exit statuses

`shikigami-machine`:

| Status | Meaning |
| --- | --- |
| 0 | `enroll` claimed the offer; `run` was stopped by SIGINT or SIGTERM; `status` or `check-policy` succeeded |
| 1 | `check-policy` refused the approvals file |
| 2 | Usage error, no command given, or an approvals file that is refused: no `machine` section, invalid, or `SystemdProcess` without `machines.daemon.processImage` |
| 3 | `reload` found no running daemon, or the daemon did not report the new policy within 10 seconds |
| 4 | Configuration refused: a missing `machines.daemon`, a forbidden key, an unsafe or incomplete state directory, or a gateway fingerprint that differs from the one pinned at enrollment; `status` found no identity or an unreadable `status.json` |
| 10 | The gateway answered that this machine is revoked |
| 11 | The gateway knows no machine with this key |
| 12 | `enroll` was refused, or the code is malformed |
| 13 | The ledger or a launch record is corrupt, or the ledger is held by another daemon or cannot be written; `status` found a corrupt ledger record |
| 14 | `containment` found a check unmet, or `run` found one under a `SystemdProcess` policy |

`shikigami-machine-gateway` exits 4 for a configuration refusal, such as a missing
`machines.gateway` or an unreadable certificate.

`shikigami-machine-admin machines`: `offer`, `approve`, `revoke` and `relocate` exit 2
when the registry refuses, naming the refusal. `list` and `inspect` exit 1 when the
registry is unavailable or the machine is unknown, and `inspect --fail-when-disconnected`
exits 2 as described in section 7.


## Log events

Both processes log JSON lines to standard error. No log carries key bytes, nonces,
signatures, enrollment codes, code digests or certificate material.

| Event | Process | Carries |
| --- | --- | --- |
| `machine.gateway.started` | gateway | port, instance |
| `machine.gateway.enrollment.claimed` | gateway | machine name |
| `machine.gateway.session.opened` | gateway | machine, session, the superseded session |
| `machine.gateway.session.refused` | gateway | class: `capacity`, `hello`, `proof`, `enrollment`, `enrollment-without-code`, `pending-approval`, `unknown-key`, `revoked`, `registry` |
| `machine.gateway.session.heartbeat-missed` | gateway | machine, session |
| `machine.gateway.session.unexpected-fence`, `machine.gateway.session.receipt-before-fences` | gateway | machine, session; the daemon applied a fence that `Welcome` did not send, or sent a receipt before applying every fence, and the session is closed |
| `machine.gateway.session.closed` | gateway | machine, session, reason: `superseded`, `revoked`, `heartbeat-missed`, `daemon-closed`, `gateway-stopping` |
| `machine.gateway.stopped` | gateway | the number of sessions closed |
| `machine.relay.delivered`, `machine.relay.settled` | gateway | machine, command, and a settlement's state |
| `machine.relay.published` | gateway | command, and what its publication recorded |
| `machine.relay.effect.recorded` | gateway | command whose replacement, commit or refusal settled the effect a worker reserved for it |
| `machine.relay.effect.mismatch` | gateway | command whose receipt does not answer its reservation; the command settles, the effect stays unsettled, and the workspace admits no other effect |
| `machine.relay.publication.failed` | gateway | command, and why it is tried again every `gateway_fallback_seconds` |
| `machine.relay.delivery.unavailable`, `machine.relay.publication.unavailable` | gateway | the store's refusal; nothing is delivered or published until it reads again |
| `machine.relay.fence.sent` | gateway | machine, session, workspace, the epoch fenced below; a fence recorded while the machine was connected, sent before any further command |
| `machine.relay.fence.applied` | gateway | machine, session, workspace, the epoch fenced below; the fence is recorded applied and no later `Welcome` sends it |
| `machine.relay.fence.unrecorded` | gateway | machine, session, the store's refusal; the next `Welcome` sends the fence again |
| `machine.daemon.enrolled` | daemon | machine |
| `machine.daemon.started`, `machine.daemon.stopped` | daemon | machine |
| `machine.daemon.session.opened`, `machine.daemon.session.closed` | daemon | machine, session |
| `machine.daemon.session.refused` | daemon | class: `pending-approval`, `not-accepted`, `revoked`, `unknown-key` |
| `machine.daemon.session.superseded` | daemon | machine; another daemon holds this identity |
| `machine.daemon.session.failed`, `machine.daemon.session.reconnecting` | daemon | the reason, and the delay before the next attempt |
| `machine.policy.loaded` | daemon | the policy revision |
| `machine.policy.reloaded` | daemon | the previous and the new revision |
| `machine.policy.reload-refused` | daemon | the kept revision and the reason: `no-machine-section` or `approvals-invalid` |
| `machine.command.admitted` | daemon | `operation.class` |
| `machine.command.refused` | daemon | `refusal.kind`, `operation.class` |
| `machine.command.duplicate` | daemon | `operation.class`; a redelivered command still in progress |
| `machine.fence.applied` | daemon | the epoch |
| `machine.ledger.corrupt` | daemon | the path of the record it cannot read |
| `machine.ledger.error` | daemon | `kind`: `busy`, `unavailable`, `full` or `record-too-large` |
| `machine.host.receipt_retained`, `machine.host.receipt_sent` | daemon | command, `operation.class`, the outcome's kind |
| `machine.host.refused` | daemon | command, `operation.class`, refusal |
| `machine.host.resent`, `machine.host.recovered` | daemon | how many receipts were resent, or commands recovered at start |
| `machine.host.containment_unavailable` | daemon | the failed `check` |
| `machine.host.record_corrupt` | daemon | the path of a launch record it cannot read; the daemon stops |
| `machine.host.contained.unresolved` | daemon | the step that left a contained operation unresolved, and the error's kind |

Command and policy events never carry the approvals path, a checkout path or any
command content.

`machine.relay.delivery.unavailable` repeating for one machine usually means the
gateway cannot read a queued command, for example because it is older than the
central runtime that enqueued it. Run the gateway built with the central runtime.

`machine.daemon.session.superseded` means another daemon holds the same identity,
copied to another state directory or computer. Stop one of them.

`machine.ledger.corrupt` stops the daemon, and it refuses to start until the record is
dealt with. Move the state directory aside to inspect it; the daemon never deletes a
record it cannot read.


## What the daemon refuses

The daemon role refuses three families of keys:

- `database.connection_string`
- every key under `kafka.`
- every key under `credentials.providers.`

Its configuration file must not set them. Its environment must hold none of these
variables:

- `PG_CONNECTION_STRING`
- `SHIKIGAMI_KAFKA_BROKER`, `SHIKIGAMI_KAFKA_ACTIVITY_TOPIC`,
  `SHIKIGAMI_KAFKA_EVENTS_TOPIC`, `SHIKIGAMI_KAFKA_STREAM_GROUP`,
  `SHIKIGAMI_KAFKA_EVENTS_GROUP`, `SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS` and
  `SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE`
- `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `TYPESAFE_API_KEY`

A supplied forbidden key stops every command, `--check-config` included, with exit
status 4. The message names the key, and the variable when the environment supplied
it:

```text
shikigami-machine: database.connection_string (from PG_CONNECTION_STRING) is forbidden for this process: it holds no central credential; remove it from its configuration and environment
```
