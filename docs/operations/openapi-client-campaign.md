# Onboard Kikan OpenAPI TypeScript clients

The campaign inspects the published Git revision of each Kikan provider, looks
for an existing TypeScript client in Mori, and reports the evidence for each
decision. An eligible job creates a private repository under `shinzui` and
pins the provider's commit, schema path, and Git blob IDs. It tests the client
with an injected fetch before publishing its final commit and registering it
with Mori.

## Set up the operator environment

Use a persistent Shikigami checkout and a running, migrated Shikigami database.
Set `PG_CONNECTION_STRING` for Shikigami and `MORI_PG_CONNECTION_STRING` for
the Mori registry you intend to read and update. Keep credentials in your
normal operator configuration. Make sure Git can read the providers' published
default branches and that GitHub CLI is authenticated as `shinzui`. Git also
needs a credential helper for HTTPS pushes to new private repositories.

Build from the Shikigami checkout and add the binary directories to the
launcher path. Keep this path available to Shikigami's detached tool process.

```bash
cabal build exe:shikigami-agent-run exe:shikigami-local exe:openapi-client-campaign
for binary in shikigami-agent-run shikigami-local openapi-client-campaign; do
  export PATH="$(dirname "$(cabal list-bin "exe:$binary")"):$PATH"
done

export OPENAPI_CAMPAIGN_WORKSPACE=mori://shinzui/shikigami
export OPENAPI_CAMPAIGN_DECLARATION="$PWD/agents/campaigns/openapi-clients/agent.dhall"
export OPENAPI_CAMPAIGN_STATE="$HOME/.local/state/shikigami/openapi-client-campaign"
export OPENAPI_CAMPAIGN_CLIENT_ROOT="$HOME/Keikaku/bokuno"
export OPENAPI_CAMPAIGN_SEIHOU_CONFIG="$OPENAPI_CAMPAIGN_STATE/seihou-config"
mkdir -p "$OPENAPI_CAMPAIGN_STATE" "$OPENAPI_CAMPAIGN_SEIHOU_CONFIG"
chmod 700 "$OPENAPI_CAMPAIGN_STATE"
```

Install the Kikan recipe and its base and component modules in the dedicated
Seihou configuration. Use a registry origin that contains the Kikan recipe.
Keep this config dedicated to the campaign so optional team and hook settings
come from the reviewed recipe. The launcher preserves `GH_CONFIG_DIR` for
GitHub authentication. A checkout of the recipe's owning repository also works
as the installation source once the recipe is committed there.

```bash
XDG_CONFIG_HOME="$OPENAPI_CAMPAIGN_SEIHOU_CONFIG" \
  seihou install https://github.com/shinzui/seihou-modules.git \
  --module kikan-openapi-typescript-client-repo \
  --module openapi-typescript-client-repo \
  --module openapi-typescript-client-dir \
  --module openapi-typescript-client \
  --module nix-bun-flake \
  --module git-init
```

[Mori Kikan umbrella](mori://shinzui/kikan) ·
[Seihou recipe](mori://shinzui/seihou-modules/templates/kikan-openapi-typescript-client-repo)

Grant the declaration once in a terminal. The workspace must resolve to the
same checkout on every run.

```bash
shikigami-local grant "$OPENAPI_CAMPAIGN_DECLARATION" \
  --in "$OPENAPI_CAMPAIGN_WORKSPACE" --placement separate-worktree

shikigami-local doctor --agent-only --agent "$OPENAPI_CAMPAIGN_DECLARATION" \
  --workspace "$OPENAPI_CAMPAIGN_WORKSPACE"
```

## Preview and run

```bash
openapi-client-campaign discover --json </dev/null
openapi-client-campaign sweep --only "$job_id" --json </dev/null
openapi-client-campaign sweep --json </dev/null
```

Choose `job_id` from a discovery row. A sweep without `--only` processes the
whole portfolio, including saved jobs that need recovery. The sweep keeps going
after a job fails and returns nonzero if a result needs operator attention.
A destination being worked by another sweep appears as `busy`. Discovery uses
local Git objects and reads origins and GitHub. When a provider's published
HEAD is missing locally, fetch it in the provider checkout and rerun discovery.

The campaign writes one immutable input record per job, a destination claim,
and a receipt containing its last observed phase under
`OPENAPI_CAMPAIGN_STATE`. Reuse this state root across one-off and scheduled
runs. Use the workflow UUID from the sweep or the destination claim to read the
action record.

```bash
shikigami-local ledger --run "$workflow_id"
openapi-client-campaign sweep --only "$job_id" --json </dev/null
```

The sweep supplies the saved UUID to Shikigami when a launcher exits before
returning a terminal result. A later attempt first inspects the receipt, checkout,
remote branch and registration. A verified commit on the remote proceeds
directly to checkout reconciliation and registration. Review any collision,
unrelated remote, dirty checkout or diverged revision before retrying. The
campaign retains partial checkouts and build directories for inspection.

## Run on a macOS timer

Create a private environment file containing the absolute exports used above.
Include a `PATH` with the Shikigami and campaign binary directories, Mori,
Seihou, Git, GitHub CLI, Nix, and system utilities. Include connection settings in
this file when they are needed outside your interactive shell. The Nix shell
provides the generated client's Bun, Just and compiler.

Save this launcher as `$OPENAPI_CAMPAIGN_STATE/run-sweep` using absolute paths
where indicated.

```bash
#!/bin/sh
set -eu
. /absolute/path/to/launch-environment
exec /absolute/path/to/openapi-client-campaign sweep --json </dev/null
```

Run the exact launcher once with a minimal environment before scheduling it.
Use the `--only` campaign form during a scoped pilot. Set `WorkingDirectory`
to the granted checkout. Set `StandardOutPath` and `StandardErrorPath` to
writable files inside the operator state directory.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
  <dict>
    <key>Label</key>
    <string>local.shikigami.openapi-client-campaign</string>
    <key>ProgramArguments</key>
    <array>
      <string>/bin/sh</string>
      <string>/absolute/path/to/run-sweep</string>
    </array>
    <key>WorkingDirectory</key>
    <string>/absolute/path/to/shikigami</string>
    <key>StartInterval</key>
    <integer>86400</integer>
    <key>StandardOutPath</key>
    <string>/absolute/path/to/sweep.out.log</string>
    <key>StandardErrorPath</key>
    <string>/absolute/path/to/sweep.err.log</string>
  </dict>
</plist>
```

Save the plist under `~/Library/LaunchAgents` and use the user-level launchd
domain. Booting out the service stops future sweeps. A detached tool may still
have a journal or a receipt to reconcile.

```bash
plist="$HOME/Library/LaunchAgents/local.shikigami.openapi-client-campaign.plist"
plutil -lint "$plist"
launchctl bootstrap "gui/$(id -u)" "$plist"
launchctl print "gui/$(id -u)/local.shikigami.openapi-client-campaign"
launchctl bootout "gui/$(id -u)" "$plist"
```

## Reproduce the disposable qualification

Run inside the repository development shell with PostgreSQL tools, Git, Mori,
Seihou, Nix, and Expect available. Expect drives the one-time terminal grant. Mori's migration executable must match the installed
Mori CLI. The test resolves the local Seihou registry checkout through Mori and
uses it to stage the actual recipe in isolation.

```bash
OPENAPI_CAMPAIGN_INTEGRATION=1 \
  OPENAPI_CAMPAIGN_TEST_MORI_MIGRATIONS=/absolute/path/to/mori-migrations \
  cabal test openapi-client-campaign:test:campaign-test --test-show-details=direct
```

The fixture starts a private PostgreSQL server and uses two disposable
databases. Its GitHub CLI stand-in creates bare repositories on disk. It
compares the tested commit with the bare remote, resolves the registered
package in Mori, and checks the second sweep's disposition.
