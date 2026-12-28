-- | @shikigami-local@: the local operator's view of what they granted and
-- what their agents did (ADR-124).
--
-- @approvals@ validates the explicit approvals file and lists its
-- repositories and approvals beside every stored confirmation. @grant@
-- confirms a declaration on a repository without starting a run, under the
-- placement the operator chooses. @revoke@ deletes a stored confirmation, so
-- the next interactive run asks again.
-- @ledger@ prints the action record, the single record of every grant and
-- decision in the stock composition.
module Shikigami.Agent.Command.Local
  ( LocalCommand (..),
    LedgerOptions (..),
    GrantOptions (..),
    ApprovalsFormat (..),
    runLocal,
    readLocalPendingApprovals,
    approvalInboxDirectory,
  )
where

import Control.Exception (IOException, try)
import Control.Monad (forM, forM_, when)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.Foldable (for_)
import Data.List (find)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (catMaybes, fromMaybe, isJust, isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Text.IO qualified as TextIO
import Data.Time (getCurrentTime)
import Data.Time.Format.ISO8601 (iso8601Show)
import Keiro.Workflow (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Numeric.Natural (Natural)
import Shikigami.Agent.Approval (ApprovalDecision (Rejected), parseReviewRequestId, resolveApproval)
import Shikigami.Agent.Approval qualified as Approval
import Shikigami.Agent.Approval.LocalInbox (PendingApproval (..), listPendingApprovals, localInboxDirectory, pendingToken, readPendingApproval, removePendingApproval)
import Shikigami.Agent.Command.Approvals (AskingRun (AskedBy), askValue, askingRun, pendingValue, renderAsk, renderPendingLine)
import Shikigami.Agent.Command.Artifacts (ArtifactSelection (MessagesOnly), askScope, runArtifacts)
import Shikigami.Agent.Command.Parking (resumeCommand)
import Shikigami.Agent.Command.PlaybookAdmission (renderBatchFailure)
import Shikigami.Agent.Command.Routine (resolveAgent)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (Playbook, bundle), codingAgentAccessOf, requestedOverlays)
import Shikigami.Agent.Loader (loadAgentFile)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Agent.Payload (readPayloadBeforeQuestion)
import Shikigami.Agent.Trust (terminalInteraction)
import Shikigami.App (AppEnv (..), noopTracer)
import Shikigami.App.Config (AppConfig (..), revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Behavior.CliSession.Mcp (runMcpRelay)
import Shikigami.Capability.Declared (CliToolDecl (..), cliCapabilityName, cliTools, renderCliToolDecl, toolNameText)
import Shikigami.Capability.Declared.Catalog (CliToolCeiling (..), ToolCatalog (..), checkDeclaredTools, defaultToolCatalogPath, loadToolCatalog, renderToolResolutionError)
import Shikigami.Capability.Declared.Gate (GateRefusal (..), GatedCall (..), decideGatedCall, renderGateRefusal)
import Shikigami.Capability.Declared.Local (LocatedCliTool (..), locateCliTools)
import Shikigami.Capability.Mcp (DiscoveredMcpTool (..), DiscoveryStatus (..), McpBinding (..), OfferedRemoteTool (..), RemoteMcpBinding (..), discoveryStatus, mkMcpServerId, remoteDiscoveryStatus, remoteMcpBindingRevision)
import Shikigami.Capability.Mcp.Local (StdioDiscovery (..), discoverStdioMcp, mcpBindingRevision)
import Shikigami.Capability.Mcp.Remote (RemoteDiscovery (..), discoverRemoteMcp, environmentCredentials)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), capabilityIdText, capabilityRevisionText)
import Shikigami.DeclaredTool.Local (ToolAttemptResult (..))
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Playbook (PinnedPlaybook (..), bundleRepositories, loadBundlePinned, pinPlaybook, renderPlaybookError, renderStepTree)
import Shikigami.Record
import Shikigami.Repository (repositoryId, repositoryIdText)
import Shikigami.Schema.Load (Loaded (..), dhallFetch, renderSchemaPinWarning, schemaPinWarnings)
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Trust.LocalOperator.Grant
import Shikigami.Trust.LocalOperator.Host (compatibilityPrincipal, recordGrantIn, repositorySelectorText)
import Shikigami.Workflow.Identity (checkWorkflowId)
import Shikigami.Workspace.Launch (CapturedOutput (..), LaunchOutcome (..), LaunchRequest (..), LaunchResult (..), ProcessLauncher (..), renderLaunchRefusal, worktreeRoot)
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Local.Launcher (hostProcessLauncher)
import Shikigami.Workspace.Site (SiteRefusal (..), WorkspaceSite (..), isCentralSite, renderSiteRefusal, workspaceSiteText)
import System.Directory (getCurrentDirectory)
import System.Environment (getEnvironment, getProgName)
import System.Exit (ExitCode (..), exitFailure, exitSuccess, exitWith)
import System.FilePath (takeDirectory, (</>))
import System.IO (hPutStrLn, stderr)

data LocalCommand
  = ShowApprovals
  | -- | Confirm a declaration (a routine agent's name or a path) on a
    -- repository, optionally under a chosen placement, without a run.
    -- At a pack site the grant covers only that site (plan 122).
    GrantDeclaration !GrantOptions
  | RevokeGrant !Text
  | Ledger !LedgerOptions
  | -- | A declaration file and the repository it would run in.
    CheckTools !FilePath !(Maybe FilePath)
  | -- | Connect to a bound MCP server and list its tools against the binding.
    DiscoverMcp !Text !(Maybe FilePath)
  | -- | Open asks in the local approval inbox (EP-8 M2).
    PendingApprovals !ApprovalsFormat
  | -- | One ask in full, with the run that asked.
    ShowPendingApproval !Text !ApprovalsFormat
  | -- | Resolve one ask: approve, or reject with a reason.
    ResolveApproval !Text !(Maybe Text)
  | -- | Run one declared command for a durable step (EP-3 M4): deadline
    -- seconds, output bound, the two output files, the program and its
    -- arguments. Prints the result as JSON when the command ends.
    ToolAttempt !Natural !Natural !FilePath !FilePath !FilePath ![Text]
  | -- | Load and check a playbook bundle and print its step tree (EP-4).
    ValidatePlaybook !FilePath
  | -- | Claude Code's PreToolUse hook: decide one call against the run's
    -- declared tools (@tools.json@) and record the decision beside it.
    Gate !FilePath
  | -- | The stdio MCP server a vendor CLI runs in a governed session (plan
    -- 144): copies its standard streams to and from the session's socket.
    McpBridge !FilePath
  deriving stock (Eq, Show)

data GrantOptions = GrantOptions
  { agent :: !String,
    -- | Repositories named with @--in@: checkout paths or Mori identities.
    repositories :: ![FilePath],
    -- | A playbook's payload, whose repositories are granted too.
    payload :: !(Maybe String),
    placement :: !(Maybe WorkspacePlacement),
    site :: !WorkspaceSite
  }
  deriving stock (Eq, Show)

data ApprovalsFormat = ApprovalsText | ApprovalsJson
  deriving stock (Eq, Show)

data LedgerOptions = LedgerOptions
  { run :: !(Maybe Text),
    refusals :: !Bool,
    limit :: !(Maybe Int),
    json :: !Bool
  }
  deriving stock (Eq, Show)

approvalInboxDirectory :: AppConfig -> IO FilePath
approvalInboxDirectory config =
  localInboxDirectory <$> maybe defaultStateDirectory pure config.localOperatorStateDirectory

readLocalPendingApprovals :: AppConfig -> IO [PendingApproval]
readLocalPendingApprovals config = approvalInboxDirectory config >>= listPendingApprovals

-- | The repositories a playbook declaration works in with this payload.
payloadRepositories :: AgentDecl -> String -> IO [Text]
payloadRepositories decl argument = case decl.behavior of
  Playbook {bundle} -> do
    supplied <- readPayloadBeforeQuestion (Just argument)
    payload <- maybe (die "payload input is not valid JSON") pure (supplied >>= Aeson.decodeStrict . Text.Encoding.encodeUtf8 . Text.pack)
    pinned <- pinPlaybook (Text.unpack bundle) >>= either (die . Text.intercalate "; ") pure
    named <- either (die . Text.intercalate "; " . fmap renderPlaybookError) pure (bundleRepositories pinned.bundle payload)
    when (null named) (die "the playbook names no repository with this payload; name them with --in")
    pure named
  _ -> die "--payload needs a declaration whose behavior is a Playbook"

runLocal :: LocalCommand -> AppConfig -> IO ()
runLocal command config = case command of
  ShowApprovals -> do
    path <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
    approvals <- loadLocalApprovals processCheckoutResolver path >>= either (die . renderApprovalsError) pure
    TextIO.putStrLn ("approvals file " <> Text.pack path)
    mapM_ (TextIO.putStrLn . renderRepository) approvals.repositories
    mapM_ (TextIO.putStrLn . renderApproval) approvals.approvals
    store <- stateStore
    grants <- store.list >>= either (die . Text.pack . show) pure
    if null grants then putStrLn "no stored grants" else mapM_ (TextIO.putStrLn . renderGrant) grants
  GrantDeclaration GrantOptions {agent, repositories, payload, placement = chosen, site} -> do
    path <- resolveAgent agent
    decl <- loadAgentFile path >>= either (die . Text.pack . show) pure
    let name = agentNameText decl.name
    when (null (requestedOverlays decl) && null decl.tools && isNothing (codingAgentAccessOf decl.behavior)) do
      TextIO.putStrLn (name <> " asks for nothing to grant: no capabilities, declared tools or coding agent")
      exitSuccess
    when (not (null (requestedOverlays decl)) && isNothing decl.identity) do
      die (name <> " requests capabilities but declares no identity; add identity = Some { principal = \"principal_<name>\" }")
    when (not (isCentralSite site) && not (null decl.tools)) (die (renderSiteRefusal DeclaredToolsOffCentralSite))
    when (not (isCentralSite site) && isJust (codingAgentAccessOf decl.behavior)) (die (renderSiteRefusal CodingAgentOffCentralSite))
    when (not (isCentralSite site) && length repositories > 1) (die "a grant at another site is confirmed for one repository at a time")
    named <- maybe (pure []) (fmap (fmap repositorySelectorText) . payloadRepositories decl) payload
    approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
    approvals <- loadLocalApprovals processCheckoutResolver approvalsPath >>= either (die . renderApprovalsError) pure
    let selectors = case named <> (repositorySelector <$> repositories) of
          one : more -> one :| more
          [] -> SelectByPath "." :| []
    targets <- NonEmpty.nubBy (\one two -> one.identity == two.identity) <$> traverse (\selector -> selectRepository processCheckoutResolver approvals selector >>= either (die . renderApprovalsError) pure) selectors
    store <- stateStore
    let on :: LocalRepository -> Text
        on repository = name <> " on " <> repositoryIdText repository.identity <> (if isCentralSite site then "" else " at site " <> workspaceSiteText site)
    -- Every refusal comes before the first question.
    wanted <- forM (NonEmpty.toList targets) \selected ->
      -- The approvals file grants only on this host.
      case (if isCentralSite site then approvalFor approvals decl.name selected else Nothing) of
        Just _ -> do
          -- A stored grant never stands in for a file entry that is too narrow.
          resolveGrant Unattended approvals store (\_ -> pure (Right ())) site decl selected >>= either (die . ((on selected <> ": ") <>) . renderGrantRefusal) (const (pure ()))
          TextIO.putStrLn (on selected <> " is granted by " <> Text.pack approvalsPath <> ", " <> placementText selected.placement <> "; edit that file to change it")
          when (maybe False (/= selected.placement) chosen) (die "an approvals-file grant takes its placement from the file's repositories entry")
          pure Nothing
        Nothing -> do
          existing <- store.lookup (grantDigestAt site decl selected) >>= either (die . Text.pack . show) pure
          let placement = fromMaybe (maybe selected.placement (.placement) existing) chosen
          case existing of
            Just grant
              | grant.placement == placement -> do
                  TextIO.putStrLn ("already granted " <> shortDigest grant.digest <> " " <> on selected <> ", " <> placementText placement <> renderConfirmed grant)
                  pure Nothing
            _ -> pure (Just (withPlacement placement selected))
    for_ (NonEmpty.nonEmpty (catMaybes wanted)) \missing ->
      terminalInteraction False >>= \case
        Unattended ->
          die "grant asks for your confirmation on a terminal; run it where standard input and output are both a terminal (a pipe such as tee makes the output not a terminal)"
        Interactive ask -> do
          connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local grant" config
          verifyShikigamiMigrations connection
          withStore (defaultConnectionSettings connection) \KirokuStore {pool} -> do
            let recordGrant = recordGrantIn (postgresRecord pool) (compatibilityPrincipal decl.name) Nothing decl.name
            granted <-
              if isCentralSite site
                then confirmGrants ask store recordGrant decl missing >>= either (die . Text.intercalate "\n" . renderBatchFailure) (pure . NonEmpty.toList)
                else confirmGrant ask store recordGrant site decl (NonEmpty.head missing) >>= either (die . renderGrantRefusal) (pure . (: []))
            forM_ granted \grant ->
              TextIO.putStrLn ("granted " <> shortDigest grant.digest <> " " <> name <> " on " <> repositoryIdText grant.repository <> (if isCentralSite site then "" else " at site " <> workspaceSiteText site) <> ", " <> placementText grant.placement)
  RevokeGrant prefix -> do
    store <- stateStore
    removed <- store.revoke prefix >>= either (die . Text.pack . show) pure
    case removed of
      [] -> die ("no stored grant matches " <> prefix <> " (give at least eight characters of its digest)")
      digests -> mapM_ (\digest -> TextIO.putStrLn ("revoked " <> grantDigestText digest)) digests
  Ledger LedgerOptions {run, refusals, limit, json} -> do
    recordLimit <- either die pure (maybe (Right defaultRecordLimit) mkRecordLimit limit)
    selected <- traverse (either die pure . checkWorkflowId) run
    connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local ledger" config
    verifyShikigamiMigrations connection
    withStore (defaultConnectionSettings connection) \KirokuStore {pool} ->
      readRecord pool RecordQuery {run = selected, kinds = if refusals then RefusalsOnly else AllKinds, limit = recordLimit} >>= \case
        Left problem -> die (recordErrorText problem)
        Right [] | not json -> putStrLn "no record events"
        Right events
          | json -> mapM_ (LazyChar8.putStrLn . Aeson.encode) events
          | otherwise -> mapM_ (TextIO.putStrLn . renderRecordEvent) events
  CheckTools path workspace -> do
    decl <- loadAgentFile path >>= either (die . Text.pack . show) pure
    let declared = cliTools decl.tools
    if null declared then putStrLn "the declaration declares no tools" else pure ()
    catalogPath <- defaultToolCatalogPath
    catalog <- loadToolCatalog catalogPath >>= either die pure
    checked <- case checkDeclaredTools catalog declared of
      Left problem -> pure (Left problem)
      Right () -> locateCliTools declared
    case checked of
      Left problem -> TextIO.putStrLn ("refused: " <> renderToolResolutionError problem) >> exitWith (ExitFailure 1)
      Right located -> do
        approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
        approvals <- loadLocalApprovals processCheckoutResolver approvalsPath >>= either (die . renderApprovalsError) pure
        repository <- selectRepository processCheckoutResolver approvals (maybe (SelectByPath ".") repositorySelector workspace) >>= either (die . renderApprovalsError) pure
        store <- stateStore
        granted <- resolveGrant Unattended approvals store (\_ -> pure (Right ())) CentralSite decl repository
        let status = case granted of
              Right _ -> "granted"
              Left NoStoredGrant {} -> "needs confirmation"
              Left refusal -> "refused: " <> renderGrantRefusal refusal
            bounded tool = if any (\bound -> bound.name == tool.name) catalog.cli then "bounded by " <> Text.pack catalogPath else "no ceiling"
        mapM_
          ( \LocatedCliTool {decl = tool, program, descriptor} ->
              TextIO.putStrLn
                ( status
                    <> "  "
                    <> cliCapabilityName tool.name
                    <> "  "
                    <> programPathText program
                    <> "  "
                    <> capabilityRevisionText descriptor.revision
                    <> "  overlay__cli-"
                    <> toolNameText tool.name
                    <> "__run  "
                    <> bounded tool
                    <> "\n    "
                    <> renderCliToolDecl tool
                )
          )
          located
        case granted of
          Right _ -> pure ()
          Left NoStoredGrant {} -> exitWith (ExitFailure 3)
          Left _ -> exitWith (ExitFailure 1)
  Gate toolsFile -> runGate toolsFile
  McpBridge socket -> runMcpRelay socket >>= exitWith
  ValidatePlaybook path ->
    loadBundlePinned dhallFetch path >>= \case
      Left problems -> mapM_ (TextIO.putStrLn . ("refused: " <>)) problems >> exitFailure
      Right Loaded {value = bundle, pins} -> do
        mapM_ TextIO.putStrLn (renderStepTree bundle)
        mapM_ (\notice -> TextIO.putStrLn ("note: " <> renderSchemaPinWarning notice)) (schemaPinWarnings pins)
  ToolAttempt seconds outputBytes stdoutFile stderrFile program arguments -> do
    located <- resolveProgram (Text.pack program) >>= maybe (die ("the executable " <> Text.pack program <> " is not found")) pure
    deadline <- either die pure (mkLaunchDeadline seconds)
    outputLimit <- either die pure (mkOutputLimit outputBytes)
    here <- getCurrentDirectory
    inherited <- fmap (Text.pack . fst) <$> getEnvironment
    launched <- hostProcessLauncher.launch LaunchRequest {program = located, arguments, directory = worktreeRoot here, inherit = inherited, deadline, outputLimit}
    case launched of
      Left refusal -> die (renderLaunchRefusal refusal)
      Right LaunchResult {outcome, stdout, stderr, elapsedMs} -> do
        ByteString.writeFile stdoutFile (Text.Encoding.encodeUtf8 stdout.text)
        ByteString.writeFile stderrFile (Text.Encoding.encodeUtf8 stderr.text)
        LazyChar8.putStrLn
          ( Aeson.encode
              ToolAttemptResult
                { exitCode = case outcome of Exited ExitSuccess -> Just 0; Exited (ExitFailure code) -> Just code; DeadlineExpired -> Nothing,
                  timedOut = outcome == DeadlineExpired,
                  droppedBytes = stdout.dropped + stderr.dropped,
                  elapsedMs
                }
          )
  PendingApprovals format -> do
    asks <- readLocalPendingApprovals config
    case format of
      ApprovalsJson -> mapM_ (LazyChar8.putStrLn . Aeson.encode . pendingValue) asks
      ApprovalsText
        | null asks -> putStrLn "no pending approvals"
        | otherwise -> mapM_ (TextIO.putStrLn . renderPendingLine) asks
  ShowPendingApproval reviewId format -> do
    inbox <- approvalInboxDirectory config
    -- The id becomes a file name, so only a review id reaches the inbox.
    pendingAsk <-
      either (const (pure Nothing)) (const (readPendingApproval inbox reviewId)) (parseReviewRequestId reviewId)
        >>= maybe (die ("no pending approval " <> reviewId)) pure
    (run, steps) <- askingRun config reviewId
    stateDirectory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
    kept <- case run of
      AskedBy _ identifier -> runArtifacts stateDirectory steps identifier (askScope pendingAsk.context) MessagesOnly
      _ -> pure (Right [])
    case format of
      ApprovalsJson -> LazyChar8.putStrLn (Aeson.encode (askValue pendingAsk run kept))
      ApprovalsText -> TextIO.putStr (renderAsk pendingAsk run kept)
  ResolveApproval reviewId rejection -> do
    inbox <- approvalInboxDirectory config
    pendingAsk <- readPendingApproval inbox reviewId >>= maybe (die ("no pending approval " <> reviewId <> " in " <> Text.pack inbox)) pure
    token <- maybe (die "the approval file holds no valid token") pure (pendingToken pendingAsk)
    connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local approvals resolve" config
    verifyShikigamiMigrations connection
    tracer <- noopTracer
    let settings = defaultConnectionSettings connection
    withStore settings \store -> do
      let appEnv = AppEnv {connectionSettings = settings, tracer, metrics = Nothing, store = Just store}
          decision = maybe (Approval.Approved (Aeson.object ["source" .= ("shikigami-local" :: Text)])) Rejected rejection
      resolved <- resolveApproval appEnv token decision
      if resolved
        then do
          removePendingApproval inbox reviewId
          TextIO.putStrLn ((if isJust rejection then "rejected " else "approved ") <> reviewId)
          (run, _) <- askingRun config reviewId
          TextIO.putStrLn "A run started with --wait continues by itself. Otherwise:"
          TextIO.putStrLn ("  " <> resumeCommand (case run of AskedBy _ identifier -> unWorkflowId identifier; _ -> "<RUN-ID>"))
        else die ("approval " <> reviewId <> " was already resolved or has expired")
  DiscoverMcp serverName workspace -> do
    catalogPath <- defaultToolCatalogPath
    catalog <- loadToolCatalog catalogPath >>= either die pure
    server <- either die pure (mkMcpServerId serverName)
    case find (\candidate -> candidate.server == server) catalog.remoteMcp of
      Just remote -> discoverRemote serverName remote
      Nothing -> do
        binding <- maybe (die ("no MCP server " <> serverName <> " is bound in " <> Text.pack catalogPath)) pure (find (\candidate -> candidate.server == server) catalog.mcp)
        approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
        approvals <- loadLocalApprovals processCheckoutResolver approvalsPath >>= either (die . renderApprovalsError) pure
        repository <- selectRepository processCheckoutResolver approvals (maybe (SelectByPath ".") repositorySelector workspace) >>= either (die . renderApprovalsError) pure
        session <- discoverStdioMcp repository.source binding >>= either die pure
        TextIO.putStrLn ("mcp." <> serverName <> " in " <> Text.pack repository.source <> " (" <> session.era <> ", revision " <> capabilityRevisionText (mcpBindingRevision binding) <> ")")
        mapM_
          ( \offered -> do
              let status = discoveryStatus binding offered
              TextIO.putStrLn ("  " <> offered.name <> "  " <> case status of Approved -> "approved"; ApprovedSchemaDiffers -> "approved-schema-changed"; NotApproved -> "not approved")
              if status == Approved
                then pure ()
                else
                  TextIO.putStrLn
                    ( "    { remoteName = \""
                        <> offered.name
                        <> "\", description = \"…\", inputSchema = "
                        <> Text.pack (show (Text.Encoding.decodeUtf8Lenient (LazyChar8.toStrict (Aeson.encode offered.inputSchema))))
                        <> ", operationClass = A.OperationClass.<Observation|IdempotentMutation|IrreversibleEmission> }"
                    )
          )
          session.discovered
        mapM_ (\(name, reason) -> TextIO.putStrLn ("  " <> (if Text.null name then "(unnamed)" else name) <> "  refused by the client: " <> reason)) session.rejected
  where
    repositorySelector named
      | "mori://" `Text.isPrefixOf` Text.pack named = SelectByIdentity (repositoryId (Text.pack named))
      | otherwise = SelectByPath named
    jsonText value = Text.pack (show (Text.Encoding.decodeUtf8Lenient (LazyChar8.toStrict (Aeson.encode value))))
    -- A remote binding needs no workspace: list its tools as the operator and
    -- print an entry for each one not yet approved as offered.
    discoverRemote serverName remote = do
      discovered <- discoverRemoteMcp environmentCredentials remote >>= either die pure
      TextIO.putStrLn ("mcp." <> serverName <> " at " <> remote.endpoint <> " (" <> discovered.era <> ", revision " <> capabilityRevisionText (remoteMcpBindingRevision remote) <> ")")
      mapM_
        ( \offered -> do
            let status = remoteDiscoveryStatus remote offered
            TextIO.putStrLn ("  " <> offered.name <> "  " <> case status of Approved -> "approved"; ApprovedSchemaDiffers -> "approved-schema-changed"; NotApproved -> "not approved")
            if status == Approved
              then pure ()
              else
                TextIO.putStrLn
                  ( "    { remoteName = \""
                      <> offered.name
                      <> "\", description = "
                      <> Text.pack (show (maybe "…" id (lookup offered.name discovered.descriptions)))
                      <> ", inputSchema = "
                      <> jsonText offered.inputSchema
                      <> ", outputSchema = "
                      <> maybe "None Text" (\schema -> "Some " <> jsonText schema) offered.outputSchema
                      <> ", operationClass = A.OperationClass.Observation }"
                  )
        )
        discovered.offered
      mapM_ (\(named, reason) -> TextIO.putStrLn ("  " <> named <> "  refused by the client: " <> reason)) discovered.rejected
    stateStore = do
      directory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
      openGrantStore directory >>= either (die . Text.pack . show) pure

-- | Read the hook's JSON from standard input and answer allow or deny. Any
-- failure to read or decide denies: an unattended Claude Code denies a call
-- nobody allowed, so the gate fails closed.
runGate :: FilePath -> IO ()
runGate toolsFile = do
  input <- LazyChar8.getContents
  declared <- Aeson.decodeFileStrict' toolsFile
  let hook = Aeson.decode input
      call =
        hook >>= \case
          Aeson.Object fields -> case (KeyMap.lookup "tool_name" fields, KeyMap.lookup "tool_input" fields) of
            (Just (Aeson.String "Bash"), Just (Aeson.Object toolInput)) | Just (Aeson.String command) <- KeyMap.lookup "command" toolInput -> Just (ShellCall command, command)
            (Just (Aeson.String name), _) -> Just (NamedToolCall name, name)
            _ -> Nothing
          _ -> Nothing
      decision = case (declared, call) of
        (Just tools, Just (gated, _)) -> decideGatedCall tools gated
        (Nothing, _) -> Left (UndeclaredTool "(the run's tools file is unreadable)")
        (_, Nothing) -> Left (UndeclaredTool "(the hook input is unreadable)")
      shown = maybe "?" (Text.take 512 . snd) call
  at <- getCurrentTime
  let entry = case decision of
        Right tool -> Aeson.object ["decision" .= ("admitted" :: Text), "tool" .= tool, "remote" .= shown, "host" .= ("coding-agent" :: Text), "at" .= at]
        Left refusal -> Aeson.object ["decision" .= ("refused" :: Text), "tool" .= ("-" :: Text), "remote" .= shown, "reason" .= renderGateRefusal refusal, "host" .= ("coding-agent" :: Text), "at" .= at]
  _ <- try @IOException (LazyChar8.appendFile (takeDirectory toolsFile </> "tool-calls.jsonl") (Aeson.encode entry <> "\n"))
  LazyChar8.putStrLn
    ( Aeson.encode
        ( Aeson.object
            [ "hookSpecificOutput"
                .= Aeson.object
                  ( [ "hookEventName" .= ("PreToolUse" :: Text),
                      "permissionDecision" .= either (const ("deny" :: Text)) (const "allow") decision
                    ]
                      <> either (\refusal -> ["permissionDecisionReason" .= renderGateRefusal refusal]) (const []) decision
                  )
            ]
        )
    )

renderRepository :: LocalRepository -> Text
renderRepository repository =
  "repository " <> repositoryIdText repository.identity <> " " <> Text.pack repository.source <> " base " <> repository.base <> ", " <> placementText repository.placement

renderApproval :: AgentApproval -> Text
renderApproval approval =
  Text.unlines
    ( ("approval " <> agentNameText approval.agent <> " on " <> repositoryIdText approval.repository <> ": " <> Text.intercalate ", " (capabilityIdText <$> Set.toList approval.capabilities))
        : (renderRule <$> approval.rules)
          <> [maybe "  budget default" renderBudget approval.budget]
    )
  where
    renderRule rule =
      "  rule "
        <> ruleNameText rule.name
        <> " "
        <> programPathText rule.program
        <> " "
        <> Text.unwords rule.arguments
        <> " (deadline "
        <> Text.pack (show (launchDeadlineSeconds rule.deadline))
        <> " s, output "
        <> Text.pack (show (outputLimitBytes rule.outputLimit))
        <> " bytes)"
    renderBudget Budget {modelAttempts, toolAttempts, tokens, minutes} =
      "  budget " <> Text.pack (show modelAttempts) <> " model attempts, " <> Text.pack (show toolAttempts) <> " tool attempts, " <> Text.pack (show tokens) <> " tokens, " <> Text.pack (show minutes) <> " minutes"

renderGrant :: LocalGrant -> Text
renderGrant grant =
  "grant "
    <> shortDigest grant.digest
    <> " "
    <> agentNameText grant.agent
    <> " on "
    <> repositoryIdText grant.repository
    <> ": "
    <> (if Set.null grant.capabilities then "no capabilities" else Text.intercalate ", " (capabilityIdText <$> Set.toList grant.capabilities))
    <> "; "
    <> placementText grant.placement
    <> renderConfirmed grant

renderConfirmed :: LocalGrant -> Text
renderConfirmed grant = case grant.grantedBy of
  ConfirmedByOperator at -> " (confirmed " <> Text.pack (iso8601Show at) <> ")"
  FromApprovalsFile -> " (approvals file)"

die :: Text -> IO a
die detail = do
  program <- getProgName
  hPutStrLn stderr (program <> ": " <> Text.unpack detail)
  exitFailure
