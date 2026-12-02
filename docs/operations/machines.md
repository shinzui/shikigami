# Enroll and run machines

An enrolled machine is a second computer, such as a laptop or a build server, that
joins a deployment through the `shikigami-machine` daemon. The daemon connects
outbound to `shikigami-machine-gateway`, so the machine needs no open port. The
machine proves its key at every session
([ADR 0137](../adr/0137-machines-prove-an-ed25519-key-per-session-over-a-pinned-gateway-certificate.md)),
and the daemon holds no central credential
([ADR 0138](../adr/0138-the-machine-daemon-is-a-thin-executor-that-holds-no-central-credential.md)).

In this delivery a machine has an identity, a session and a local policy:

- It can be offered, enrolled, approved, connected and revoked.
- Its daemon admits or refuses each command against the machine's approvals file
  ([ADR 0139](../adr/0139-a-machine-admits-a-command-only-within-the-intersection-of-its-binding-and-its-approvals-file.md))
  and records every decision in a ledger under its state directory.
- It executes nothing yet: admitted commands wait for the workspace host. Later
  children of
  [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)
  add workspace operations and the central relay.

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


## 3. Offer, enroll and approve

On the central host, offer a name. The code is printed once and only its digest is
stored. The offer expires after 15 minutes unless `--expires-minutes` (1 to 1440)
says otherwise.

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

Distributions have no Nix package yet. Build the daemon on the machine from a
checkout:

```bash
cabal install machine-distribution:exe:shikigami-machine
# or
cabal build machine-distribution:exe:shikigami-machine && cabal list-bin shikigami-machine
```

The daemon links neither `shikigami-workers` nor `shikigami-server`.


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


## Exit statuses

`shikigami-machine`:

| Status | Meaning |
| --- | --- |
| 0 | `enroll` claimed the offer; `run` was stopped by SIGINT or SIGTERM |
| 2 | Usage error, no command given, or an approvals file that is refused: no `machine` section, or invalid |
| 3 | `reload` found no running daemon, or the daemon did not report the new policy within 10 seconds |
| 4 | Configuration refused: a missing `machines.daemon`, a forbidden key, an unsafe or incomplete state directory, or a gateway fingerprint that differs from the one pinned at enrollment |
| 10 | The gateway answered that this machine is revoked |
| 11 | The gateway knows no machine with this key |
| 12 | `enroll` was refused, or the code is malformed |
| 13 | The ledger is corrupt, held by another daemon, or cannot be written |

`shikigami-machine-gateway` exits 4 for a configuration refusal, such as a missing
`machines.gateway` or an unreadable certificate.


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
| `machine.gateway.session.closed` | gateway | machine, session, reason: `superseded`, `revoked`, `heartbeat-missed`, `daemon-closed`, `gateway-stopping` |
| `machine.gateway.stopped` | gateway | the number of sessions closed |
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

Command and policy events never carry the approvals path, a checkout path or any
command content.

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
