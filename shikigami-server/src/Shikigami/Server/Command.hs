-- | The @shikigami@ administrative command line.
--
-- One binary with subcommands, rather than one binary per command, because these
-- are short-lived operator actions rather than long-running roles: validating a
-- manifest, rendering a lifecycle diagram, enqueuing a run, resolving an
-- approval. Nothing here supervises anything, and none of it is what
-- @shikigami-server@ serves. The Kikan service stubs and @publish-fixture@ are
-- admin verbs of the Kikan distribution's @kikan-shikigami@ (plan 135).
--
-- It lives in @shikigami-server@ because these commands reach downstream HTTP
-- surfaces the server package already owns, and because the package
-- dependency graph gives them nowhere else to live: @shikigami-workers@ may not
-- be imported by the server, and core may hold no listener.
--
-- == How configuration reaches a subcommand
--
-- Each subcommand parser produces a pair: the action to run, which takes the
-- resolved 'Shikigami.App.Config.AppConfig', and any command-line configuration
-- sources the subcommand itself contributes. Sources are how a flag like
-- @--agents@ survives the move to typed configuration: it is not a private
-- parser feeding a private value, it is an ordinary Settei source aimed at a
-- declared key. So a flag and the @--set@ of its key mean the same thing, both appear in @--explain-config@ with their spelling, and neither
-- can disagree with the other about defaults.
--
-- The subcommand is optional so that @shikigami --describe-config@ works with no
-- command at all. Invoking the binary with neither a command nor a diagnostic
-- prints a pointer to @--help@ and exits with the reserved usage status.
--
-- The parser produces this pair rather than a bare @IO ()@, so a test can drive
-- @--help@ for every subcommand purely with @optparse-applicative@'s
-- @execParserPure@.
module Shikigami.Server.Command
  ( adminInfo,
    adminInfoWith,
    adminPrefs,
    adminSubcommands,
    adminSubcommandsWith,
    packVerbNames,
    AdminSubcommand (..),
    AdminGroup (..),
    adminGroupTitle,
    adminContext,
    adminContextWith,
    AdminAction,
    runAdmin,
    runAdminWith,
    runAdminAs,
    repeatedVerbs,
    reservedVerbs,
  )
where

import Control.Lens ((&), (.~))
import Data.Bifunctor (first)
import Data.Generics.Labels ()
import Data.List (nub, tails)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Time.Format.ISO8601 (iso8601ParseM)
import Kiroku.Store.Connection (withStore)
import Options.Applicative hiding (action)
import Settei.Source (Source)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgentsReport, loadedAgents)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Payload (payloadArgument)
import Shikigami.Agent.Principal (principalText)
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Cli (ProgramName, binaryProgramName, execParserAs, helpPrefs, programNameString, reservedFrontDoorWords, resolveProgramName)
import Shikigami.App.Config (AppConfig (..), Role (AdminRole), revealSecretText)
import Shikigami.App.Config.Load
  ( ConfigOptions (..),
    configOptions,
    requireDatabaseUrl,
    runAppConfigWith,
    usageExitCode,
  )
import Shikigami.App.Version (versionOption)
import Shikigami.Authority.Adapter (AuthorityAdapter)
import Shikigami.Directory (DirectorySourceRegistration, DirectorySources (..))
import Shikigami.Directory qualified as Directory
import Shikigami.Execution.Identity (parseExecutionRootId, parseOperationId)
import Shikigami.Flow.Pack (AdminContext (..), AdminVerb (..), FlowPack (..))
import Shikigami.Inspection.Operations (publishRootGrants)
import Shikigami.Log qualified as Log
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Objective.Tracker.Control.Types (HistoryKind (Proposals, Publications))
import Shikigami.Objective.Tracker.Provider (TrackerProviderRegistration)
import Shikigami.Runtime (registerRuntimeCatalog, runtimeConnectionSettings)
import Shikigami.Server.Command.Agents (runAgentsList, runAgentsSync)
import Shikigami.Server.Command.Conversations (runConversationsShow)
import Shikigami.Server.Command.Directory (DirectoryCheckOptions (..), runDirectoryCheck)
import Shikigami.Server.Command.EnqueueRun (runEnqueueRun)
import Shikigami.Server.Command.Executions (runExecutionsInspect)
import Shikigami.Server.Command.Flows (runFlows)
import Shikigami.Server.Command.Grants (runGrantsGrant, runGrantsList, runGrantsRevoke)
import Shikigami.Server.Command.Mandates
import Shikigami.Server.Command.ObjectiveTrackers
import Shikigami.Server.Command.Objectives
import Shikigami.Server.Command.Ops (opsConfigSources, opsInvocationParser, runOps)
import Shikigami.Server.Command.Record (RecordCheckOptions (..), RecordListOptions (..), runRecordCheck, runRecordList)
import Shikigami.Server.Command.RenderLifecycle (runRenderLifecycle)
import Shikigami.Server.Command.ResolveApproval (resolveApprovalOptionsParser, runResolveApproval)
import Shikigami.Server.Command.Resources (runResourcesInspect)
import Shikigami.Server.Command.Runs (runRunsShow)
import Shikigami.Server.Command.Validate (runValidate)
import Shikigami.Server.Command.Workers (runWorkersControl, runWorkersInspect, runWorkersInterrupt, runWorkersSend)
import Shikigami.StateRevision (StateRevision, parseRevision)
import Shikigami.Trigger.RequestKey qualified as Addressed
import Shikigami.WorkerSession.Capability (WorkerCommand (..))
import Shikigami.WorkerSession.Checkpoint (CheckpointRevalidation (..))
import Shikigami.WorkerSession.Input (parseInstructionText)
import Shikigami.WorkerSession.Position (MessagePosition, beforeMessages, parseMessagePosition)
import Shikigami.WorkerSession.Transfer (WorkspaceRef (..))
import Shikigami.WorkerSession.Types (WorkerSessionId, workerSessionId)
import Shikigami.Workspace.Settings (WorkspaceRepository (..), WorkspaceSettings (..))
import Shikigami.Workspace.Value (workspaceCoordinate)
import System.Environment (getArgs)
import System.Exit (ExitCode (..), die, exitWith)
import System.IO (hPutStrLn, stderr)

-- | What a subcommand contributes: the work to do once configuration is
-- resolved, plus the configuration sources its own flags supplied.
type AdminAction = (AppConfig -> IO (), [Source])

-- | The whole @shikigami@ command line.
--
-- The chosen command is either one of this repository's own subcommands or one
-- of the mounted @keiro-ops@ groups, which is why the two are an alternative
-- rather than entries in one list. @keiro-ops@ exports its tree as a whole
-- 'ParserInfo' over an abstract @OpsInvocation@, so its groups cannot be
-- unpacked into 'adminSubcommands' and mounted individually — see
-- "Shikigami.Server.Command.Ops".
--
-- Shikigami's own subcommands come first so that a name appearing in both
-- resolves here rather than upstream. None collide today; if one ever does,
-- this is where the collision is decided, and deliberately.
adminInfo :: ParserInfo (Maybe AdminAction, ConfigOptions)
adminInfo = adminInfoWith []

-- | The command line of an admin executable composed with flow packs beside
-- the builtin pack (docs/adr/0129). @validate@, @render-lifecycle@ and
-- @flows@ answer from that composition.
adminInfoWith :: [FlowPack] -> ParserInfo (Maybe AdminAction, ConfigOptions)
adminInfoWith packs =
  info
    ( ((,) <$> optional (groupedSubcommands (adminSubcommandsWith packs) <|> opsAction) <*> configOptions)
        <**> helper
        <**> versionOption "shikigami-admin"
    )
    ( fullDesc
        <> progDesc "shikigami declared-agent runtime: administrative commands"
        <> failureCode usageExitCode
    )
  where
    opsAction = (\invocation -> (runOps invocation, opsConfigSources invocation)) <$> opsInvocationParser

-- | The parser preferences this command line is run with.
--
-- @subparserInline@ matches what @keiro-ops@'s own @main@ uses, so a command an
-- operator reads in Keiro's documentation parses the same way here as it does
-- against the standalone binary. Behavioural parity with the tree we mounted is
-- the whole reason to take a preference from it.
--
-- It is /not/ what makes @--force@ work after a subcommand, which was this
-- comment's original claim and is false: optparse-applicative hands an option
-- it does not recognise back to the parent parser, and @--force@ belongs to the
-- parent, so @wf cancel NAME ID --force@ parses under 'defaultPrefs' too. That
-- was checked by running the binary both ways rather than reasoned about.
--
-- Exported so a test drives the same parser an operator does.
adminPrefs :: ParserPrefs
adminPrefs = prefs subparserInline

-- | Parse the command line, resolve configuration, and run the chosen command.
--
-- Resolution happens after parsing and before the action, so every diagnostic
-- mode completes without a subcommand opening a database, a socket, or a Kafka
-- producer.
runAdmin :: IO ()
runAdmin = runAdminWith []

-- | 'runAdmin' for a distribution: the same commands over more packs.
--
-- Usage and errors are rendered under the name the front door passed in
-- @SHIKIGAMI_INVOKED_AS@, else the process's own name, else
-- @shikigami-admin@ ("Shikigami.App.Cli").
runAdminWith :: [FlowPack] -> IO ()
runAdminWith packs = do
  name <- resolveProgramName (binaryProgramName "shikigami-admin")
  arguments <- getArgs
  runAdminAs name packs arguments

-- | The administration command under a known name and arguments: for a front
-- door that links it, and for 'runAdminWith'.
runAdminAs :: ProgramName -> [FlowPack] -> [String] -> IO ()
runAdminAs name packs arguments = do
  let verbs = map (.name) (adminSubcommandsWith packs)
  case repeatedVerbs verbs of
    [] -> pure ()
    repeated -> do
      hPutStrLn stderr (programNameString name <> ": admin verb declared more than once: " <> unwords repeated)
      exitWith (ExitFailure usageExitCode)
  case reservedVerbs verbs of
    [] -> pure ()
    reserved -> do
      hPutStrLn stderr (programNameString name <> ": admin verb takes a word the front door reserves: " <> unwords reserved)
      exitWith (ExitFailure usageExitCode)
  preferences <- helpPrefs subparserInline
  (chosen, options) <- execParserAs name preferences (adminInfoWith packs) arguments
  case chosen of
    -- A diagnostic with no subcommand is legitimate, and 'runAppConfig' exits
    -- inside it. Reaching the next line therefore means no command was given.
    Nothing -> do
      _ <- runAppConfigWith settings AdminRole options
      hPutStrLn stderr (programNameString name <> ": no command given; run '" <> programNameString name <> " --help' for the list")
      exitWith (ExitFailure usageExitCode)
    Just (action, sources) -> do
      config <- runAppConfigWith settings AdminRole (options & #namedSources .~ (.namedSources) options <> sources)
      action config
  where
    -- The admin command reads the configuration file a composed worker reads,
    -- so it accepts the same pack settings.
    settings = concatMap (.settings) packs

-- | Verb names a front door reserves for its planes and its own verbs
-- ('reservedFrontDoorWords'): a pack's verb may never shadow a plane.
reservedVerbs :: [String] -> [String]
reservedVerbs names = nub [name | name <- names, Text.pack name `Set.member` reservedFrontDoorWords]

-- | Verb names that appear more than once: a pack's verb may not shadow a
-- kernel verb or another pack's.
repeatedVerbs :: [String] -> [String]
repeatedVerbs names = nub [name | name : later <- tails names, name `elem` later]

-- | Where a verb is listed in @shikigami admin --help@, in this order.
data AdminGroup
  = AgentsAndRuns
  | Authority
  | Work
  | Record
  | Packs
  | EarlierSpellings
  deriving stock (Eq, Ord, Show, Bounded, Enum)

adminGroupTitle :: AdminGroup -> String
adminGroupTitle = \case
  AgentsAndRuns -> "Agents and runs"
  Authority -> "Authority"
  Work -> "Work"
  Record -> "Record"
  Packs -> "Packs"
  EarlierSpellings -> "Earlier spellings"

-- | One top-level administration verb: its name, the help group it is
-- listed under, and its parser.
data AdminSubcommand = AdminSubcommand
  { name :: !String,
    group :: !AdminGroup,
    fields :: !(Mod CommandFields AdminAction)
  }

-- | Every subcommand, with its name and group.
--
-- Exists so a test can assert each one parses and renders help without listing
-- them a second time.
adminSubcommands :: [AdminSubcommand]
adminSubcommands = adminSubcommandsWith []

-- | The administration verbs the packs contribute: the names in
-- 'adminSubcommandsWith' that the kernel's own list does not have. A
-- distribution's front door accepts these at its top level, beside the stock
-- frozen spellings.
packVerbNames :: [FlowPack] -> [String]
packVerbNames packs = [verb | verb <- map (.name) (adminSubcommandsWith packs), verb `notElem` map (.name) adminSubcommands]

-- | The Shikigami verbs, then each composed pack's. The four verb-first
-- spellings are kept as "Earlier spellings" beside their object-and-verb
-- forms (@runs enqueue@, @approvals resolve@, @agents validate@ and
-- @agents render-lifecycle@), which share their parsers, so the two
-- spellings cannot drift.
publicationInfo :: ParserInfo AdminAction
publicationInfo = info (parser <**> helper) (progDesc "Replace database write grants before switching to a staged operator policy")
  where
    parser = (\policy grants -> (publish policy grants, [])) <$> strOption (long "policy" <> metavar "FILE") <*> strOption (long "grants" <> metavar "FILE")
    publish policy grants config = do
      native <- maybe (die "inspection is not configured") pure config.inspection
      connection <- revealSecretText <$> requireDatabaseUrl "publish-root-grants" config
      verifyShikigamiMigrations connection
      withStore (runtimeConnectionSettings Log.silentLogger Nothing connection) \store -> do
        accepted <- publishRootGrants store native policy grants
        if accepted then putStrLn "Root grants committed. Activate the staged operator policy." else die "Root grant publication refused. Verify the committed revision before activating a policy."

adminSubcommandsWith :: [FlowPack] -> [AdminSubcommand]
adminSubcommandsWith packs =
  [ verb "agents" AgentsAndRuns (agentsInfo packs directorySources),
    verb "runs" AgentsAndRuns (runsInfo directorySources),
    verb "conversations" AgentsAndRuns conversationsInfo,
    verb "flows" AgentsAndRuns (flowsInfo packs),
    verb "approvals" Authority approvalsInfo,
    verb "publish-root-grants" Authority publicationInfo,
    verb "grants" Authority (grantsInfo directorySources),
    verb "mandates" Authority mandatesInfo,
    verb "directory" Authority (directoryInfo directorySources),
    verb "objectives" Work (objectivesInfo (concatMap (.trackerProviders) packs)),
    verb "workers" Work (workersInfo (concatMap (.authorities) packs) directorySources),
    verb "executions" Work executionsInfo,
    verb "resources" Work resourcesInfo,
    verb "record" Record recordInfo,
    verb "validate" EarlierSpellings (validateInfo packs),
    verb "render-lifecycle" EarlierSpellings (renderLifecycleInfo packs),
    verb "enqueue-run" EarlierSpellings (enqueueRunInfo directorySources),
    verb "resolve-approval" EarlierSpellings resolveApprovalInfo
  ]
    <> [verb (Text.unpack contributed.name) Packs (mounted contributed) | contributed <- packVerbs packs]
  where
    verb name group parser = AdminSubcommand {name, group, fields = command name parser}
    mounted AdminVerb {name, parser} = (\run -> (run . adminContextWith directorySources name, [])) <$> parser
    directorySources = concatMap (.directorySources) packs

-- | One subparser per non-empty group, in 'AdminGroup' order, each under its
-- title. Every group after the first is 'hidden', which keeps it in the
-- listing but out of the usage line.
groupedSubcommands :: [AdminSubcommand] -> Parser AdminAction
groupedSubcommands subcommands =
  foldr1 (<|>) (zipWith group [0 :: Int ..] present)
  where
    present = [(title, members) | title <- [minBound .. maxBound], let members = filter ((== title) . (.group)) subcommands, not (null members)]
    group index (title, members) =
      subparser (commandGroup (adminGroupTitle title) <> (if index == 0 then mempty else hidden) <> foldMap (.fields) members)

-- | Inspect the configured principal directory as a runtime loads it.
directoryInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
directoryInfo registrations = info (subparser (command "check" checkInfo) <**> helper) (progDesc "Inspect the configured principal lifecycle directory")
  where
    checkInfo =
      info
        (checking <**> helper)
        ( progDesc "Load the configured directory once and print its snapshot and one lifecycle admission decision"
            <> footer "Exit status: 0 admitted or no subject, 3 admission refused, 1 the directory did not start."
        )
    checking =
      (\options -> (runDirectoryCheck registrations options, []))
        <$> ( DirectoryCheckOptions
                <$> optional (Text.pack <$> strOption (long "principal" <> metavar "PRINCIPAL-ID" <> help "decide admission for this declared principal id (authoritative; never resolved by handle)"))
                <*> optional (Text.pack <$> strOption (long "handle" <> metavar "HANDLE" <> help "decide admission for a declaration without a principal id, by handle"))
                <*> switch (long "list" <> help "print every principal in the snapshot")
                <*> switch (long "watch" <> help "keep refreshing at directory.refresh_interval_seconds and print each change until interrupted")
            )

-- | Each composed pack's verbs, in composition order (docs/adr/0129).
packVerbs :: [FlowPack] -> [AdminVerb]
packVerbs = concatMap (.adminVerbs)

-- | What a pack's verb is given: the reads an operator verb needs, and the one
-- way to the store, which verifies the schema before it opens.
adminContext :: Text.Text -> AppConfig -> AdminContext
adminContext = adminContextWith []

-- | 'adminContext' in a composition whose packs register directory sources.
adminContextWith :: [DirectorySourceRegistration] -> Text.Text -> AppConfig -> AdminContext
adminContextWith registrations verb config =
  AdminContext
    { settings = config.packSettings,
      objectives = config.objectiveSettings,
      repositories = maybe [] (map (.identity) . (.repositories)) config.workspaceSettings,
      declarations = loadedAgents <$> loadAgentsReport config.agentsDirectory,
      principalActive = \principal -> do
        directoryRuntime <- Directory.startDirectoryWith (DirectorySources {registrations, settings = config.packSettings}) Log.silentLogger (pure ()) config.directorySettings >>= either (die . Text.unpack) pure
        ( \case
            Directory.AllowRun (Just _) -> True
            _ -> False
          )
          -- 'startDirectory' has already loaded the projection once. Its
          -- @refresher@ is the periodic loop a long-lived role supervises; a
          -- one-shot verb must not run it, because it never returns.
          <$> Directory.consultLifecycle directoryRuntime.handle (Just (declarationCoordinate (principalText principal))) (principalText principal),
      runStore = \action -> do
        connection <- revealSecretText <$> requireDatabaseUrl verb config
        verifyShikigamiMigrations connection
        tracer <- noopTracer
        let settings = runtimeConnectionSettings Log.silentLogger Nothing connection
        withStore settings \store -> do
          registerRuntimeCatalog store
          runAppIO (AppEnv settings tracer Nothing (Just store)) action
    }

-- | Read the kernel action record: every authority decision and every
-- external effect, oldest first.
recordInfo :: ParserInfo AdminAction
recordInfo = info (subparser (command "list" listInfo <> command "check" checkInfo) <**> helper) (progDesc "Read the action record of authority decisions and effects")
  where
    checkInfo = info (checking <**> helper) (progDesc "Check one run's record against the kernel invariants K1 to K8")
    checking =
      (\options -> (runRecordCheck options, []))
        <$> ( RecordCheckOptions
                <$> (Text.pack <$> strOption (long "run" <> metavar "WORKFLOW-ID" <> help "the run to check"))
                <*> switch (long "json" <> help "print one JSON object")
            )
    listInfo = info (listing <**> helper) (progDesc "Print the most recent matching record events, oldest first")
    listing =
      (\options -> (runRecordList options, []))
        <$> ( RecordListOptions
                <$> optional (Text.pack <$> strOption (long "run" <> metavar "WORKFLOW-ID" <> help "only events of this run"))
                <*> switch (long "refusals" <> help "only authority decisions that did not allow")
                <*> optional (Text.pack <$> strOption (long "kind" <> metavar "PREFIX" <> help "only kinds starting with PREFIX, e.g. authority."))
                <*> optional (option auto (long "limit" <> metavar "N" <> help "most recent N events (1-1000, default 50)"))
                <*> switch (long "json" <> help "print JSON Lines")
            )

mandatesInfo :: ParserInfo AdminAction
mandatesInfo = info (subparser commands <**> helper) (progDesc "Explicitly admit, inspect, update or cancel finite recurring authority")
  where
    commands =
      command "create" (info (create <**> helper) (progDesc "Admit an explicit recurring mandate"))
        <> command "inspect" (info (inspect <**> helper) (progDesc "Inspect recurrence, checkpoint, owner and unresolved work"))
        <> command "update" (info (update <**> helper) (progDesc "Authorize a schedule revision"))
        <> command "cancel" (info (cancel <**> helper) (progDesc "Close new admission and retain accepted work"))
    operation = option (eitherReader (either (Left . Text.unpack) Right . parseOperationId . Text.pack)) (long "operation-key" <> metavar "KEY")
    identifier = strArgument (metavar "MANDATE")
    revision = option revisionReader (long "expected-revision" <> metavar "REVISION")
    file = strOption (long "file" <> metavar "FILE")
    json = switch (long "json")
    create = (\key path format -> (runMandatesCreate key path format, [])) <$> operation <*> file <*> json
    inspect = (\key format -> (runMandatesInspect key format, [])) <$> identifier <*> json
    update = (\key op expected path format -> (runMandatesUpdate key op expected path format, [])) <$> identifier <*> operation <*> revision <*> file <*> json
    cancel = (\key op expected format -> (runMandatesCancel key op expected format, [])) <$> identifier <*> operation <*> revision <*> json

objectivesInfo :: [TrackerProviderRegistration] -> ParserInfo AdminAction
objectivesInfo installed = info (subparser commands <**> helper) (progDesc "Create, inspect and update authoritative objectives as the configured operator")
  where
    commands =
      command "trackers" (trackersInfo installed)
        <> command "create" (info (create <**> helper) (progDesc "Create or replay an objective"))
        <> command "inspect" (info (inspect <**> helper) (progDesc "Read objective metadata"))
        <> command "history" (info (history <**> helper) (progDesc "Page through attributed command receipts"))
        <> command "command" (info (mutate <**> helper) (progDesc "Submit a closed command at an expected revision"))
    operation = option (eitherReader (either (Left . Text.unpack) Right . parseOperationId . Text.pack)) (long "operation-key" <> metavar "KEY")
    identifier = strArgument (metavar "OBJECTIVE")
    file = strOption (long "file" <> metavar "FILE")
    json = switch (long "json")
    create = (\key path format -> (runObjectivesCreate key path format, [])) <$> operation <*> file <*> json
    inspect = (\key after limit format -> (runObjectivesInspect key after limit format, [])) <$> identifier <*> option auto (long "after" <> value 0 <> metavar "OFFSET") <*> option auto (long "limit" <> value 20 <> metavar "N") <*> json
    history = (\key after limit format -> (runObjectivesHistory key after limit format, [])) <$> identifier <*> optional (option auto (long "after" <> metavar "REVISION")) <*> option auto (long "limit" <> value 20 <> metavar "N") <*> json
    mutate = (\key op revision path format -> (runObjectivesCommand key op revision path format, [])) <$> identifier <*> operation <*> option revisionReader (long "expected-revision" <> metavar "REVISION") <*> file <*> json

trackersInfo :: [TrackerProviderRegistration] -> ParserInfo AdminAction
trackersInfo installed = info (subparser commands <**> helper) (progDesc "Inspect tracker proposals and receipts or submit closed operator commands")
  where
    commands =
      command "bind" (info (submit True <**> helper) (progDesc "Queue an explicit reviewed binding"))
        <> command "command" (info (submit False <**> helper) (progDesc "Submit a closed command or queue a provider read"))
        <> command "inspect" (info (inspect <**> helper) (progDesc "Inspect independent local, observed and delivery state"))
        <> command "proposals" (info (history Proposals <**> helper) (progDesc "Page bounded proposal previews"))
        <> command "deliveries" (info (history Publications <**> helper) (progDesc "Page immutable publications and independent receipts"))
        <> command "operation" (info (operation <**> helper) (progDesc "Recover a retained operation after timeout"))
    identifier = strArgument (metavar "OBJECTIVE")
    binding = strArgument (metavar "BINDING")
    after = optional (strOption (long "after" <> metavar "KEY"))
    limit = option auto (long "limit" <> value 20 <> metavar "N")
    json = switch (long "json")
    submit onlyBind = (\objective file format -> (runTrackerSubmit installed onlyBind objective file format, [])) <$> identifier <*> strOption (long "file" <> metavar "FILE") <*> json
    inspect = (\objective selected cursor count format -> (runTrackerInspect installed objective selected cursor count format, [])) <$> identifier <*> optional (strOption (long "binding" <> metavar "BINDING")) <*> after <*> limit <*> json
    history kind = (\objective selected cursor count format -> (runTrackerHistory installed kind objective selected cursor count format, [])) <$> identifier <*> binding <*> after <*> limit <*> json
    operation = (\objective key format -> (runTrackerOperation installed objective key format, [])) <$> identifier <*> strArgument (metavar "OPERATION") <*> json

workersInfo :: [AuthorityAdapter] -> [DirectorySourceRegistration] -> ParserInfo AdminAction
workersInfo authorities registrations = info (subparser commands <**> helper) (progDesc "Inspect continuing workers and issue scoped, explicitly keyed commands")
  where
    commands =
      command "inspect" (info (inspect <**> helper) (progDesc "Show bounded session, assignment and handoff metadata"))
        <> command "send" (info (send <**> helper) (progDesc "Queue a follow-up; requires an authoritative objective provider"))
        <> command "interrupt" (info (interrupt <**> helper) (progDesc "Request interruption of one exact active assignment"))
        <> command "cancel" (info (cancel <**> helper) (progDesc "Close an idle worker with no queued or unresolved work"))
        <> command "transfer" (info (transfer <**> helper) (progDesc "Request transfer; requires real workspace and objective ownership providers"))
        <> command "reconcile" (info (reconcile <**> helper) (progDesc "Reconcile the retained transfer without replacing its operation"))
        <> command "reconcile-checkpoint" (info (reconcileCheckpoint <**> helper) (progDesc "Explicitly revalidate a definitively rejected checkpoint against the named revisions"))
        <> command "integrate" (info (integrate <**> helper) (progDesc "Integrate retained events through the authoritative checkpoint owner"))
    session = strArgument (metavar "SESSION" <> help "Retained worker session id")
    operation = option (eitherReader (either (Left . Text.unpack) Right . parseOperationId . Text.pack)) (long "operation" <> metavar "KEY" <> help "Stable caller operation key; reuse it after a lost acknowledgement")
    revision = option revisionReader (long "expected-revision" <> metavar "REVISION" <> help "Expected session revision")
    epoch = option revisionReader (long "epoch" <> metavar "EPOCH" <> help "Expected owner epoch")
    instruction = strOption (long "instruction-file" <> metavar "PATH" <> help "Bounded WorkerInstruction JSON: text, objectiveRevision, assignmentRevision, criteriaRevision and optional selection")
    action function = (function, [])
    inspect =
      (\key after limit json -> action (runWorkersInspect key after limit json))
        <$> session
        <*> option messagePositionReader (long "after" <> value beforeMessages <> metavar "SEQUENCE")
        <*> option auto (long "limit" <> value 10 <> metavar "COUNT" <> help "Assignment page size (1-20)")
        <*> switch (long "json")
    send = (\key op rev owner input -> action (runWorkersSend authorities registrations key op rev owner input)) <$> session <*> operation <*> revision <*> epoch <*> instruction
    interrupt = (\key op rev owner assignment input -> action (runWorkersInterrupt authorities registrations key op rev owner assignment input)) <$> session <*> operation <*> revision <*> epoch <*> strOption (long "assignment" <> metavar "ASSIGNMENT") <*> instruction
    cancel = (\key op rev owner -> action (runWorkersControl authorities registrations op (CancelWorker (workerSessionId key) rev owner))) <$> session <*> operation <*> revision <*> epoch
    transfer = (\key op rev owner provider resource target -> action (runWorkersControl authorities registrations op (TransferWorker (workerSessionId key) rev owner (WorkspaceRef (workspaceCoordinate provider) (workspaceCoordinate resource)) target))) <$> session <*> operation <*> revision <*> epoch <*> strOption (long "workspace-provider" <> metavar "PROVIDER") <*> strOption (long "workspace-resource" <> metavar "RESOURCE") <*> option agentReader (long "target" <> metavar "AGENT")
    reconcile = (\key op -> action (runWorkersControl authorities registrations op (ReconcileWorker (workerSessionId key)))) <$> session <*> operation
    integrate = (\key op -> action (runWorkersControl authorities registrations op (IntegrateWorkerEvents (workerSessionId key)))) <$> session <*> operation
    reconcileCheckpoint =
      (\key op rev owner previous objective assignment criteria statement -> action (runWorkersControl authorities registrations op (ReconcileWorkerCheckpoint (workerSessionId key) rev owner previous (CheckpointRevalidation objective assignment criteria statement))))
        <$> session
        <*> operation
        <*> revision
        <*> epoch
        <*> option (eitherReader (either (Left . Text.unpack) Right . parseOperationId . Text.pack)) (long "checkpoint-operation" <> metavar "KEY" <> help "Rejected retained checkpoint operation")
        <*> option revisionReader (long "objective-revision" <> metavar "REVISION")
        <*> option revisionReader (long "assignment-revision" <> metavar "REVISION")
        <*> option revisionReader (long "criteria-revision" <> metavar "REVISION")
        <*> option (eitherReader (either (Left . Text.unpack) Right . parseInstructionText . Text.pack)) (long "reason" <> metavar "TEXT" <> help "Explicit parent decision revalidating the retained events")

executionsInfo :: ParserInfo AdminAction
executionsInfo = info (subparser (command "inspect" inspectInfo) <**> helper) (progDesc "Inspect accepted execution progress without replay payloads")
  where
    inspectInfo = info (parser <**> helper) (progDesc "Show bounded operations, actual attempts, pending receipts and resource holds")
    parser =
      (\execution after limit asJson -> (runExecutionsInspect execution after limit asJson, []))
        <$> strArgument (metavar "EXECUTION" <> help "Accepted execution id")
        <*> option auto (long "after" <> metavar "POSITION" <> value (-1) <> help "Operations after this cursor position (default -1)")
        <*> option auto (long "limit" <> metavar "COUNT" <> value 10 <> help "Operation page size (1-20)")
        <*> switch (long "json" <> help "Emit machine-readable JSON")

resourcesInfo :: ParserInfo AdminAction
resourcesInfo = info (subparser (command "inspect" inspectInfo) <**> helper) (progDesc "Inspect a durable execution resource root")
  where
    inspectInfo = info (parser <**> helper) (progDesc "Show limits, held and unknown usage, cutoff and refusal categories")
    parser =
      (\root asJson -> (runResourcesInspect root asJson, []))
        <$> argument (eitherReader (either (Left . Text.unpack) Right . parseExecutionRootId . Text.pack)) (metavar "ROOT" <> help "Admitted execution root TypeID")
        <*> switch (long "json" <> help "Emit machine-readable JSON")

-- | @runs@ is the join across keiro and kioku that neither library can perform.
--
-- Everything about the keiro half alone is already served by the mounted
-- @keiro-ops@ tree; this group exists only for what that tree structurally
-- cannot know. See "Shikigami.Server.Command.Runs".
runsInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
runsInfo directorySources =
  info
    (subparser (foldMap snd (runsSubcommands directorySources)) <**> helper)
    (progDesc "Inspect an agent run across its keiro workflow and its kioku session, or enqueue one")

-- | @show@, and @enqueue@, which is @enqueue-run@'s parser under the object.
runsSubcommands :: [DirectorySourceRegistration] -> [(String, Mod CommandFields AdminAction)]
runsSubcommands directorySources =
  [ ("show", command "show" runsShowInfo),
    ("enqueue", command "enqueue" (enqueueRunInfo directorySources))
  ]

-- | @approvals resolve@: @resolve-approval@'s parser under the object.
approvalsInfo :: ParserInfo AdminAction
approvalsInfo =
  info
    (subparser (command "resolve" resolveApprovalInfo) <**> helper)
    (progDesc "Approve or reject pending human approval tokens")

-- | @conversations show \<conversation-id\> [--json]@.
conversationsInfo :: ParserInfo AdminAction
conversationsInfo =
  info
    (subparser (command "show" showInfo) <**> helper)
    (progDesc "Inspect the conversations agents take part in")
  where
    showInfo =
      info
        (((\conversation asJson -> (runConversationsShow (Text.pack conversation) asJson, [])) <$> strArgument (metavar "CONVERSATION_ID" <> help "the chat service's id, such as conv_...") <*> switch (long "json" <> help "Emit machine-readable JSON")) <**> helper)
        (progDesc "Show each agent's workflow, the round, and why agents did or did not wake each other")

-- | @runs show \<workflow-name\> \<workflow-id\> [--json]@.
--
-- Both positional arguments are required because keiro keys an instance by
-- @(workflow_name, workflow_id)@, which is also why @keiro-ops@'s own @wf@ verbs
-- take the pair. Defaulting the name would make the command wrong for
-- conversation workflows rather than merely terse.
runsShowInfo :: ParserInfo AdminAction
runsShowInfo =
  info
    (parser <**> helper)
    (progDesc "Show one run's workflow instance and its kioku session together")
  where
    parser =
      (\wfName wfId asJson -> (runRunsShow wfName wfId asJson, []))
        <$> strArgument (metavar "WORKFLOW_NAME" <> help "such as shikigami.agent-run")
        <*> strArgument (metavar "WORKFLOW_ID" <> help "the run job's idempotency key")
        <*> switch (long "json" <> help "Emit machine-readable JSON")

-- | @agents@ is a group from the start, though it has one verb today.
--
-- @docs\/plans\/23-agent-lifecycle-control-with-meibo-principals.md@ extends
-- this same group with principal and lifecycle state and adds @sync@, and
-- @docs\/plans\/54-key-durable-agent-state-by-meibo-principal.md@ changes what
-- the listing shows. A flat @agents-list@ would have to be renamed to admit
-- either, and renaming an operator verb costs more than declaring the group
-- once.
agentsInfo :: [FlowPack] -> [DirectorySourceRegistration] -> ParserInfo AdminAction
agentsInfo packs registrations =
  info
    (subparser (foldMap snd (agentsSubcommands packs registrations)) <**> helper)
    (progDesc "Inspect, sync and validate the declared agents this deployment has loaded")

-- | @list@ and @sync@, and @validate@ and @render-lifecycle@, which are the
-- top-level verbs' parsers under the object.
agentsSubcommands :: [FlowPack] -> [DirectorySourceRegistration] -> [(String, Mod CommandFields AdminAction)]
agentsSubcommands packs registrations =
  [ ("list", command "list" (agentsListInfo registrations)),
    ("sync", command "sync" (agentsSyncInfo registrations)),
    ("validate", command "validate" (validateInfo packs)),
    ("render-lifecycle", command "render-lifecycle" (renderLifecycleInfo packs))
  ]

-- | @agents list [--json]@.
--
-- @--json@ is a flag rather than @--output json@ because the mounted
-- @keiro-ops@ tree already spells this concept that way, and one binary with
-- two spellings for one concept is a usability bug. It contributes no
-- configuration sources: this verb reads the agents directory and nothing else.
agentsListInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
agentsListInfo registrations =
  info
    (parser <**> helper)
    (progDesc "List every declared agent, including manifests that failed to load")
  where
    parser =
      (\asJson -> (runAgentsList registrations asJson, []))
        <$> switch (long "json" <> help "Emit machine-readable JSON")

-- | @agents sync [--json] [--alias LEGACY_NAME=agent_...]@ persists the load
-- report and reconciles joined principal ids onto existing sink grants and
-- legacy memory-scope aliases. Database configuration is required at execution
-- time so @agents list@ remains available offline.
agentsSyncInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
agentsSyncInfo registrations =
  info
    (parser <**> helper)
    (progDesc "Persist agent load state and reconcile principal-keyed durable state")
  where
    parser =
      (\asJson aliases -> (runAgentsSync registrations asJson (map Text.pack aliases), []))
        <$> switch (long "json" <> help "Emit machine-readable JSON")
        <*> many
          ( strOption
              ( long "alias"
                  <> metavar "LEGACY_NAME=agent_..."
                  <> help "Map a renamed legacy memory/grant name to a current principal (repeatable)"
              )
          )

-- | @grants@ is a group rather than a flat command: list, grant, and revoke
-- share the table but take different arguments, and a flat @grant-sink@ /
-- @revoke-sink@ pair would scatter the C11 surface across the top-level help.
grantsInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
grantsInfo registrations =
  info
    (subparser (foldMap snd (grantsSubcommands registrations)) <**> helper)
    (progDesc "Inspect and change per-agent sink permission grants (C11)")

grantsSubcommands :: [DirectorySourceRegistration] -> [(String, Mod CommandFields AdminAction)]
grantsSubcommands registrations =
  [ ("list", command "list" grantsListInfo),
    ("grant", command "grant" (grantsGrantInfo registrations)),
    ("revoke", command "revoke" (grantsRevokeInfo registrations))
  ]

grantsListInfo :: ParserInfo AdminAction
grantsListInfo =
  info
    (parser <**> helper)
    (progDesc "List sink grants, most-significant page first")
  where
    parser =
      (\limit after -> (runGrantsList limit after, []))
        <$> optional (option auto (long "limit" <> metavar "N" <> help "rows per page (1-200, default 50)"))
        <*> optional (strOption (long "after" <> metavar "AGENT:KIND" <> help "resume after this row"))

grantsGrantInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
grantsGrantInfo registrations =
  info
    (parser <**> helper)
    (progDesc "Grant an agent a sink kind")
  where
    parser =
      (\agent kind by -> (runGrantsGrant registrations agent kind by, []))
        <$> argument agentReader (metavar "AGENT")
        <*> argument str (metavar "KIND")
        <*> optional (strOption (long "by" <> metavar "WHO" <> help "recorded in granted_by"))

grantsRevokeInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
grantsRevokeInfo registrations =
  info
    (parser <**> helper)
    (progDesc "Revoke an agent's sink kind")
  where
    parser =
      (\agent kind by -> (runGrantsRevoke registrations agent kind by, []))
        <$> argument agentReader (metavar "AGENT")
        <*> argument str (metavar "KIND")
        <*> optional (strOption (long "by" <> metavar "WHO" <> help "recorded in revoked_by"))

-- | A subcommand that reads no configuration at all.
offline :: IO () -> AdminAction
offline action = (const action, [])

validateInfo :: [FlowPack] -> ParserInfo AdminAction
validateInfo packs =
  info
    ((offline . runValidate packs <$> argument str (metavar "FILE")) <**> helper)
    (progDesc "Parse and validate an agent manifest (.dhall)")

-- | List the flows this executable was composed with, one per line.
flowsInfo :: [FlowPack] -> ParserInfo AdminAction
flowsInfo packs =
  info
    (pure (offline (runFlows packs)) <**> helper)
    (progDesc "List every composed flow with its pack, default-model requirement and decision slots")

renderLifecycleInfo :: [FlowPack] -> ParserInfo AdminAction
renderLifecycleInfo packs =
  info
    ((offline . runRenderLifecycle packs <$> argument str (metavar "FILE")) <**> helper)
    (progDesc "Render a Flow agent lifecycle as Mermaid")

enqueueRunInfo :: [DirectorySourceRegistration] -> ParserInfo AdminAction
enqueueRunInfo directorySources =
  info
    (parser <**> helper)
    (progDesc "Enqueue an addressed run job for a named agent")
  where
    parser =
      (\agent payload conversation key workspace -> (runEnqueueRun directorySources agent payload conversation key workspace, []))
        <$> argument agentReader (metavar "AGENT")
        <*> payloadArgument
        <*> switch (long "conversation" <> help "Route the job as a conversation turn, read by the agent's conversation channel, instead of an agent run")
        <*> optional (option (eitherReader (first Text.unpack . Addressed.parseRequestKey . Text.pack)) (long "key" <> metavar "TEXT" <> help "Idempotency key; defaults to one derived from the agent and payload"))
        <*> optional (strOption (long "workspace" <> metavar "DIR|mori://…" <> help "Repository the run works in; a local-operator worker opens the run's worktree there"))

resolveApprovalInfo :: ParserInfo AdminAction
resolveApprovalInfo =
  info
    (parser <**> helper)
    (progDesc "Approve or reject one pending human approval token")
  where
    parser =
      (\(awakeableId, decision) -> (runResolveApproval awakeableId decision, []))
        <$> resolveApprovalOptionsParser

revisionReader :: ReadM (StateRevision scope)
revisionReader = eitherReader \raw -> case reads raw of
  [(value, "")] -> either (Left . Text.unpack) Right (parseRevision value)
  _ -> Left "expected a nonnegative integer"

messagePositionReader :: ReadM MessagePosition
messagePositionReader = eitherReader \raw -> case reads raw of
  [(value, "")] -> either (Left . Text.unpack) Right (parseMessagePosition value)
  _ -> Left "expected a message position (-1 before the first message)"

agentReader :: ReadM AgentName
agentReader = eitherReader (first Text.unpack . mkAgentName . Text.pack)
