-- | The local operator's list of admitted runs and detail from the action record.
module Shikigami.Agent.Command.LocalRuns
  ( RunsQuery (..),
    RunsFormat (..),
    ArtifactsQuery (..),
    renderExplanation,
    renderRunsText,
    renderRunsJson,
    runLocalRuns,
  )
where

import Control.Exception (IOException, try)
import Control.Monad (when)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.List (transpose)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Data.Time (diffUTCTime, getCurrentTime)
import Data.Time.Format.ISO8601 (iso8601Show)
import Keiro.Workflow (WorkflowId, loadStepIndex, unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Shikigami.Agent.Approval (reviewRequestIdText)
import Shikigami.Agent.Approval.LocalInbox (matchesPendingApproval)
import Shikigami.Agent.Command.Artifacts (ArtifactScope (WholeRun), ArtifactSelection, ExportedMessage (..), exportMessages, renderArtifact, runArtifacts)
import Shikigami.Agent.Command.Local (approvalInboxDirectory, readLocalPendingApprovals)
import Shikigami.Agent.Command.Usage qualified as Usage
import Shikigami.Agent.Name (agentNameText, mkAgentName)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Explanation qualified as Explain
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.AgentRun.TaskGraph qualified as Graph
import Shikigami.AgentRun.Watch qualified as Watch
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Config (AppConfig (..), revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Output (OutputReceipt (..))
import Shikigami.Record
import Shikigami.Trust.LocalOperator.Grant (defaultStateDirectory)
import Shikigami.Workflow.Identity (checkWorkflowId)
import System.Environment (getProgName)
import System.Exit (ExitCode (ExitFailure), exitWith)
import System.IO (hFlush, stderr, stdout)
import Text.Read (readMaybe)

data RunsQuery
  = RunsQuery
      { run :: !(Maybe Text),
        limit :: !Text,
        agent :: !(Maybe Text),
        after :: !(Maybe Text),
        json :: !RunsFormat,
        -- | List one run's kept files instead of its record.
        artifacts :: !(Maybe ArtifactsQuery)
      }
  | WatchRun WorkflowId RunsFormat
  | ExplainRun Text RunsFormat
  | RunUsage Text Bool Int
  deriving stock (Eq, Show)

-- | Which kept files to list, and where to copy the coding agents' answers.
data ArtifactsQuery = ArtifactsQuery
  { selection :: !ArtifactSelection,
    out :: !(Maybe FilePath)
  }
  deriving stock (Eq, Show)

data RunsFormat = RunsText | RunsJson
  deriving stock (Eq, Show)

runLocalRuns :: RunsQuery -> AppConfig -> IO ()
runLocalRuns (RunUsage identifier json offset) config = Usage.runUsage (Usage.Run identifier) json offset config
runLocalRuns (WatchRun wid format) config = do
  connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local runs watch" config
  inbox <- approvalInboxDirectory config
  result <- try @IOException do
    verifyShikigamiMigrations connection
    withStore (defaultConnectionSettings connection) \store ->
      Watch.withRegistry Watch.localLimits (Watch.storeSource store (Just (matchesPendingApproval inbox))) Watch.localBudget \registry -> do
        let follow = do
              again <- Watch.withViewer registry Watch.localQueue wid (\viewer -> consume viewer Nothing)
              when again follow
        follow
  either (const (die 1 "watch interrupted by a store or output error")) pure result
  where
    emit json text = do
      case format of
        RunsJson -> LazyChar8.putStrLn (Aeson.encode json)
        RunsText -> TextIO.putStr text
      hFlush stdout
    notice kind = emit (Aeson.object ["version" .= (1 :: Int), "type" .= kind]) (kind <> " - discard prior actions and await a fresh snapshot\n")
    consume viewer previous =
      Watch.next viewer >>= \case
        Just (Watch.Deliver frame end _) -> case Graph.apply previous frame of
          Nothing -> notice "resync" >> pure True
          Just current -> do
            emit (Aeson.toJSON frame) (renderExplanation (Graph.view (snd current)))
            if end then pure False else consume viewer (Just current)
        Just Watch.Stale -> notice "stale" >> consume viewer Nothing
        Just Watch.Resync -> notice "resync" >> pure True
        Just Watch.TooLarge -> die 1 "watch frame too large"
        Just (Watch.Refused err) -> die 1 (watchError err)
        Nothing -> die 1 "watch ended without a terminal verdict"
runLocalRuns (ExplainRun identifier format) config = do
  wid <- runIdentifier identifier
  connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local runs explain" config
  inbox <- approvalInboxDirectory config
  result <- try @IOException do
    verifyShikigamiMigrations connection
    withStore (defaultConnectionSettings connection) \store ->
      Explain.explainRun store wid getCurrentTime (Just (matchesPendingApproval inbox))
  case either (const (Left Explain.Unavailable)) id result of
    Left err -> die 1 (watchError err)
    Right view -> case format of
      RunsJson -> LazyChar8.putStrLn (Aeson.encode view)
      RunsText -> TextIO.putStr (renderExplanation view)
runLocalRuns RunsQuery {run, limit, agent, after, json, artifacts} config = case run of
  Just runId -> do
    when (isJust agent || isJust after || json == RunsJson) $
      die 2 "--agent, --after and --json are only available when listing runs"
    -- The detail view has always parsed --limit as an integer and ignored it.
    when (not (isJust (readMaybe @Int (Text.unpack limit)))) $
      die 2 "--limit must be an integer"
    wid <- runIdentifier runId
    connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local runs" config
    verifyShikigamiMigrations connection
    let settings = defaultConnectionSettings connection
    tracer <- noopTracer
    withStore settings \store -> do
      let appEnv = AppEnv {connectionSettings = settings, tracer, metrics = Nothing, store = Just store}
      maybe (runDetail appEnv store wid) (runKeptFiles config appEnv wid) artifacts
  Nothing -> do
    when (isJust artifacts) (die 2 "--artifacts needs a run id")
    query <- either (die 2) pure do
      agentName <- traverse mkAgentName agent
      cursor <- traverse Index.parseRunCursor after
      pageLimit <- parseLimit limit
      pure Index.RunIndexQuery {agent = agentName, after = cursor, limit = pageLimit}
    connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local runs" config
    result <- try @IOException do
      verifyShikigamiMigrations connection
      withStore (defaultConnectionSettings connection) (\store -> Index.readRunIndex store query)
    page <-
      either (die 1 . Index.runIndexFailureText) pure $
        either (const (Left Index.RunIndexStoreUnavailable)) id result
    count <- length <$> readLocalPendingApprovals config
    case json of
      RunsText -> TextIO.putStr (renderRunsText query count page)
      RunsJson -> LazyChar8.putStrLn (Aeson.encode (renderRunsJson count page))

runIdentifier :: Text -> IO WorkflowId
runIdentifier = either (\problem -> die 2 ("invalid run id: " <> problem)) pure . checkWorkflowId

watchError :: Explain.Failure -> Text
watchError = \case
  Explain.MissingAdmission -> "no admission for this run"
  Explain.NotRetained -> "run history is no longer retained"
  Explain.InvalidHistory -> "invalid run history"
  Explain.Unavailable -> "run store unavailable"

parseLimit :: Text -> Either Text Index.RunIndexLimit
parseLimit raw
  | not (Text.null significant),
    Text.length significant <= length maximumText,
    Text.all (\c -> '0' <= c && c <= '9') significant,
    Just n <- readMaybe (Text.unpack significant),
    Right checked <- Index.mkRunIndexLimit n =
      Right checked
  | otherwise = Left ("--limit must be between 1 and " <> Text.pack maximumText <> "; use --after <cursor> for more")
  where
    significant = Text.dropWhile (== '0') raw
    maximumText = show Index.maxRunIndexLimit

runDetail :: AppEnv -> KirokuStore -> WorkflowId -> IO ()
runDetail appEnv store runId = do
  let recordLimit = either (error . Text.unpack) id (mkRecordLimit 1000)
  events <- readRecord store.pool RecordQuery {run = Just runId, kinds = AllKinds, limit = recordLimit} >>= either (die 1 . recordErrorText) pure
  if null events then die 1 ("no record of run " <> unWorkflowId runId) else mapM_ (TextIO.putStrLn . renderRecordEvent) events
  steps <- runAppIO appEnv (loadStepIndex agentRunWorkflowName runId 0)
  let locations = case either (const Nothing) (Map.lookup "deliver-outputs") steps of
        Just value | Aeson.Success (receipts :: [Either Text OutputReceipt]) <- Aeson.fromJSON value -> mapMaybe (either (const Nothing) (Just . (.location))) receipts
        _ -> []
  mapM_ (TextIO.putStrLn . ("report  " <>)) locations

-- | List a run's kept files, and copy its coding agents' answers when a
-- destination is given.
runKeptFiles :: AppConfig -> AppEnv -> WorkflowId -> ArtifactsQuery -> IO ()
runKeptFiles config appEnv runId ArtifactsQuery {selection, out} = do
  steps <- runAppIO appEnv (loadStepIndex agentRunWorkflowName runId 0) >>= either (die 1 . Text.pack . show) pure
  when (Map.null steps) (die 1 ("no agent run " <> unWorkflowId runId <> " has been journaled"))
  stateDirectory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
  found <- runArtifacts stateDirectory steps runId WholeRun selection >>= either (die 1) pure
  if null found then TextIO.putStrLn "no kept artifacts" else mapM_ (TextIO.putStrLn . renderArtifact) found
  case out of
    Nothing -> pure ()
    Just destination ->
      exportMessages destination found
        >>= either (die 1) (mapM_ (\exported -> TextIO.putStrLn ((if exported.written then "copied  " else "already there  ") <> Text.pack exported.path)))

renderRunsText :: Index.RunIndexQuery -> Int -> Index.RunIndexPage -> Text
renderRunsText query count page =
  Text.unlines (body <> maybe [] (pure . continuation) page.next <> approvalFooter)
  where
    body = case page.rows of
      [] -> ["no admitted runs in the action record"]
      rows ->
        let rendered = map renderRun rows
            header = ["RUN", "AGENT", "TRIGGER", "STARTED", "STATUS", "TOOK", "DECISIONS"]
            widths = map (maximum . map Text.length) (transpose (header : map fst rendered))
            format cells = Text.stripEnd (Text.intercalate "  " (zipWith (\width -> Text.justifyLeft width ' ') widths cells))
         in format header : concatMap (\(cells, details) -> format cells : details) rendered
    continuation cursor =
      "next page: shikigami local runs list --limit "
        <> number (Index.runIndexLimitInt query.limit)
        <> maybe "" ((" --agent " <>) . shellQuote . agentNameText) query.agent
        <> " --after "
        <> Index.runCursorText cursor
    approvalFooter = case count of
      0 -> []
      1 -> ["1 approval ask waiting: shikigami local approvals pending"]
      n -> [number n <> " approval asks waiting: shikigami local approvals pending"]

renderRun :: Index.RunIndexRow -> ([Text], [Text])
renderRun row =
  ( [unWorkflowId row.runId, agentNameText row.agent, row.trigger, started, status, took, tally],
    reportLines <> failureLines
  )
  where
    tally = number row.decisions.allowed <> " allowed, " <> number row.decisions.refused <> " refused"
    (started, status, took, failureLines) = case row.status of
      Index.Classified view activity ->
        ( maybe "-" (Text.pack . iso8601Show) view.startedAt,
          Status.lifecycleText view.lifecycle <> if activity == Just Index.Parked then " (parked)" else "",
          maybe "-" id do
            start <- view.startedAt
            done <- view.completedAt
            if view.lifecycle == Status.Running
              then Nothing
              else Just (number (round (diffUTCTime done start) :: Integer) <> "s"),
          [ "  failure  " <> Status.failureKindText failure.kind <> ": " <> failure.reason
          | Just failure <- [view.failure]
          ]
        )
      Index.NotRetained -> ("-", "not retained", "-", [])
      Index.Uninterpretable -> ("-", "uninterpretable", "-", [])
    remaining = row.reports.total - length row.reports.locations
    reportLines =
      map ("  report  " <>) row.reports.locations <> ["  (+" <> number remaining <> " more)" | remaining > 0]

renderRunsJson :: Int -> Index.RunIndexPage -> Aeson.Value
renderRunsJson count page = case Aeson.toJSON page of
  Aeson.Object fields -> Aeson.Object (KeyMap.insert "pendingApprovalAsks" (Aeson.toJSON count) fields)
  value -> value

shellQuote :: Text -> Text
shellQuote value = "'" <> Text.replace "'" "'\\''" value <> "'"

number :: (Show a) => a -> Text
number = Text.pack . show

die :: Int -> Text -> IO a
die code message = getProgName >>= \program -> TextIO.hPutStrLn stderr (Text.pack program <> ": " <> message) >> exitWith (ExitFailure code)

renderExplanation :: Explain.Explanation -> Text
renderExplanation view =
  Text.unlines $
    (Status.lifecycleText view.lifecycle <> " (" <> number view.coverage <> ")")
      : [ n.key.owner
            <> " "
            <> n.key.identifier
            <> " generation "
            <> number n.key.generation
            <> "  "
            <> n.reason
            <> maybe "" ((" until " <>) . Text.pack . iso8601Show) n.deadline
            <> maybe "" (\(Explain.InspectReview review) -> "\n  shikigami local approvals show " <> reviewRequestIdText review) n.action
        | n <- view.nodes
        ]
