-- | Command-line surfaces of the one-off agent executables.
--
-- Shikigami is usable two ways. The deployed service runs supervised background
-- loops against Kafka, PGMQ, and Postgres; those live in @shikigami-workers@.
-- This package is the other way: a consumer who is not running the Kikan
-- platform takes a declared agent and runs it once, from a command line.
--
-- That is why the package exists at all. Both commands below used to live in
-- @shikigami-workers@, and every executable in that package depends on its whole
-- library, so @shikigami-run-behavior@ (now @shikigami agent behavior@) — documented as running with no database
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
    localPlaneRoleInfo,

    -- * The local plane's parsers
    localOperatorCommands,
    localHookCommands,
    grantsParser,
    grantParser,
    revokeParser,
    approvalsParser,
    runsParser,
  )
where

import Data.Bifunctor (first)
import Data.Text qualified as Text
import Keiro.Workflow.Types (mkWorkflowId)
import Options.Applicative
import Shikigami.Agent.Command.AgentRun (runAgentRun)
import Shikigami.Agent.Command.Artifacts (ArtifactSelection (..))
import Shikigami.Agent.Command.Completers (declarationFileCompleter, pendingApprovalCompleter, routineAgentCompleter)
import Shikigami.Agent.Command.Doctor (DoctorOptions (..), runDoctor)
import Shikigami.Agent.Command.Local (ApprovalsFormat (..), GrantOptions (..), LedgerOptions (..), LocalCommand (..), runLocal)
import Shikigami.Agent.Command.LocalRuns (ArtifactsQuery (..), RunsFormat (..), RunsQuery (..), runLocalRuns)
import Shikigami.Agent.Command.Parking (ParkBehavior (..))
import Shikigami.Agent.Command.Routine (NewRoutine (..), RunRoutine (..), runNewRoutine, runRoutine)
import Shikigami.Agent.Command.RunBehavior (runRunBehavior)
import Shikigami.Agent.Command.Schema (SchemaCommand (..), runSchema)
import Shikigami.Agent.Command.Up (UpOptions (..), runUp)
import Shikigami.Agent.Command.Usage qualified as Usage
import Shikigami.Agent.Payload (payloadArgument)
import Shikigami.AgentRun.Index (defaultRunIndexLimit, maxRunIndexLimit, runIndexLimitInt)
import Shikigami.App.Config (AppConfig, Role (..))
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
    localRoleInfo,
    localPlaneRoleInfo
  ]

-- | @shikigami agent behavior@: run one agent's behavior, with no database.
--
-- The manifest path and the payload are per-invocation arguments; the only
-- configuration it reads is which model provider to run. That makes it both the
-- offline default (stubs, no key, no database) and the cheapest live check of a
-- real provider, depending on nothing but @behavior.provider@.
runBehaviorRoleInfo :: RoleInfo
runBehaviorRoleInfo =
  RoleInfo
    { binaryName = "shikigami",
      role = RunBehaviorRole,
      packSettings = [],
      parserInfo =
        withConfigOptions
          "shikigami"
          "Run an agent's behavior once, with no database and no recalled memory"
          ( runRunBehavior
              <$> strOption (long "agent" <> metavar "FILE" <> help "Agent manifest (.dhall)" <> completer declarationFileCompleter)
              <*> payloadArgument
              <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "Repository for requested capability overlays: a checkout path or a Mori identity"))
              <*> switch (long "no-confirm" <> help "Never ask to grant a declaration; use only stored or file grants")
          )
          (pure [])
    }

-- | @shikigami agent run@: run one agent through the durable workflow lifecycle.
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
    { binaryName = "shikigami",
      role = AgentRunRole,
      packSettings = concatMap (.settings) packs,
      parserInfo =
        withConfigOptions
          "shikigami"
          "Run an agent with the durable workflow and kioku memory lifecycle"
          ( (\(agent, activity, payload) (workspace, site, noConfirm) (resume, runId, park) json -> runAgentRun packs agent activity workspace site payload noConfirm resume runId park json)
              <$> parserOptionGroup
                "Agent"
                ( (,,)
                    <$> strOption (long "agent" <> metavar "NAME|FILE" <> help "Agent name (agents/<name>.dhall) or manifest path" <> completer declarationFileCompleter)
                    <*> optional (strOption (long "from-activity" <> metavar "FILE" <> help "Record an activity.v1 envelope as a memory instead of running"))
                    <*> payloadArgument
                )
              <*> parserOptionGroup
                "Workspace"
                ( (,,)
                    <$> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "Repository for requested capability overlays: a checkout path or a Mori identity"))
                    <*> siteOption
                    <*> switch (long "no-confirm" <> help "Never ask to grant a declaration; use only stored or file grants")
                )
              <*> parserOptionGroup
                "Recovery"
                ( (,,)
                    <$> optional (strOption (long "resume" <> metavar "WORKFLOW_ID" <> help "Continue an interrupted run of this agent from its journal; an in-flight coding agent is reattached, never relaunched"))
                    <*> optional (strOption (long "run-id" <> metavar "UUID" <> help "Start or recover a run using a caller-assigned workflow ID and the same payload and workspace"))
                    <*> flag ExitWhenParked WaitWhenParked (long "wait" <> help "At an approval, wait for the answer given in another terminal instead of exiting; local operator only. While it waits, the process keeps its database connections and the lock of every in-place checkout it opened. Exits 3 when an ask expires")
                )
              <*> parserOptionGroup "Output" (switch (long "json" <> help "Print a JSON workflow status and result"))
          )
          (pure [])
    }

-- | @shikigami-local@: routine agents and what the local operator granted,
-- under the @local-operator@ trust tier. Its parser is the local plane's
-- commands and, hidden from help, the hooks that other programs call by this
-- executable's absolute path.
localRoleInfo :: RoleInfo
localRoleInfo = localRole (localOperatorCommands <|> localHookCommands)

-- | @shikigami local@: the same role without the hooks, so Tab never offers
-- them (optparse-applicative completes a hidden command).
localPlaneRoleInfo :: RoleInfo
localPlaneRoleInfo = localRole localOperatorCommands

localRole :: Parser (AppConfig -> IO ()) -> RoleInfo
localRole commands =
  RoleInfo
    { binaryName = "shikigami-local",
      role = LocalRole,
      packSettings = [],
      parserInfo = withConfigOptions "shikigami-local" "Routine agents on this machine, under your own authority" commands (pure [])
    }

-- | What a person types after @shikigami local@, grouped by what they are
-- doing. Every group after the first is 'hidden', which keeps it in the
-- command listing but out of the usage line, so that reads @COMMAND@ once. The four daily verbs are bare: their object, a routine agent, is
-- implied by the plane (docs/adr/0145).
localOperatorCommands :: Parser (AppConfig -> IO ())
localOperatorCommands =
  hsubparser (commandGroup "Routine agents" <> runRoutineCommand <> newRoutine <> up <> doctor)
    <|> hsubparser (commandGroup "Runs and record" <> hidden <> runsCommand <> conversationsCommand <> local "ledger" "Print the action record, oldest first" ledgerParser)
    <|> hsubparser
      ( commandGroup "Authority"
          <> hidden
          <> local "grants" "List, add and revoke a declaration's confirmations on repositories" grantsParser
          <> local "approvals" "Asks waiting in the local approval inbox (pending, show, resolve); alone, it lists grants as grants does" approvalsParser
      )
    <|> hsubparser
      ( commandGroup "Declarations"
          <> hidden
          <> local "tools" "Check a declaration's CLI tools: located, within any ceiling, and granted (exit 0), awaiting confirmation (3) or refused (1)" toolsParser
          <> local "mcp" "Connect to a bound MCP server and list its tools as approved, approved-schema-changed or not approved" mcpParser
          <> local "playbook" "Work with playbook bundles" playbookParser
          <> schema
      )
    <|> hsubparser
      ( commandGroup "Earlier spellings"
          <> hidden
          <> local "grant" "Confirm a declaration on a repository in this terminal, without starting a run (also grants add)" grantParser
          <> local "revoke" "Delete a stored confirmation (also grants revoke)" revokeParser
      )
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
                    <$> strArgument (metavar "AGENT" <> help "A routine agent's name, or a declaration path" <> completer routineAgentCompleter)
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
                    <$> many (strOption (long "agent" <> metavar "AGENT.dhall" <> help "Also check this declaration, for example a playbook campaign" <> completer declarationFileCompleter))
                    <*> optional (Text.pack <$> strOption (long "workspace" <> metavar "DIR|mori://…" <> help "Also check that each declaration is granted on this repository"))
                    <*> switch (long "agent-only" <> help "Check only the declarations given with --agent")
                    <*> optional (strOption (long "payload" <> metavar "JSON|-" <> help "Also check every repository each --agent playbook works in with this payload; - reads stdin"))
                )
            )
            (progDesc "Check every prerequisite of routine agents; each failure names its fix")
        )
    conversationsCommand = command "conversations" (info (hsubparser (command "usage" (info (Usage.runUsage <$> (Usage.Conversation <$> strArgument (metavar "CONVERSATION-ID")) <*> usageJson <*> usageOffset) (progDesc "Report usage across conversation turns")))) (progDesc "Inspect a conversation"))
    runsCommand = command "runs" (info (runLocalRuns <$> runsParser) (progDesc "List recent runs with outcome, decisions and report (list), or show one run (show)"))

-- | What other programs call by @shikigami-local@'s path: Claude Code's
-- tool hook, a governed session's MCP server, and one durable tool step. A
-- coding agent launched before an upgrade calls these for as long as its
-- session lasts, so they always parse; they are hidden from help.
localHookCommands :: Parser (AppConfig -> IO ())
localHookCommands =
  hsubparser
    ( internal
        <> local "gate" "Claude Code's PreToolUse hook: allow or deny one call against a run's declared tools" (Gate <$> strArgument (metavar "TOOLS.json" <> help "The run's declared tools, written by the coding-agent runner"))
        <> local "mcp-bridge" "The MCP server a governed Claude Code or Codex session runs: relays its standard streams to the run's bridge" (McpBridge <$> strOption (long "socket" <> metavar "PATH" <> help "The CLI session's socket, written by the session bridge"))
        <> local "tool-attempt" "Internal: run one declared command for a durable step and print its result" toolAttempt
    )
  where
    toolAttempt =
      ToolAttempt
        <$> option auto (long "deadline-seconds" <> metavar "N")
        <*> option auto (long "output-limit" <> metavar "BYTES")
        <*> strOption (long "stdout" <> metavar "FILE")
        <*> strOption (long "stderr" <> metavar "FILE")
        <*> strArgument (metavar "PROGRAM")
        <*> many (Text.pack <$> strArgument (metavar "ARG…"))

-- | A command whose parser produces a 'LocalCommand', run by 'runLocal'.
local :: String -> String -> Parser LocalCommand -> Mod CommandFields (AppConfig -> IO ())
local name description parser = command name (info (runLocal <$> parser) (progDesc description))

-- | @grants@: list (also alone), @add@ and @revoke@; the same values as
-- @approvals@, @grant@ and @revoke@.
grantsParser :: Parser LocalCommand
grantsParser =
  hsubparser
    ( command "list" (info (pure ShowApprovals) (progDesc "Validate the approvals file and list every grant"))
        <> command "add" (info grantParser (progDesc "Confirm a declaration on a repository in this terminal, without starting a run; choose where its runs work"))
        <> command "revoke" (info revokeParser (progDesc "Delete a stored confirmation"))
    )
    <|> pure ShowApprovals

grantParser :: Parser LocalCommand
grantParser =
  fmap
    GrantDeclaration
    ( GrantOptions
        <$> strArgument (metavar "AGENT" <> help "A routine agent's name, or a declaration path such as a playbook campaign's" <> completer routineAgentCompleter)
        <*> many (strOption (long "in" <> metavar "DIR|mori://…" <> help "A repository; repeat it to grant several with one answer (default: the current checkout)"))
        <*> optional (strOption (long "payload" <> metavar "JSON|-" <> help "Also grant every repository a playbook works in with this payload; - reads it from stdin, one line on a terminal"))
        <*> optional (option (eitherReader (first Text.unpack . parsePlacement . Text.pack)) (long "placement" <> metavar "in-place|separate-worktree" <> completeWith ["in-place", "separate-worktree"] <> help "Where its runs work, in every repository named (default: the stored grant's, else the approvals file's, else separate-worktree)"))
        <*> siteOption
    )

revokeParser :: Parser LocalCommand
revokeParser = RevokeGrant . Text.pack <$> strArgument (metavar "DIGEST" <> help "At least eight characters of a stored grant's digest")

approvalsParser :: Parser LocalCommand
approvalsParser =
  hsubparser
    ( command "pending" (info (PendingApprovals <$> format) (progDesc "List the asks waiting in the local approval inbox, one line each"))
        <> command "show" (info (ShowPendingApproval . Text.pack <$> strArgument (metavar "REVIEW-ID" <> completer pendingApprovalCompleter) <*> format) (progDesc "Show one ask in full: its prompt, its context, the run that asked and how to answer"))
        <> command "resolve" (info (ResolveApproval . Text.pack <$> strArgument (metavar "REVIEW-ID" <> completer pendingApprovalCompleter) <*> optional (Text.pack <$> strOption (long "reject" <> metavar "REASON" <> help "Reject instead of approving"))) (progDesc "Approve (or reject) one ask; then continue the run with --resume"))
    )
    <|> pure ShowApprovals
  where
    format = flag ApprovalsText ApprovalsJson (long "json" <> help "Print JSON, without the approval token")

ledgerParser :: Parser LocalCommand
ledgerParser =
  fmap
    Ledger
    ( LedgerOptions
        <$> optional (Text.pack <$> strOption (long "run" <> metavar "WORKFLOW-ID" <> help "Only events of this run"))
        <*> switch (long "refusals" <> help "Only decisions that did not allow")
        <*> optional (option auto (long "limit" <> metavar "N" <> help "Most recent N events (1-1000, default 50)"))
        <*> switch (long "json" <> help "Print JSON Lines")
    )

toolsParser :: Parser LocalCommand
toolsParser =
  CheckTools
    <$> strArgument (metavar "AGENT.dhall" <> help "The declaration whose tools to check" <> completer declarationFileCompleter)
    <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "The repository it would run in (default: the current directory)"))

mcpParser :: Parser LocalCommand
mcpParser =
  DiscoverMcp . Text.pack
    <$> strArgument (metavar "SERVER" <> help "A server bound in the tools file")
    <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "The repository to start it in (default: the current directory)"))

playbookParser :: Parser LocalCommand
playbookParser = hsubparser (command "validate" (info (ValidatePlaybook <$> strArgument (metavar "BUNDLE.dhall" <> completer declarationFileCompleter)) (progDesc "Load and check a playbook bundle and print its step tree")))

usageJson :: Parser Bool
usageJson = switch (long "json" <> help "Print usage as JSON")

usageOffset :: Parser Int
usageOffset = option auto (long "offset" <> value 0 <> metavar "N" <> help "Skip N attempts in detail, keeping full totals")

-- | @runs@: @list@ and @show@, and the earlier @runs [RUN-ID]@, which a run
-- id (a UUID) can never confuse with either word.
runsParser :: Parser RunsQuery
runsParser =
  hsubparser
    ( command "list" (info listing (progDesc "List recent runs with outcome, decisions and report, newest first"))
        <> command "watch" (info (WatchRun <$> argument watchId (metavar "RUN-ID") <*> watchFormat) (progDesc "Follow run dependencies until a confirmed terminal state"))
        <> command "explain" (info (ExplainRun <$> strArgument (metavar "RUN-ID") <*> format) (progDesc "Explain a run’s current dependencies"))
        <> command "usage" (info (RunUsage <$> strArgument (metavar "RUN-ID") <*> usageJson <*> usageOffset) (progDesc "Report model attempts, tokens and cost"))
        <> command "show" (info showing (progDesc "Show one run's record and outputs"))
    )
    <|> (RunsQuery <$> optional (strArgument (metavar "RUN-ID" <> help "Show one run's record and outputs")) <*> limitOption <*> agentOption <*> afterOption <*> format <*> artifactsOption)
  where
    watchId = eitherReader (first (const "invalid run id") . mkWorkflowId . Text.pack)
    watchFormat = flag RunsText RunsJson (long "json" <> help "Stream one versioned JSON frame per line")
    listing = RunsQuery Nothing <$> limitOption <*> agentOption <*> afterOption <*> format <*> pure Nothing
    showing = (\run json artifacts -> RunsQuery {run = Just run, limit = defaultLimitText, agent = Nothing, after = Nothing, json, artifacts}) <$> strArgument (metavar "RUN-ID" <> help "The run's id") <*> format <*> artifactsOption
    defaultLimit = runIndexLimitInt defaultRunIndexLimit
    defaultLimitText = Text.pack (show defaultLimit)
    limitOption = strOption (long "limit" <> metavar "N" <> value defaultLimitText <> help ("Page size (1–" <> show maxRunIndexLimit <> ", default " <> show defaultLimit <> ")"))
    agentOption = optional (strOption (long "agent" <> metavar "NAME" <> help "List only this agent's runs"))
    afterOption = optional (strOption (long "after" <> metavar "CURSOR" <> help "Continue from the previous page's cursor"))
    artifactsOption =
      optional
        ( flag' () (long "artifacts" <> help "List the coding agents' kept answers by step instead of the record")
            *> ( ArtifactsQuery
                   <$> flag MessagesOnly IncludeToolLogs (long "tools" <> help "With --artifacts, also list each declared tool's output files")
                   <*> optional (strOption (long "out" <> metavar "DIR" <> action "directory" <> help "With --artifacts, copy each answer to DIR/<step>.md; a file with other content is never replaced"))
               )
        )
    format = flag RunsText RunsJson (long "json" <> help "Print one page as JSON")

-- | @--site PROVIDER:TARGET@: where the run's workspace lives, such as an
-- enrolled machine (@machines:mac-b@). The default is this host.
siteOption :: Parser WorkspaceSite
siteOption =
  option
    (eitherReader (first (Text.unpack . renderSiteError) . parseWorkspaceSite . Text.pack))
    (long "site" <> metavar "PROVIDER:TARGET" <> value CentralSite <> help "Where the run's workspace lives: central (this host, the default) or a site a pack serves, such as machines:mac-b")
