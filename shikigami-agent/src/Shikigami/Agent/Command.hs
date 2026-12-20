-- | Command-line surfaces of the one-off agent executables.
--
-- Shikigami is usable two ways. The deployed service runs supervised background
-- loops against Kafka, PGMQ, and Postgres; those live in @shikigami-workers@.
-- This package is the other way: a consumer who is not running the Kikan
-- platform takes a declared agent and runs it once, from a command line.
--
-- That is why the package exists at all. Both commands below used to live in
-- @shikigami-workers@, and every executable in that package depends on its whole
-- library, so @shikigami-run-behavior@ — documented as running with no database
-- and no key — linked a Kafka client, a PGMQ adapter, and an OTLP exporter. The
-- package boundary is the mechanism that keeps that from coming back:
-- @shikigami-agent@ depends on @shikigami-core@ and nothing else, and
-- "Shikigami.PackageArchitectureSpec" fails if that changes.
--
-- Configuration reaches these roles exactly as it reaches a worker role, through
-- 'Shikigami.App.Role.runRole' in @shikigami-core@: parse, resolve, act. Sharing
-- that function rather than copying it is what keeps @--check-config@ meaning
-- the same thing in both packages.
module Shikigami.Agent.Command
  ( -- * Roles
    RoleInfo (..),
    agentRoles,
    runRole,

    -- * The individual roles
    runBehaviorRoleInfo,
    agentRunRoleInfo,
    agentRunRoleInfoWith,
    localRoleInfo,
  )
where

import Data.Bifunctor (first)
import Data.Text qualified as Text
import Options.Applicative
import Shikigami.Agent.Command.AgentRun (runAgentRun)
import Shikigami.Agent.Command.Doctor (DoctorOptions (..), runDoctor)
import Shikigami.Agent.Command.Local (LedgerOptions (..), LocalCommand (..), runLocal)
import Shikigami.Agent.Command.LocalRuns (RunsFormat (..), RunsQuery (..), runLocalRuns)
import Shikigami.Agent.Command.Routine (NewRoutine (..), RunRoutine (..), runNewRoutine, runRoutine)
import Shikigami.Agent.Command.RunBehavior (runRunBehavior)
import Shikigami.Agent.Command.Schema (SchemaCommand (..), runSchema)
import Shikigami.Agent.Command.Up (UpOptions (..), runUp)
import Shikigami.Agent.Payload (payloadArgument)
import Shikigami.AgentRun.Index (defaultRunIndexLimit, maxRunIndexLimit, runIndexLimitInt)
import Shikigami.App.Config (Role (..))
import Shikigami.App.Config.Load (withConfigOptions)
import Shikigami.App.Role (RoleInfo (..), runRole)
import Shikigami.Flow.Pack (FlowPack (..))
import Shikigami.Trust.LocalOperator.Approvals (parsePlacement)
import Shikigami.Workspace.Site (WorkspaceSite (..), parseWorkspaceSite, renderSiteError)

-- | Every one-off executable, in the order they are documented.
--
-- Exists so a test can assert that each one's @--help@ works and keeps its
-- flags, and so adding a role forces a decision about its name.
agentRoles :: [RoleInfo]
agentRoles =
  [ runBehaviorRoleInfo,
    agentRunRoleInfo,
    localRoleInfo
  ]

-- | @shikigami-run-behavior@: run one agent's behavior, with no database.
--
-- The manifest path and the payload are per-invocation arguments; the only
-- configuration it reads is which model provider to run. That makes it both the
-- offline default (stubs, no key, no database) and the cheapest live check of a
-- real provider, depending on nothing but @behavior.provider@.
runBehaviorRoleInfo :: RoleInfo
runBehaviorRoleInfo =
  RoleInfo
    { binaryName = "shikigami-run-behavior",
      role = RunBehaviorRole,
      packSettings = [],
      parserInfo =
        withConfigOptions
          "shikigami-run-behavior"
          "Run an agent's behavior once, with no database and no recalled memory"
          ( runRunBehavior
              <$> strOption (long "agent" <> metavar "FILE" <> help "Agent manifest (.dhall)")
              <*> payloadArgument
              <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "Repository for requested capability overlays: a checkout path or a Mori identity"))
              <*> switch (long "no-confirm" <> help "Never ask to grant a declaration; use only stored or file grants")
          )
          (pure [])
    }

-- | @shikigami-agent-run@: run one agent through the durable workflow lifecycle.
--
-- Unlike 'runBehaviorRoleInfo' this one does open a database, because a session
-- and its memories are the point. It stays in this package anyway: \"light\"
-- here means it does not link the platform's messaging, queueing, and telemetry
-- export stack, not that it has no dependencies.
agentRunRoleInfo :: RoleInfo
agentRunRoleInfo = agentRunRoleInfoWith []

-- | The same role composed with flow packs beside the builtin pack. Only a
-- distribution package calls this with a non-empty list (docs/adr/0129); the
-- stock executable composes none, which is why it refuses a pack's agent.
agentRunRoleInfoWith :: [FlowPack] -> RoleInfo
agentRunRoleInfoWith packs =
  RoleInfo
    { binaryName = "shikigami-agent-run",
      role = AgentRunRole,
      packSettings = concatMap (.settings) packs,
      parserInfo =
        withConfigOptions
          "shikigami-agent-run"
          "Run an agent with the durable workflow and kioku memory lifecycle"
          ( runAgentRun packs
              <$> strOption (long "agent" <> metavar "NAME|FILE" <> help "Agent name (agents/<name>.dhall) or manifest path")
              <*> optional (strOption (long "from-activity" <> metavar "FILE" <> help "Record an activity.v1 envelope as a memory instead of running"))
              <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "Repository for requested capability overlays: a checkout path or a Mori identity"))
              <*> siteOption
              <*> payloadArgument
              <*> switch (long "no-confirm" <> help "Never ask to grant a declaration; use only stored or file grants")
              <*> optional (strOption (long "resume" <> metavar "WORKFLOW_ID" <> help "Continue an interrupted run of this agent from its journal; an in-flight coding agent is reattached, never relaunched"))
              <*> optional (strOption (long "run-id" <> metavar "UUID" <> help "Start or recover a run using a caller-assigned workflow ID and the same payload and workspace"))
              <*> switch (long "json" <> help "Print a JSON workflow status and result")
          )
          (pure [])
    }

-- | @shikigami-local@: what the local operator granted and what their agents
-- did, under the @local-operator@ trust tier.
localRoleInfo :: RoleInfo
localRoleInfo =
  RoleInfo
    { binaryName = "shikigami-local",
      role = LocalRole,
      packSettings = [],
      parserInfo =
        withConfigOptions
          "shikigami-local"
          "Inspect local-operator grants and the action record"
          (subparser (newRoutine <> runRoutineCommand <> runsCommand <> doctor <> up <> schema) <|> (runLocal <$> subparser (approvals <> grant <> revoke <> ledger <> tools <> mcp <> gate <> mcpBridge <> toolAttempt <> playbook)))
          (pure [])
    }
  where
    schema =
      command
        "schema"
        ( info
            ( runSchema
                <$> hsubparser
                  ( command
                      "pin"
                      ( info
                          (SchemaPin <$> switch (long "json" <> help "Print the commit and every file's URL and hash as JSON"))
                          (progDesc "Print the shikigami-schema commit this binary embeds and an import line for every schema file")
                      )
                      <> command
                        "upgrade"
                        ( info
                            ( SchemaUpgrade
                                <$> some (strArgument (metavar "FILE…" <> help "A declaration, approvals, tools or playbook file"))
                                <*> switch (long "apply" <> help "Write the rewritten files (default: report only)")
                            )
                            (progDesc "Repin each file's schema imports to the embedded commit and say whether its value, and so its stored grants, changes")
                        )
                  )
            )
            (progDesc "Import the Shikigami schema from outside this repository: print the pinned imports, or repin a file")
        )
    tools =
      command
        "tools"
        ( info
            ( CheckTools
                <$> strArgument (metavar "AGENT.dhall" <> help "The declaration whose tools to check")
                <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "The repository it would run in (default: the current directory)"))
            )
            (progDesc "Check a declaration's CLI tools: located, within any ceiling, and granted (exit 0), awaiting confirmation (3) or refused (1)")
        )
    mcp =
      command
        "mcp"
        ( info
            ( DiscoverMcp . Text.pack
                <$> strArgument (metavar "SERVER" <> help "A server bound in the tools file")
                <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "The repository to start it in (default: the current directory)"))
            )
            (progDesc "Connect to a bound MCP server and list its tools as approved, approved-schema-changed or not approved")
        )
    newRoutine =
      command
        "new"
        ( info
            ( fmap
                runNewRoutine
                ( NewRoutine . Text.pack
                    <$> strArgument (metavar "NAME" <> help "The agent's name")
                    <*> switch (long "coder" <> help "A Claude Code coding agent instead of a Skill")
                    <*> optional (Text.pack <$> strOption (long "every" <> metavar "CRON" <> help "Run on this schedule instead of by hand"))
                )
            )
            (progDesc "Write a routine agent's declaration and skill under ~/.config/shikigami/agents")
        )
    runRoutineCommand =
      command
        "run"
        ( info
            ( fmap
                runRoutine
                ( RunRoutine
                    <$> strArgument (metavar "AGENT" <> help "A routine agent's name, or a declaration path")
                    <*> many (Text.pack <$> strArgument (metavar "TASK…" <> help "What to do this time; becomes the payload's task"))
                    <*> optional (strOption (long "in" <> metavar "DIR|mori://…" <> help "The repository (default: the current checkout)"))
                    <*> switch (long "no-confirm" <> help "Never ask; use only stored or file grants")
                )
            )
            (progDesc "Run a routine agent in this repository under the local-operator tier")
        )
    up =
      command
        "up"
        ( info
            (runUp . UpOptions <$> optional (option auto (long "for" <> metavar "MINUTES" <> help "Stop after this many minutes")))
            (progDesc "Run scheduled routine agents on this machine: arms each agent with a stored approval and says why the others are not armed")
        )
    doctor =
      command
        "doctor"
        ( info
            ( fmap
                runDoctor
                ( DoctorOptions
                    <$> many (strOption (long "agent" <> metavar "AGENT.dhall" <> help "Also check this declaration, for example a playbook campaign"))
                    <*> optional (Text.pack <$> strOption (long "workspace" <> metavar "DIR|mori://…" <> help "Also check that each declaration is granted on this repository"))
                    <*> switch (long "agent-only" <> help "Check only the declarations given with --agent")
                )
            )
            (progDesc "Check every prerequisite of routine agents; each failure names its fix")
        )
    defaultLimit = runIndexLimitInt defaultRunIndexLimit
    runsCommand =
      command
        "runs"
        ( info
            ( runLocalRuns
                <$> ( RunsQuery
                        <$> optional (strArgument (metavar "RUN-ID" <> help "Show one run's record and outputs"))
                        <*> strOption (long "limit" <> metavar "N" <> value (Text.pack (show defaultLimit)) <> help ("Page size (1–" <> show maxRunIndexLimit <> ", default " <> show defaultLimit <> ")"))
                        <*> optional (strOption (long "agent" <> metavar "NAME" <> help "List only this agent's runs"))
                        <*> optional (strOption (long "after" <> metavar "CURSOR" <> help "Continue from the previous page's cursor"))
                        <*> flag RunsText RunsJson (long "json" <> help "Print one page as JSON")
                    )
                  <**> helper
            )
            (progDesc "List recent runs with outcome, decisions and report, or show one run")
        )
    toolAttempt =
      command
        "tool-attempt"
        ( info
            ( ToolAttempt
                <$> option auto (long "deadline-seconds" <> metavar "N")
                <*> option auto (long "output-limit" <> metavar "BYTES")
                <*> strOption (long "stdout" <> metavar "FILE")
                <*> strOption (long "stderr" <> metavar "FILE")
                <*> strArgument (metavar "PROGRAM")
                <*> many (Text.pack <$> strArgument (metavar "ARG…"))
            )
            (progDesc "Internal: run one declared command for a durable step and print its result")
        )
    playbook =
      command
        "playbook"
        ( info
            (hsubparser (command "validate" (info (ValidatePlaybook <$> strArgument (metavar "BUNDLE.dhall")) (progDesc "Load and check a playbook bundle and print its step tree"))))
            (progDesc "Work with playbook bundles")
        )
    mcpBridge = command "mcp-bridge" (info (McpBridge <$> strOption (long "socket" <> metavar "PATH" <> help "The CLI session's socket, written by the session bridge")) (progDesc "The MCP server a governed Claude Code or Codex session runs: relays its standard streams to the run's bridge"))
    gate = command "gate" (info (Gate <$> strArgument (metavar "TOOLS.json" <> help "The run's declared tools, written by the coding-agent runner")) (progDesc "Claude Code's PreToolUse hook: allow or deny one call against a run's declared tools"))
    approvals =
      command
        "approvals"
        ( info
            ( hsubparser
                ( command "pending" (info (pure PendingApprovals) (progDesc "List the asks waiting in the local approval inbox"))
                    <> command "resolve" (info (ResolveApproval . Text.pack <$> strArgument (metavar "REVIEW-ID") <*> optional (Text.pack <$> strOption (long "reject" <> metavar "REASON" <> help "Reject instead of approving"))) (progDesc "Approve (or reject) one ask; then continue the run with --resume"))
                )
                <|> pure ShowApprovals
            )
            (progDesc "Validate the approvals file and list every grant; or `pending` / `resolve` approval asks")
        )
    grant =
      command
        "grant"
        ( info
            ( GrantDeclaration
                <$> strArgument (metavar "AGENT" <> help "A routine agent's name, or a declaration path such as a playbook campaign's")
                <*> optional (strOption (long "in" <> metavar "DIR|mori://…" <> help "The repository (default: the current checkout)"))
                <*> optional (option (eitherReader (first Text.unpack . parsePlacement . Text.pack)) (long "placement" <> metavar "in-place|separate-worktree" <> help "Where its runs work (default: the stored grant's, else the approvals file's, else separate-worktree)"))
                <*> siteOption
            )
            (progDesc "Confirm a declaration on a repository in this terminal, without starting a run; choose where its runs work")
        )
    revoke = command "revoke" (info (RevokeGrant . Text.pack <$> strArgument (metavar "DIGEST" <> help "At least eight characters of a stored grant's digest")) (progDesc "Delete a stored confirmation"))
    ledger =
      command
        "ledger"
        ( info
            ( fmap
                Ledger
                ( LedgerOptions
                    <$> optional (Text.pack <$> strOption (long "run" <> metavar "WORKFLOW-ID" <> help "Only events of this run"))
                    <*> switch (long "refusals" <> help "Only decisions that did not allow")
                    <*> optional (option auto (long "limit" <> metavar "N" <> help "Most recent N events (1-1000, default 50)"))
                    <*> switch (long "json" <> help "Print JSON Lines")
                )
            )
            (progDesc "Print the action record, oldest first")
        )

-- | @--site PROVIDER:TARGET@: where the run's workspace lives, such as an
-- enrolled machine (@machines:mac-b@). The default is this host.
siteOption :: Parser WorkspaceSite
siteOption =
  option
    (eitherReader (first (Text.unpack . renderSiteError) . parseWorkspaceSite . Text.pack))
    (long "site" <> metavar "PROVIDER:TARGET" <> value CentralSite <> help "Where the run's workspace lives: central (this host, the default) or a site a pack serves, such as machines:mac-b")
