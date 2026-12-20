-- | The local operator's list of admitted runs and detail from the action record.
module Shikigami.Agent.Command.LocalRuns
  ( RunsQuery (..),
    RunsFormat (..),
    renderRunsText,
    renderRunsJson,
    runLocalRuns,
  )
where

import Control.Exception (IOException, try)
import Control.Monad (when)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.List (transpose)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Data.Time (diffUTCTime)
import Data.Time.Format.ISO8601 (iso8601Show)
import Keiro.Workflow (WorkflowId (..), loadStepIndex)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Shikigami.Agent.Command.Local (readLocalPendingApprovals)
import Shikigami.Agent.Name (agentNameText, mkAgentName)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Config (AppConfig, revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Output (OutputReceipt (..))
import Shikigami.Record
import System.Environment (getProgName)
import System.Exit (ExitCode (ExitFailure), exitWith)
import System.IO (stderr)
import Text.Read (readMaybe)

data RunsQuery = RunsQuery
  { run :: !(Maybe Text),
    limit :: !Text,
    agent :: !(Maybe Text),
    after :: !(Maybe Text),
    json :: !RunsFormat
  }
  deriving stock (Eq, Show)

data RunsFormat = RunsText | RunsJson
  deriving stock (Eq, Show)

runLocalRuns :: RunsQuery -> AppConfig -> IO ()
runLocalRuns RunsQuery {run, limit, agent, after, json} config = case run of
  Just runId -> do
    when (isJust agent || isJust after || json == RunsJson) $
      die 2 "--agent, --after and --json are only available when listing runs"
    -- The detail view has always parsed --limit as an integer and ignored it.
    when (not (isJust (readMaybe @Int (Text.unpack limit)))) $
      die 2 "--limit must be an integer"
    connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local runs" config
    verifyShikigamiMigrations connection
    let settings = defaultConnectionSettings connection
    tracer <- noopTracer
    withStore settings \store -> do
      let appEnv = AppEnv {connectionSettings = settings, tracer, metrics = Nothing, store = Just store}
      runDetail appEnv store (WorkflowId runId)
  Nothing -> do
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
  if null events then die 1 ("no record of run " <> runId.unWorkflowId) else mapM_ (TextIO.putStrLn . renderRecordEvent) events
  steps <- runAppIO appEnv (loadStepIndex agentRunWorkflowName runId 0)
  let locations = case either (const Nothing) (Map.lookup "deliver-outputs") steps of
        Just value | Aeson.Success (receipts :: [Either Text OutputReceipt]) <- Aeson.fromJSON value -> mapMaybe (either (const Nothing) (Just . (.location))) receipts
        _ -> []
  mapM_ (TextIO.putStrLn . ("report  " <>)) locations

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
  ( [row.runId.unWorkflowId, agentNameText row.agent, row.trigger, started, status, took, tally],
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
