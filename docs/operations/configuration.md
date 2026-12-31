# Configuring Shikigami

Every Shikigami executable that consumes application settings — the HTTP server, the four
worker roles, the two one-off commands, and the administrative commands — is configured the same way, from one
declaration. This document is the
operator-facing description of that surface. It is owned by
`docs/plans/37-adopt-settei-configuration-across-shikigami-binaries.md`.

The authoritative source is the declaration itself, in
`shikigami-core/src/Shikigami/App/Config.hs`. Every `AppConfig` consumer can print it:

```bash
$ shikigami-worker --describe-config
```

If this document and that output ever disagree, the output is right.

`shikigami-openapi` has no configuration parser. `shikigami api` has its own health, agent-catalog and run command parser,
including `--server`, `--token` and `SHIKIGAMI_API_TOKEN`; it does not consume `AppConfig`. The migration executable
`shikigami-migrate` reads `DATABASE_URL` itself. See
[The two exceptions](#the-two-exceptions) below.


## Where values come from

Sources are resolved from lowest precedence to highest. A later source wins, and the
earlier candidate stays visible in `--explain-config` rather than disappearing.

1. **Declared defaults.** Many settings have development defaults. Optional
   endpoints and credentials may be absent; role-specific and conditional
   requirements must still be supplied before the process starts.
2. **`--config PATH`**, once per file, in the order the options appear. Files are YAML.
3. **Environment variables**, but only the ones explicitly bound below. A variable that
   is not in that table does nothing, however plausible its name.
4. **Named flags** such as `--broker` or `--agents`. These are not
   separate parsers: each one sets a declared key, so `--broker HOST:PORT` and
   `--set kafka.broker=HOST:PORT` are the same thing.
5. **`--set KEY=VALUE`**, once per override, in the order the options appear.

Files sit below the environment so a deployment can override a checked-in file without
editing it. Both sit below the command line so that a flag typed during an incident wins.

Three rules follow from this and are worth stating outright. A key that no source supplies
takes its declared default. A key that more than one source supplies takes the value from
the highest one. And a key that the *highest* source supplies badly is fatal — resolution
never quietly falls back to a lower candidate, because starting on a port nobody chose is
worse than not starting.

**Unknown keys are rejected.** A misspelled key in a configuration file is
indistinguishable at runtime from a key that was never set, so it fails the process
instead of being warned about and ignored.


## Asking a binary what it accepts

Five options are available on every configurable executable. All five complete before the
process opens a database connection, binds a socket, joins a consumer group, or registers
a worker — so they are safe to run anywhere, including in a container with nothing mounted.

| Option | What it does |
|---|---|
| `--describe-config` | Print the complete accepted schema as text. Loads no source. |
| `--describe-config-json` | The same schema as JSON. |
| `--explain-config` | Print every resolved value, where it came from, and what it shadowed. |
| `--explain-config-json` | The same report as JSON. |
| `--check-config` | Resolve, validate, and exit. Prints `configuration valid`. |

```bash
$ shikigami-worker --check-config --config /etc/shikigami/worker.yaml
configuration valid
```

```bash
$ shikigami-server --explain-config --port 9000
agents.directory = agents
  from default rule agents-directory
database.connection_string = <redacted>
  from environment variable PG_CONNECTION_STRING
http.host = 127.0.0.1
  from default rule loopback
http.port = "9000"
  from command-line option --port
...
```


## Exit codes

| Code | Meaning |
|---|---|
| `0` | Success, including every diagnostic mode. |
| `2` | Command-line usage error — an unknown flag, a missing argument. |
| `3` | A source could not be read or parsed: a missing file, unreadable bytes, invalid YAML. |
| `4` | Configuration is invalid: a value that would not decode, an unknown key, or a key this binary requires that nothing supplied. |

```bash
$ shikigami-server --set http.port=not-a-port
http.port: expected a TCP port between 1 and 65535 from command-line option --set http.port occurrence 1, rejected "not-a-port"
$ echo $?
4
```

Note what that message does *not* contain: for a secret setting, the rejected value is
redacted rather than echoed.


## The settings

Keys are hierarchical and dotted. In a YAML file, `kafka.broker` is written as `broker`
nested under `kafka`.

| Key | Default | Environment variable | What it is |
|---|---|---|---|
| `database.connection_string` | *(none — secret)* | `PG_CONNECTION_STRING` | PostgreSQL connection string, libpq URI or key/value form. |
| `agents.directory` | `agents` | `SHIKIGAMI_AGENTS_DIRECTORY` | Directory holding the `.dhall` agent manifests. |
| `agents.strict` | `false` | `SHIKIGAMI_AGENTS_STRICT` | Refuse to start when any agent manifest fails to load, or when a scheduled agent's declared cron does not parse. Every offender is reported before the refusal, so one restart shows them all. Off reports the same lines and starts anyway. |
| `directory.mode` | `disabled` | `SHIKIGAMI_DIRECTORY_MODE` | Principal lifecycle source. `disabled` preserves compatibility and permits work without attribution; `file` enables fail-closed lifecycle enforcement; any other lowercase name selects a live source a composed pack registers, such as `meibo` in the Kikan distribution. A stock executable refuses a name it was not composed with. |
| `directory.file.path` | *(required in file mode)* | `SHIKIGAMI_DIRECTORY_FILE_PATH` | Path to a JSON array containing the Meibo principal projection. Ignored unless `directory.mode` is `file`. |
| `directory.refresh_interval_seconds` | `5` when configured | `SHIKIGAMI_DIRECTORY_REFRESH_INTERVAL_SECONDS` | Seconds between attempts to atomically refresh the principal snapshot. |
| `directory.max_snapshot_age_seconds` | none in file mode; `60` for a registered source | `SHIKIGAMI_DIRECTORY_MAX_SNAPSHOT_AGE_SECONDS` | Freshness bound: a snapshot read longer ago than this admits no new work until a refresh succeeds. Must exceed the refresh interval ([ADR-0142](../adr/0142-a-directory-snapshot-admits-work-only-within-its-freshness-bound-and-a-live-source-is-a-binding.md)). |
| `scheduler.catch_up` | `skip_missed` | `SHIKIGAMI_SCHEDULER_CATCH_UP` | What the scheduler does about cron minutes that passed while it was down. `skip_missed` arms the first tick after now, so waking a day late produces one run. `fire_all` arms from the tick that just fired, replaying every missed minute — the pre-policy behavior. |
| `worker.run_timeout_seconds` | `300` | `SHIKIGAMI_RUN_TIMEOUT_SECONDS` | Maximum duration of one synchronous external behavior attempt. |
| `approval.require` | *(empty)* | `SHIKIGAMI_APPROVAL_REQUIRE` | Comma-separated unique sink kinds requiring human approval: `KawaDigest`, `KizashiSignal`, `ReiAction`, `DanwaConversation`, or `ChannelEgress`. Surrounding whitespace is ignored; empty preserves ordinary sink auto-approval. |
| `approval.channel` | *(the composition's preferred channel, else `local-inbox`)* | `SHIKIGAMI_APPROVAL_CHANNEL` | Human approval notification channel, by name: `local-inbox`, or a channel a composed pack registers. The Kikan distribution registers `danwa` (its preferred channel) and `kizashi`; an executable refuses to start on a channel it does not compose. Explicit Flow acknowledgements always use this channel even when `approval.require` is empty. |
| `approval.deadline_seconds` | `900` | `SHIKIGAMI_APPROVAL_DEADLINE_SECONDS` | Maximum duration an approval or flow acknowledgement may remain open. |
| `approval.require_outputs` | *(empty)* | `SHIKIGAMI_APPROVAL_REQUIRE_OUTPUTS` | Comma-separated output kinds (such as `local.report`) whose delivery waits for an approval. |
| `outputs.default` | `composition` | `SHIKIGAMI_OUTPUTS_DEFAULT` | The worker's output for a declaration that lists none: `composition` takes the output a composed pack prefers (the Kikan distribution prefers `kawa.digest`; the stock worker has none, so the result stays in the journal), `none` keeps the result in the journal, and a registered kind (such as `kawa.digest`) names it. |
| `practice_review.attention_recipients` | *(empty; fail closed)* | `SHIKIGAMI_PRACTICE_REVIEW_ATTENTION_RECIPIENTS` | Owned by the practice-review flow pack, so only an executable composed with it (`kikan-shikigami-*`) accepts the key; a stock executable refuses it as unknown. Comma-separated semantic-owner to Kizashi `recipient_...` mappings. Joint-owner keys are sorted and joined with `+`; duplicate canonical keys and invalid recipients refuse startup. |
| `kafka.broker` | `127.0.0.1:9092` | `SHIKIGAMI_KAFKA_BROKER` | Bootstrap broker, `HOST:PORT`. |
| `kafka.activity.topic` | `activity.v1` | `SHIKIGAMI_KAFKA_ACTIVITY_TOPIC` | Topic carrying `activity.v1` envelopes. |
| `kafka.events.topic` | `danwa.message-addressed.v1` | `SHIKIGAMI_KAFKA_EVENTS_TOPIC` | Topic carrying public integration events. |
| `kafka.groups.stream` | `shikigami-stream` | `SHIKIGAMI_KAFKA_STREAM_GROUP` | Consumer group of the activity-stream consumer. |
| `kafka.groups.events` | `shikigami-events` | `SHIKIGAMI_KAFKA_EVENTS_GROUP` | Consumer group of the integration-event consumer. |
| `kafka.dead_letter.queue` | `shikigami_stream_dead_letters` | `SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE` | PGMQ queue that stores poison Kafka records before their offsets advance. Queue names are non-empty, at most 47 characters, and contain only lowercase letters, digits, and underscores. |
| `kafka.include_agent_actors` | `false` | `SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS` | Whether the stream consumer matches agent-produced activities. Leaving it off is the feedback guard that stops an agent triggering itself. |
| `http.host` | `127.0.0.1` | `SHIKIGAMI_HTTP_HOST` | Interface the API binds. `*` binds every interface. |
| `http.port` | `8080` | `SHIKIGAMI_HTTP_PORT` | Port the API binds. Must be 1–65535; checked at resolution, not at bind. |
| `health.port` | per role — see below | `SHIKIGAMI_HEALTH_PORT` | Port the probe listener binds on a worker-role process. Must be 1–65535; checked at resolution, not at bind. |
| `behavior.provider` | `stub` | `SHIKIGAMI_BEHAVIOR_PROVIDER` | Which model runs a `Skill` behavior: `stub` calls no model; `anthropic`, `openai` and `openai-responses` select matching HTTP APIs; `claude-code` and `codex` use the operator's own CLI login, under `trust.tier=local-operator` only ([guide](../user/local-operator.md#a-worker-on-your-login)). |
| `behavior.model` | `claude-sonnet-4-6` for Anthropic; required for OpenAI | `SHIKIGAMI_BEHAVIOR_MODEL` | Exact Baikai catalog id matching the selected API/vendor. With `claude-code` or `codex`, any model name the CLI accepts; without one the CLI uses its default. |
| `behavior.executable` | `claude` or `codex` | `SHIKIGAMI_BEHAVIOR_EXECUTABLE` | The CLI that `claude-code` or `codex` runs. |
| `behavior.options.timeout_ms` | *(none; see meaning)* | `SHIKIGAMI_BEHAVIOR_OPTIONS_TIMEOUT_MS` | Deadline for one model call, in milliseconds (1–86400000). A worker using `claude-code` or `codex` defaults to `worker.run_timeout_seconds` minus 30 seconds and refuses a larger value. |
| `credentials.providers.anthropic.api_key` | *(none — secret)* | `ANTHROPIC_API_KEY` | Anthropic API key. **Required** when the provider is `anthropic`, unused otherwise. |
| `credentials.providers.openai.api_key` | *(none — secret)* | `OPENAI_API_KEY` | Required only for `openai` and `openai-responses`. |
| `behavior.base_url` | catalog endpoint | `SHIKIGAMI_BEHAVIOR_BASE_URL` | Optional credential-free HTTP(S) endpoint override. |
| `trust.tier` | `contained` | `SHIKIGAMI_TRUST_TIER` | Who decides a run's actions: `contained` keeps each executable's configured authority; `multi-tenant` additionally requires an authority (`authorization.actions.mode` other than `disabled`, such as `kikan` under the Kikan distribution) in the worker; `local-operator` makes the operator the authority in the two one-off commands, and lets a worker use that person's coding agents and CLI login ([ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)). |
| `trust.local_operator.approvals_file` | `$XDG_CONFIG_HOME/shikigami/local-operator.dhall` | `SHIKIGAMI_TRUST_LOCAL_OPERATOR_APPROVALS_FILE` | The explicit local-operator approvals file (`schema/LocalOperator.dhall`); a missing file is empty. |
| `trust.local_operator.state_dir` | `$XDG_STATE_HOME/shikigami` | `SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR` | Where confirmed local-operator grants are stored, outside every workspace. |
| `trust.local_operator.approval_deadline_seconds` | `86400` | `SHIKIGAMI_TRUST_LOCAL_OPERATOR_APPROVAL_DEADLINE_SECONDS` | How long a local-operator run's approval ask waits for the operator (1-86400). A person answers a playbook's human gate at their own pace; `approval.deadline_seconds` still bounds the other tiers' approvals and acknowledgements. |
| `authorization.actions.mode` | `disabled` | `SHIKIGAMI_ACTION_AUTHORIZATION_MODE` | `disabled` authorizes no protected external action. Any other value names an authority a composed pack registers; `kikan` is registered by the Kikan distribution, whose binding owns the `authorization.actions.kikan_en.*`, `shomei.*`, `en.*` and `caller_id` keys ([Per-action authorization operations](action-authorization.md)). A stock executable refuses those keys and a mode it does not compose. |
| `delegation.default_budget` | `16` | `SHIKIGAMI_DELEGATION_DEFAULT_BUDGET` | Root-run descendant budget when the declaration supplies none (0–1000). |
| `conversation.idle_timeout_seconds` | `1800` | `SHIKIGAMI_CONVERSATION_IDLE_TIMEOUT_SECONDS` | End a rotating conversation epoch after this idle wait. |
| `http.request_max_bytes` | `8388608` | `SHIKIGAMI_HTTP_REQUEST_MAX_BYTES` | Encoded outbound sink request limit in bytes (1024–67108864). |
| `http.response_max_bytes` | `8388608` | `SHIKIGAMI_HTTP_RESPONSE_MAX_BYTES` | Outbound sink response limit in bytes (1024–67108864). |

### Machines pack settings

The machine pack (`packs/machine-pack`, [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md))
owns these keys, so only an executable composed with it accepts them: the machine
distribution's `shikigami-machine-gateway`, `shikigami-machine` and `shikigami-machine-admin`,
and the Kikan distribution's `kikan-shikigami-*`. A stock executable refuses them as unknown.
[Enroll and run machines](machines.md) shows them in use.

| Key | Default | Environment | Meaning |
|---|---|---|---|
| `machines.gateway` | *(required by the gateway)* | `SHIKIGAMI_MACHINES_GATEWAY` | A JSON object: `certificate` and `privateKey` (absolute paths), and optional `bind` (`0.0.0.0`), `port` (`8443`), `heartbeatSeconds` (`30`, 5–300) and `maxSessions` (`256`, 1–1024). Unknown fields are refused. |
| `machines.daemon` | *(required by `enroll`, `run`, `reload` and `status`)* | `SHIKIGAMI_MACHINES_DAEMON` | A JSON object: `stateDirectory` (absolute, mode 0700), `gatewayHost` and `gatewayFingerprint` (the gateway certificate's SHA-256), and optional `approvals` (an absolute path; the local-operator default otherwise), `gatewayPort` (`8443`) and `processImage` (required by a `SystemdProcess` approvals file). Unknown fields are refused. |
| `machines.relay.wait_seconds` | `120` | `SHIKIGAMI_MACHINES_RELAY_WAIT_SECONDS` | How long a remote workspace tool, or provisioning, waits for a machine's receipt (1–3600). A timeout leaves the execution uncertain, never failed. |
| `machines.relay.command_seconds` | `900` | `SHIKIGAMI_MACHINES_RELAY_COMMAND_SECONDS` | A machine command's deadline after it is issued (1–86400). |
| `machines.relay.gateway_fallback_seconds` | `5` | `SHIKIGAMI_MACHINES_RELAY_GATEWAY_FALLBACK_SECONDS` | How often the gateway delivers and publishes when no notification arrives (5–60). |
| `machines.relay.adapter_fallback_seconds` | `2` | `SHIKIGAMI_MACHINES_RELAY_ADAPTER_FALLBACK_SECONDS` | How often a waiting remote tool re-reads its command when no notification arrives (2–60). |

### Kikan service settings

The Kikan binding (`packs/kikan-shikigami-binding`) owns the endpoints and credentials of
its outputs and approval channel, and the Danwa pack (`packs/danwa-pack`) owns the
`sinks.danwa` keys. They keep the keys and variables they had as kernel settings. Only an
executable composed with the pack that owns a key accepts it, as the `kikan-shikigami-*`
executables do; a stock executable refuses it as unknown.

| Key | Default | Environment | Meaning |
|---|---|---|---|
| `sinks.kawa.base_url` | `http://localhost:8088` | `SHIKIGAMI_SINKS_KAWA_BASE_URL` | Base URL of the kawa ingest doorway. |
| `sinks.kawa.source_segment` | `shinzui/shikigami` | `SHIKIGAMI_SINKS_KAWA_SOURCE_SEGMENT` | Source segment kawa attributes ingested activity to. |
| `sinks.kizashi.base_url` | `http://localhost:8089` | `SHIKIGAMI_SINKS_KIZASHI_BASE_URL` | Base URL of the kizashi signal service. |
| `sinks.kizashi.default_recipient` | `recipient_default` | `SHIKIGAMI_SINKS_KIZASHI_DEFAULT_RECIPIENT` | Recipient used when a declared signal names none. Exact C13 target ids cannot contain `:` or `#`. |
| `sinks.kanmon.base_url` | `http://localhost:8090` | `SHIKIGAMI_SINKS_KANMON_BASE_URL` | Base URL of Kanmon's guarded channel-action service. |
| `sinks.danwa.base_url` | `http://localhost:8080` | `SHIKIGAMI_SINKS_DANWA_BASE_URL` | Base URL of the danwa conversation server. |
| `sinks.danwa.agent_participant` | `part_shikigami` | `SHIKIGAMI_SINKS_DANWA_AGENT_PARTICIPANT` | Danwa participant id Shikigami speaks as when the output names no author, such as in a thread it opens. A reply to a mention comes from the mentioned participant instead. The default is a placeholder: a message sent as it fails, naming this key. |
| `sinks.danwa.peers` | *(none)* | `SHIKIGAMI_SINKS_DANWA_PEERS` | The agents of this deployment that take part in Danwa conversations, as a JSON object: `agents` maps each name to its `participant` and the names it `mayAddress`, and `wakeLimit` (1–100, default 6) is how often they may wake each other after one message from a person. Set it for the worker and the event consumer. Unset means agents are matched on event type and no reply wakes another agent. See [Agents in Danwa threads](../user/danwa-agents.md#let-agents-ask-each-other). |
| `sinks.rei.base_url` | *(none)* | `SHIKIGAMI_SINKS_REI_BASE_URL` | Base URL of a rei ingestion endpoint. The one service URL with no default, because rei has no HTTP surface yet; unset means `rei.action` outputs fail visibly instead of silently. |
| `credentials.sinks.kawa.token` | *(none — secret)* | `SHIKIGAMI_KAWA_TOKEN` | Optional bearer token sent only to the configured kawa host. |
| `credentials.sinks.kizashi.token` | *(none — secret)* | `SHIKIGAMI_KIZASHI_TOKEN` | Optional bearer token sent only to the configured kizashi host. |
| `credentials.sinks.kanmon.token` | *(none — secret)* | `SHIKIGAMI_KANMON_TOKEN` | Optional bearer token authenticating Shikigami to Kanmon; it is not a provider credential. |
| `credentials.sinks.danwa.token` | *(none — secret)* | `SHIKIGAMI_DANWA_TOKEN` | Optional bearer token sent only to the configured danwa host. |

The binding also registers the `meibo` directory source. Its settings are optional to
the loader and all three are required when `directory.mode` is `meibo`:

| Key | Default | Environment | Meaning |
|---|---|---|---|
| `directory.meibo.base_url` | *(none)* | `SHIKIGAMI_DIRECTORY_MEIBO_BASE_URL` | Base URL of Meibo's HTTP API. |
| `directory.meibo.shomei.base_url` | *(none)* | `SHIKIGAMI_DIRECTORY_MEIBO_SHOMEI_BASE_URL` | Base URL of the Shōmei issuer; the token comes from its `/oauth/token`. |
| `directory.meibo.credentials_file` | *(none)* | `SHIKIGAMI_DIRECTORY_MEIBO_CREDENTIALS_FILE` | Path to an owner-only file of `key: value` lines with the `client_id` and `client_secret` of a Shōmei service account granted `meibo:read`. Only the first word of each value is used, so Shōmei's own registration output, which follows the secret with a note, works as is. The file is read at every token request; replace it to rotate the credential without a restart. |

The duration settings are whole seconds in the range 1–86400. The upper bound keeps
conversion to the microsecond timeout representation safe on the 64-bit platforms
supported by the deployment flake. `worker.run_timeout_seconds` bounds each synchronous
provider or program attempt; it does not time an entire durable workflow or a suspended
approval. The resume worker derives its workflow-instance lease as the run timeout plus a
30-second scheduling/database margin. Queue delivery visibility is a separate 10/30-second
heartbeat policy and is not configured by these settings.

In file mode, the directory file is a JSON array. Each object must contain
`principal_id`, `handle`, and `lifecycle`; additional Meibo fields are ignored. Principal ids
must begin with `agent_`, handles must be non-empty, and both ids and case-normalized handles
must be unique. The accepted lifecycle spellings are `active`, `paused`, and `deactivated`.

```json
[
  {
    "principal_id": "agent_01h000000000000000heartbeat",
    "handle": "heartbeat",
    "lifecycle": "active"
  }
]
```

Configured startup requires one valid snapshot. Later refreshes are all-or-nothing: an
unreadable, malformed, or duplicate-filled candidate is rejected and the last valid snapshot
continues serving checks. A configured process that has never loaded a valid snapshot fails
closed. Disabled mode is explicit compatibility behavior, not a directory outage.

Every schedule, Kafka trigger, run-queue drain, sink enqueue, and sink publication consults
only this cached snapshot; none performs file or Meibo IO on its hot path. `paused` and
`deactivated` both refuse new effects. Trigger and drain refusals are written to
`shikigami.run_skips`; sink enqueue refusals are journaled without an outbox row, and a pause
observed after enqueue becomes a terminal non-send delivery receipt. Changing the file back
to `active` resumes newly admitted work after the next successful refresh without a process
restart.

A configured snapshot older than `directory.max_snapshot_age_seconds` refuses new work at
every one of those boundaries, with the reason `directory snapshot is stale`, until a
refresh succeeds. The stale snapshot is kept for inspection. File mode has no bound unless
one is set.

In `meibo` mode (Kikan distribution only) each refresh requests a `meibo:read` token from
Shōmei with HTTP Basic client authentication, caches it until 30 seconds before it expires,
and lists every principal through `GET /v1/principals`, following the cursor to the last
page. Principals of kind `agent` form the snapshot; other kinds are ignored. A failed or
malformed page, a broken cursor chain or an unknown agent lifecycle fails the whole
refresh, so a partial listing is never published. The snapshot's revision is
`<datastore_id>@<newest source_position>` and advances whenever a listed principal changes.

Use `shikigami admin directory check --principal agent_…` (or `kikan-shikigami directory check`
for `meibo` mode) to load the configured directory once and print its size, version,
revision and the admission decision; `--watch` prints each change. Use
`shikigami admin agents list` to inspect the joined manifest/principal view without PostgreSQL.
Use `shikigami admin agents sync` with `database.connection_string` configured to persist the load
report and fill or verify nullable principal ids on existing sink grants. Sync never invents a
grant and refuses to overwrite a conflicting principal id.

Environment bindings are explicit, one variable to one key. Nothing scans for a prefix, so
a typo is a variable that does nothing rather than a value landing on the wrong key.

Two variables keep an unprefixed spelling: `PG_CONNECTION_STRING`, which the dev shell
already exports, and `ANTHROPIC_API_KEY`, which is what the ecosystem calls that
credential. Binding the second one here is what keeps it flowing through Settei's
precedence and redaction instead of being read behind Settei's back by the client library.


## Choosing a model provider

`behavior.provider` is the conditional part of the surface. The Kikan-En authorization
settings belong to the Kikan distribution and are documented in
[Per-action authorization operations](action-authorization.md). The behavior provider's
default is a deliberate fiction. Left alone it selects the **stub**: a provider that loads
the skill, builds the same request a real model would get, and answers with a fixed
sentence. That is what makes the test suite deterministic and key-free — and it is also
what a misconfigured production worker would quietly do, which is why the stub is never
silent. Every process announces its provider on standard error before it does any work:

```text
[shikigami.behavior] model provider: STUB — no model will be called; set behavior.provider=anthropic to use a real model
[shikigami.behavior] model provider: anthropic model=claude-haiku-4-5 credential=present
```

The model id is also written into the kioku session row as `modelUsed`, so a run made by
the stub stays distinguishable from a real one long after the log has rotated.

Setting `behavior.provider: anthropic` makes `credentials.providers.anthropic.api_key`
required. There is no partially-configured state: a worker asked for a real provider
without a credential fails at configuration time, with the reserved exit code `4`, before
it drains a single job.

```text
$ shikigami-worker --check-config --set behavior.provider=anthropic
credentials.providers.anthropic.api_key: required value is missing
$ echo $?
4
```

`--describe-config` states the relationship rather than leaving it to be discovered:

```text
behavior.model [optional, conditional, public] ...
credentials.providers.anthropic.api_key [required, conditional, secret] ...
condition 1: behavior.provider -> behavior.model, credentials.providers.anthropic.api_key
```

`shikigami agent behavior` opens no database and joins no queue, so it is the cheapest way to
check a provider end to end:

```bash
$ shikigami agent behavior --config /run/secrets/anthropic.yaml \
    --agent agents/triage-note.dhall --payload '{"text":"the export button crashes"}'
```


## Which binary needs what

Every `AppConfig` consumer accepts every key, so one configuration file can serve a whole deployment.
What differs is which keys a binary refuses to start without. `--check-config` answers for
the binary you ran it on.

| Binary | Refuses to start without |
|---|---|
| `shikigami-worker` | `database.connection_string` |
| `shikigami-scheduler` | `database.connection_string` |
| `kikan-shikigami-consume-stream` | `database.connection_string` |
| `kikan-shikigami-consume-events` | `database.connection_string` |
| `shikigami agent run` | `database.connection_string` |
| `shikigami-server` | `database.connection_string` |
| `shikigami agent behavior` | nothing |
| `shikigami-machine-gateway` | `database.connection_string` and `machines.gateway` |
| `shikigami-machine` | `machines.daemon`, except for `containment` and `check-policy`. It refuses `database.connection_string`, every `kafka.*` key and every `credentials.providers.*` key ([ADR 0138](../adr/0138-the-machine-daemon-is-a-thin-executor-that-holds-no-central-credential.md)) |
| `shikigami` | nothing at the top level |

`shikigami-server` is on the database list because its readiness probe pings PostgreSQL. A
server started without a connection string could never report ready, so it would bind its
socket and then fail every probe forever; failing at configuration time with the key named
is the better outcome.

`shikigami` is deliberately absent from the database list: `shikigami admin agents validate` and
`shikigami admin agents render-lifecycle` read a manifest and never connect, so requiring a connection
string for the whole command line would break an offline command. `shikigami admin runs enqueue`
and `shikigami admin agents sync` ask for the value at the point they open the store, and fail with
exit code `4` and the same key name if it is missing.

```text
$ shikigami-worker
shikigami-worker: database.connection_string is required by this process but no source supplied it
```


## Health probe ports

Every worker-role process serves `GET /health/live` and `GET /health/ready` on its own
listener, answering the same contract and the same body shape the server answers on its
`http.port` listener. `shikigami-server` does **not** open a second socket, so `health.port`
does nothing on it.

`health.port` has no single default, because the four worker processes routinely run on one
host and a shared default would leave three of them unable to bind. Each role has its own:

| Binary | Default probe port |
|---|---|
| `shikigami-worker` | `8091` |
| `shikigami-scheduler` | `8092` |
| `kikan-shikigami-consume-stream` | `8093` |
| `kikan-shikigami-consume-events` | `8094` |
| `shikigami-machine-gateway` | `8095` |
| `shikigami-machine` | none — the machine daemon serves no probes |
| `shikigami-server` | none — probes are served on `http.port` |

Setting `health.port` overrides the role default. Because one declaration serves every
binary, setting it in a shared file gives every worker the *same* port, which is what the
per-role defaults exist to avoid — override it per process, not fleet-wide.

The listener binds the interface named by `http.host`, so the same setting decides whether a
development process stays on loopback or a deployed one is reachable by a probe from outside
its container.

`/health/live` reports whether this process's loops are still making progress; its failure
means restart the process. `/health/ready` reports whether PostgreSQL is reachable; its
failure means take the process out of load balancing but leave it running. Kafka and the
downstream HTTP sinks are deliberately **not** readiness dependencies: an outage there cannot
be repaired by restarting a pod, so making it readiness-critical would amplify one upstream
outage across the fleet.

```bash
$ curl -sS -o /dev/null -w '%{http_code}\n' localhost:8091/health/live
200
$ curl -sS localhost:8091/health/ready
{"check":"all","failingSince":null,"status":"ok"}
```

A failing probe names the check that failed and when it began failing, so a dashboard shows
one incident rather than a fresh one on every scrape:

```text
{"check":"postgres","failingSince":"2026-08-20T20:34:46.985935Z","status":"failed"}
```


## Named flags and the keys they set

The flags an operator already knew still work. Each is a command-line source for a
declared key, so it shows up in `--explain-config` with its spelling.

| Binary | Flag | Key |
|---|---|---|
| `shikigami-server` | `--host`, `--port` | `http.host`, `http.port` |
| `shikigami-worker` | `--agents` | `agents.directory` |
| `shikigami-scheduler` | `--agents` | `agents.directory` |
| `kikan-shikigami-consume-stream` | `--agents`, `--broker` | `agents.directory`, `kafka.broker` |
| | `--topic`, `--group` | `kafka.activity.topic`, `kafka.groups.stream` |
| | `--include-agent-actors` | `kafka.include_agent_actors` (sets it to `true`) |
| `kikan-shikigami-consume-events` | `--agents`, `--broker` | `agents.directory`, `kafka.broker` |
| | `--topic`, `--group` | `kafka.events.topic`, `kafka.groups.events` |

Note that `--topic` and `--group` mean different keys on the two consumers, because the
two consumers read different topics. That is why they are separate binaries.

Flags that are *not* configuration stay ordinary arguments, because they name what a single
invocation is about rather than how the deployment is set up: `kikan-shikigami stub-kawa`'s
`--port`, `--republish-topic` and `--broker`,
`shikigami agent behavior --agent` and `--payload`, `shikigami agent run --agent` and
`--from-activity`, and the file or agent arguments of `validate`, `render-lifecycle`,
`enqueue-run`, `resolve-approval`, and `kikan-shikigami publish-fixture` (whose `--broker` and
`--topic` are plain flags with the local defaults).

For `shikigami`, the configuration and diagnostic options are global and go *before* the
subcommand:

```bash
$ shikigami admin --config /etc/shikigami/admin.yaml runs enqueue heartbeat
$ shikigami admin --describe-config
```


## Configuration files

Files are YAML. `config/shikigami.example.yaml` in this repository is a complete example.

```yaml
database:
  connection_string: postgresql:///shikigami

agents:
  directory: /srv/shikigami/agents

worker:
  run_timeout_seconds: 300

approval:
  require: KawaDigest
  channel: danwa
  deadline_seconds: 900

kafka:
  broker: kafka.internal:9092
  activity:
    topic: activity.v1
  groups:
    stream: shikigami-stream
```

Pass one or several:

```bash
$ shikigami-worker --config /etc/shikigami/base.yaml --config /etc/shikigami/worker.yaml
```

Because unknown keys are rejected, a file may only contain keys from the table above. A
file is not per-binary: every `AppConfig` consumer accepts the whole surface, so one file works for all
of them.


## Secrets

`database.connection_string` is declared as a secret. That is a property of the
declaration, not of where the value came from, so it is redacted whatever supplied it:

- `--explain-config` prints `<redacted>` rather than the value, in text and in JSON.
- `--describe-config` never prints values at all.
- A decode failure names the key and the expected shape without echoing what was rejected.
- The resolved value has no `Show`, `Read`, or JSON instance in the code, so it cannot be
  logged or serialized by accident.

The test suite plants a unique token as the connection string, supplies it from a file,
from the environment, and from `--set` in turn, and asserts it appears in no rendering —
including the renderings produced by a *failing* resolution, which is where a raw value
most easily escapes. See `shikigami-core/test/Shikigami/AppConfigSpec.hs`.

A secret still reaches plaintext at exactly one place: `revealSecretText`, called where a
library demands the raw string. Grep for it to review every such point.


## The two exceptions

Two sets of environment variables are read by libraries rather than by this declaration,
because those libraries own the names and parse them themselves.

**OpenTelemetry (`OTEL_*`).** The OpenTelemetry SDK reads its standard variables —
`OTEL_EXPORTER_OTLP_ENDPOINT` and the rest — exactly as it does in every other service in
the fleet. Re-declaring them here would create a second, subtly different parser for names
an operator already knows, and would not stop the SDK reading them anyway. See
`shikigami-workers/src/Shikigami/Telemetry.hs`. A Shikigami-specific tracing *policy* would
be an ordinary setting; the standard variables stay SDK-owned.

**`DATABASE_URL`, for `shikigami-migrate` only.** The
`shikigami-core` test suite depends on `shikigami-migrations`' public `test-support`
sublibrary, so adding `shikigami-core` to the migration executable makes the two packages
mutually dependent, and cabal's solver rejects the project outright. The pg-migrate embedding
contract also leaves database configuration with the application while the library owns command
parsing and execution. `shikigami-migrate` therefore reads this one variable itself; see the
`migrate` recipe in `Justfile`. [ADR 0032](../adr/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md)
accepts this as the final boundary rather than pending Settei work.


## Adding a setting

New Shikigami application settings are declared in
`shikigami-core/src/Shikigami/App/Config.hs` and nowhere else.
Reading the environment directly, or writing a one-off parser, is not permitted — that is
the whole point of this plan. To add one:

1. Add a stable key next to the others, and a `Setting` with a description and a decoder.
   Use a bounded decoder for anything with a valid range, so `--check-config` catches a bad
   value rather than the code that later uses it.
2. Add a field to `AppConfig` named after the key, and a line to `appConfig` — `optional`
   for something a process can run without, `withDefault` otherwise. Every default carries
   a rule name and an explanation, which is what `--explain-config` prints.
3. Give every public setting a renderer, even a textual one where the renderer is `id`.
   Without it, `--explain-config` prints `<derived>` for a defaulted value, which tells an
   operator that a rule fired but not what it chose.
4. Use `secretSetting` for anything sensitive, and wrap the decoded value in `SecretText`.
   Do not derive `Show` or JSON for it.
5. Add an environment binding, spelled `SHIKIGAMI_` plus the key with dots and separators
   as underscores.
6. Extend the key list and the binding list in
   `shikigami-core/test/Shikigami/AppConfigSpec.hs`, and this document's table.

Only declare a setting something actually reads. A key that no code consults is a lie told
by `--describe-config`.

## Baikai response and foreground configuration

Response settings now support Anthropic Messages, OpenAI Chat Completions and OpenAI Responses. Matching API credentials are conditional; unsupported options fail before dispatch. Foreground launch settings use a separate `launch.*` resolver. Background CLI response promotion remains blocked on the released cancellation contract. See [the complete execution runbook](baikai-execution.md) and [field/support inventory](../evidence/baikai-execution/contracts.md).

## HTTP agent catalog

The server loads `agents.directory` at boot, honors `agents.strict`, and logs
`server.catalog.loaded` with loaded and failed counts. It consults the current
`directory.*` lifecycle snapshot for catalog reads and owns its refresh loop.
Configuration inspection modes return before manifests or the directory are opened.

## Inbound API authentication

`http.auth.mode` is `disabled` by default or `bearer`. In bearer mode,
`http.auth.token` is required and must contain at least sixteen characters;
`SHIKIGAMI_API_TOKEN` supplies it without placing it on the command line.
`http.auth.caller` defaults to `api-caller` and labels accepted requests. Tokens
are redacted from configuration diagnostics. Disabled authentication on a
non-loopback interface emits `server.auth.disabled` at warning level.

Every route under `/agents` requires the configured bearer credential. Health
probes remain public. The typed client accepts a global `--token TOKEN`, with
`SHIKIGAMI_API_TOKEN` through an explicit Settei environment binding; help never includes that value.
Authentication identifies a caller; this setting does not define per-agent
permissions. Credential rotation requires a server restart.

## Durable execution and coordination settings

`behavior.harness` (`SHIKIGAMI_BEHAVIOR_HARNESS`) is a checked JSON policy; agent
`harness` declarations may narrow it. See [durable execution](durable-execution.md)
for defaults, ranges, recovery and human permission semantics. The shared
`behavior.decisionModels` catalog also supplies immutable whole-assignment model
bindings selected by a declaration's `execution.defaultAlias` and
`execution.permittedAliases`; see [agent declarations](../user/writing-agents.md).
These are distinct from per-slot Flow `decisionModels` permissions.
HTTP catalog entries may set optional `base_url` and `cache_retention`
(`none`, `short`, `long`). These join the pinned model/options digest; omission
preserves existing bindings. Programs cannot override explicitly pinned retention.
Endpoint overrides still use the matching opaque provider credential and the
actual URL scheme for profile admission. See [decision model configuration](../shikumi-flow-decisions.md#configure-the-operator-catalog)
for validation, retention compatibility and retained-binding rules.

Root resource envelopes and continuing-worker scopes are supplied by trusted
admission APIs, rather than arbitrary process settings. The default operator host
has no real objective/checkpoint, process-supervisor or workspace fencing provider.
The file-only workspace host below does not supply those providers. See [worker operations](operator-cli.md) and
[the roadmap](../roadmap.md) for the owning delivery gates.


## Governed repository files

The worker's optional `workspaces` setting (`SHIKIGAMI_WORKSPACES`, JSON) installs
`workspace.edit` revision `1` for leaf Skills that explicitly request it through
`capabilityOverlays`. No workspace tools are installed by default. Existing
`workspace.read` observation semantics remain unchanged. The file host requires
an admitted execution resource root, a matching agent/principal grant and fresh
Kikan action authorization. The portable one-off command and conversations do
not acquire this durable file host.

This example is schematic: replace the commit and reviewed bundle digest with
identities for your approved source. `base` in a grant may pin an approved commit;
when omitted, the repository's immutable `defaultRevision` is used.

```json
{
  "storageRoot": "/private/agent-workspaces",
  "repositories": [{
    "identity": "mori://example/project",
    "source": "/operator/approved-project",
    "revisions": [{
      "base": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "instructionDigest": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }],
    "defaultRevision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "policyRevision": "reviewed-1",
    "readPaths": [""],
    "writePaths": ["src", "project.cabal"]
  }],
  "grants": [{
    "agent": "upgrade-worker",
    "principal": "agent_01h000000000000000triage",
    "repository": "mori://example/project"
  }]
}
```

Each path prefix admits itself and descendants; an empty prefix admits the
complete tree, while an empty list admits no path. Before listing a bundle
digest, review every regular `AGENTS.md` blob and its directory scope at the
approved commit, resolving explicit conflicts with governing restrictions.
`Workspace.Instructions.mkInstructionBundle` accepts the repository identity,
full commit, and complete `(relative path, exact UTF-8 text)` list; `bundleDigest`
returns the versioned identity used here. The trusted loader independently
checks the complete immutable tree at admission, so omitted or changed
instructions refuse before model dispatch. It limits instruction discovery to
64 files and 64 KiB and preserves the accepted bundle on resume.

Native file admission also requires ASCII tree paths with unambiguous case
spellings. File contents may be UTF-8. Reads and whole-file compare-and-replace
are bounded to 256 KiB; a missing expected hash means create only if absent,
and creation requires an existing directory. Git metadata, symlinks, hardlinks,
FIFOs, traversal and path substitution refuse. Repository path restrictions
are part of the retained policy identity: reusing a human revision label cannot
silently change pending work's policy. Retain the exact restriction set and
reviewed base while its pending operations still need it.

The entire setting is redacted from configuration diagnostics, including invalid
raw candidates. Local source paths are not model input. A private copy keeps
provider Git metadata outside the mutable files. Edit publication uses an OS
lock and independent receipts; uncertain effects require reconciliation and
never justify another writer. Omitting `process` selects this file-only host.
The explicit supervised host below adds validation and local commits; transfer
fences and cleanup remain Plan 96 gates. On
macOS, use Apple containers first for Linux qualification, as recorded in
[AGENTS.md](../../AGENTS.md).

See [workspace operations](workspaces.md) for the implemented process/Git
qualification adapters, native fixture commands, bounds and retained-evidence
recovery contracts.


### Supervised repository files, validation and local Git

Add an optional `process` object inside the same `workspaces` setting to select
`workspace.edit:3`, `workspace.exec:2`, `workspace.git:2` and the optional
`workspace.integrate:1` planner. Each Skill still needs to declare each requested
capability. New process assignments use `ascii-exact-transfer-v1`; accepted
file-only and process snapshots retain their original profiles and exact adapters.
The same peer-checked supervisor client supplies fencing to the objective
ownership provider. Session ownership, its objective receipt and a separate
conditional workspace admission must agree before successor effects. This installation adds no workflow labels: the
existing governed-workspace branch already freezes the selected descriptors.

The host runs on the qualified Linux/systemd/cgroup-v2 environment as a trusted
provisioner with permission to create its reserved Unix accounts and change
workspace ownership. It refuses native macOS before source allocation. Provision
an immutable execution root and the independent socket-activated supervisor
before assigning work. The supervisor's `workspace.supervisor` setting remains
separate; its allowed peer users must include this worker's kernel identity.
Validation services have a distinct unprivileged identity per workspace.

Example `process` object (replace image and compiled-property digests with the
reviewed production identities):

```json
{
  "socketPath": "/run/shikigami-workspace/supervisor.sock",
  "serverUser": 0,
  "requestSeconds": 5,
  "waitSeconds": 60,
  "identities": {"firstId": 64000, "lastId": 64999},
  "policies": {
    "mori://example/project": {
      "format": 1,
      "image": {
        "rootDirectory": "/var/lib/shikigami-images/reviewed-root",
        "rootIdentity": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        "environmentExecutable": "/bin/env",
        "deadlineExecutable": "/bin/shikigami-workspace-deadline",
        "collectorExecutable": "/opt/shikigami/bin/shikigami-workspace-collector"
      },
      "propertiesDigest": "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
      "rules": [{
        "rule": "validate",
        "executable": "/bin/validate",
        "arguments": [],
        "directory": "",
        "environment": {"HOME": "/scratch"},
        "timeoutSeconds": 30,
        "outputBytes": 32768
      }],
      "readPaths": [""],
      "writePaths": ["src", "project.cabal"]
    }
  }
}
```

`policies` must cover exactly the repository catalog, with read/write prefixes
matching each repository's reviewed restrictions. Unknown fields, invalid
identity ranges, duplicate rules and unbounded limits refuse configuration.
Use `Shikigami.Workspace.Systemd.systemdPropertiesIdentity` from the built workers
library to obtain the compiled containment-property digest. The complete policy,
including image, helpers, properties, command arguments, environment and path
restrictions, determines the retained workspace policy identity. Configuration
changes cannot reinterpret a retained command. Keep the admitted base and
instruction digest available while its operations need fresh authority.

Commands accept only a reviewed rule name, never caller-supplied argv or host
paths. The frozen `AGENTS.md` instructions should identify the approved validation
rules and commit conventions. Whole-tree Git capture needs complete read access;
every changed path needs write admission. A successful validation is a retained
normal exit with code zero. Neither a timeout nor requested cancellation proves
success. See [workspace operations](workspaces.md) for native qualification and
receipt recovery. The full native parent/child workflow gate passes fourteen cases; handoff and
integrated-revision qualification remain open in Plan 96.

## HTTP client configuration

The client resolves `server.base-url` and secret `http.auth.token` through its own
leaf Settei declaration. Source precedence is built-in `http://localhost:8080`,
ordered `--config` YAML files, explicitly bound `SHIKIGAMI_SERVER_URL` and
`SHIKIGAMI_API_TOKEN`, named `--server`/`--token` flags, then ordered `--set`
overrides. Unknown keys and malformed winning URLs fail; credentials in a URL
are refused. The client never reads an ambient value inside an HTTP action.

All five diagnostic modes work without a subcommand. Static `--describe-config`
and `--describe-config-json` avoid source IO. Effective explain/check modes load
sources, preserve origins and redact winning and shadowed tokens. Source failures
exit 3, resolution failures exit 4 and usage errors exit 2.

`runs request --stdin` and `runs request --payload -` read a JSON object up to
4 MiB. A literal `--payload` ignores stdin; omitted input remains `{}`. Invalid
input diagnostics never print payload content. Use a private environment or
configuration file for credentials. Version and native shell-completion actions
need no service connection. Nix installs Bash, Zsh and Fish completion files for all
eleven public command-line executables. See [ADR 72](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md).

## External objective tracker configuration

`objective_trackers` / `SHIKIGAMI_OBJECTIVE_TRACKERS` is explicit JSON configuration,
disabled by default. Each connection pins its ID, incarnation, provider revision,
endpoint and remote account, with a named `env:NAME` credential reference and
separate use/export grants. The poll interval is 1..86400 seconds and batch size
1..100. The worker also needs an objective local operator and current coordination
permission. Reconciliation has an additional explicit principal allowlist.

See [the complete Rei configuration example](objective-tracker-rei.md#configuration)
and [control admission/recovery](objective-trackers.md). Credentials are captured
opaquely at process boot; replacing an endpoint/account requires a new incarnation.
Existing `sinks.rei.base_url` remains the independent legacy ingestion protocol.
