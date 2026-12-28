# Upgrade a Shikigami database from Keiro 0.26 to 0.29

Use PostgreSQL 18 and the matching Shikigami server, worker, scheduler and
migration binaries from one build. The versions are recorded in
[the dependency matrix](../dependency-cohort.md).

## Before you stop the old release

Finish or cancel every unfinished workflow whose id Keiro 0.29 refuses. It
would be parked and never run again:

```sql
SELECT workflow_name, workflow_id, status
  FROM keiro.keiro_workflows
 WHERE status IN ('running', 'suspended')
   AND (workflow_id LIKE '%:%' OR workflow_id LIKE '%#%');
```

Finished rows of that form need nothing. They stay readable.

## Migrate

1. Stop every application writer. Save the old binaries and configuration, and
   take a restorable backup. Rehearse on a restored copy first.
2. Point `DATABASE_URL` at the database and run the new migration executable.

   ```bash
   shikigami-migrate status
   shikigami-migrate up
   shikigami-migrate verify
   shikigami-migrate verify-schema
   shikigami-migrate up
   ```

   Keiro gains `0034` to `0037`. The last `up` applies nothing. `up` also
   reconciles the read-model registry, and now fails when Kioku refuses to.
3. Start the matching roles and check their readiness.

The Keiro migrations take exclusive locks and wait five seconds for each. If a
client still holds one of those tables, `up` fails with `55P03` and that
migration changes nothing. Stop the client and run `up` again.

There is no downgrade. To go back, restore the backup together with the old
binaries.

## What else changes for an operator

* **Coding agents with declared tools.** Baikai 0.12 no longer accepts Claude
  Code's `--settings` as a provider argument. Shikigami passes the file as policy
  input, and the operator's ceiling must allow it in `~/.config/baikai/agents.kdl`:

  ```kdl
  policy {
    allow-provider-args #true
    allow-claude-settings #true
  }
  ```

  Without it, a Claude Code step with declared tools is refused before launch.
  `shikigami local doctor` reports it. Codex steps need only the first line.
* **The inspection listener** answers only requests whose `Host` is a loopback
  name. Any other gets status 421 and `host_not_allowed`. A proxy in front of it
  must send a loopback `Host`.
* **`/keiro/health`** now reports only that the process is alive. The schema check
  it used to make moved to `/keiro/ready`; both take the inspection read token.
