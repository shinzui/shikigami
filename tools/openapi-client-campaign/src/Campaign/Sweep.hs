module Campaign.Sweep (SweepResult (..), sweep, assess) where

import Campaign.Discover (Assessment (..), Job (..), discover, jobId)
import Campaign.State
import Campaign.System (Result (output), command, explain, withEvidence)
import Control.Monad (forM, unless)
import Data.Aeson (FromJSON, ToJSON, Value, eitherDecodeStrict', encode, object, (.=))
import Data.Aeson.Types (parseMaybe, withObject, (.:))
import Data.ByteString.Lazy qualified as Lazy
import Data.Foldable (traverse_)
import Data.List (find, sortOn)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import GHC.Generics (Generic)
import System.Directory (doesFileExist)
import System.Environment (getEnv)
import System.FilePath (isAbsolute, (</>))

data SweepResult = SweepResult
  { provider :: Text,
    api :: Maybe Text,
    jobId :: Maybe Text,
    workflowId :: Maybe Text,
    disposition :: Text,
    evidence :: [Text]
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Run = Run {workflowId :: Text, status :: Text, output :: Value}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

assess :: Settings -> IO [Assessment]
assess config = do
  discovered <- discover config.clientRoot
  claims <- currentClaims config
  active <- fmap concat $ forM claims \(_, claim) -> do
    job <- loadJob config claim.jobId
    complete <- registered config claim.jobId
    pure
      [ Assessment
          { provider = job.provider,
            api = Just job.api,
            disposition = "recovery",
            evidence = ["prior workflow " <> claim.workflowId] <> maybe [] pure claim.result,
            jobId = Just claim.jobId,
            job = Just job
          }
      | not (complete && claim.result == Just "declared tool exited 0")
      ]
  let key row = (row.provider, row.api)
      indexed = Map.fromList [(key row, row) | row <- discovered <> active]
  pure (sortOn key (Map.elems indexed))

sweep :: Settings -> Maybe Text -> IO [SweepResult]
sweep config selected = do
  rows <- assess config
  atomicJSON (config.stateRoot </> "discovery.json") rows
  chosen <- case selected of
    Nothing -> pure rows
    Just identifier -> case find ((== Just identifier) . (.jobId)) rows of
      Just row -> pure [row]
      Nothing -> do
        prior <- withEvidence (loadJob config identifier)
        case prior of
          Left _ -> ioError (userError "--only must identify a job from current discovery or campaign state")
          Right job ->
            case find (\row -> row.provider == job.provider && row.api == Just job.api && row.disposition == "existing") rows of
              Just row -> pure [row]
              Nothing -> ioError (userError "previously known job is absent from current assessment")
  traverse run chosen
  where
    run row = case row.job of
      Just job | row.disposition `elem` ["eligible", "recovery"] -> do
        result <- withEvidence (launch config job)
        pure case result of
          Left problem -> summarize row Nothing "failed" [problem]
          Right Nothing -> summarize row Nothing "busy" ["another sweep owns this destination"]
          Right (Just (workflow, disposition, note)) -> summarize row (Just workflow) disposition [note]
      _ -> pure (summarize row Nothing row.disposition [])
    summarize row workflowId disposition more =
      SweepResult
        { provider = row.provider,
          api = row.api,
          jobId = row.jobId,
          workflowId,
          disposition,
          evidence = row.evidence <> more
        }

launch :: Settings -> Job -> IO (Maybe (Text, Text, Text))
launch config job = do
  slug <- targetName job
  locked config slug "sweep" do
    let identifier = jobId job
    previous <- readClaim config slug
    case previous of
      Just claim
        | claim.jobId /= identifier ->
            pure (claim.workflowId, "review", "destination is already assigned to immutable job " <> claim.jobId)
      _ -> do
        saveJob config job
        claim <- case previous of
          Just existing | existing.result == Nothing -> pure existing
          Just existing -> do
            workflowId <- UUID.toText <$> UUID.nextRandom
            pure Claim {jobId = identifier, workflowId, previousRuns = existing.workflowId : existing.previousRuns, result = Nothing}
          Nothing -> do
            workflowId <- UUID.toText <$> UUID.nextRandom
            pure Claim {jobId = identifier, workflowId, previousRuns = [], result = Nothing}
        writeClaim config slug claim
        declaration <- getEnv "OPENAPI_CAMPAIGN_DECLARATION"
        unless (isAbsolute declaration) (ioError (userError "OPENAPI_CAMPAIGN_DECLARATION must be absolute"))
        workspace <- getEnv "OPENAPI_CAMPAIGN_WORKSPACE"
        let payload =
              encode
                ( object
                    [ "tool" .= ("openapi-client-campaign" :: Text),
                      "args" .= ["apply", identifier],
                      "deadlineMinutes" .= (45 :: Int)
                    ]
                )
        response <-
          command
            Nothing
            "shikigami"
            [ "agent",
              "run",
              "--set",
              "trust.tier=local-operator",
              "--no-confirm",
              "--json",
              "--agent",
              declaration,
              "--workspace",
              workspace,
              "--run-id",
              Text.unpack claim.workflowId,
              "--payload",
              Text.unpack (decodeUtf8Lenient (Lazy.toStrict payload))
            ]
        let (disposition, note, terminal) = case eitherDecodeStrict' @Run response.output of
              Right run
                | run.workflowId == claim.workflowId,
                  run.status == "completed" ->
                    case toolResult run.output of
                      Just ("completed", Just 0) -> ("completed", "declared tool exited 0", True)
                      Just ("completed", Just childExit) -> ("failed", "declared tool exited " <> Text.pack (show childExit), True)
                      Just (outcome, _)
                        | outcome `elem` ["refused", "failed", "timed_out", "uncertain"] ->
                            (outcome, "inspect the workflow ledger and campaign receipt", True)
                      _ -> ("failed", "unrecognized declared-tool result", False)
              Right run
                | run.workflowId == claim.workflowId,
                  run.status == "refused" ->
                    ("refused", explain "shikigami agent run" response, False)
              Right run
                | run.workflowId == claim.workflowId,
                  run.status == "pending" ->
                    ("pending", "workflow is still pending", False)
              _ -> ("failed", explain "shikigami agent run" response, False)
        complete <- registered config identifier
        let verifiedDisposition = if disposition == "completed" && not complete then "failed" else disposition
            evidence = if disposition == "completed" && not complete then "tool exited 0 without a registration receipt" else note
        traverse_ (\message -> writeClaim config slug claim {result = Just message}) [evidence | terminal]
        pure (claim.workflowId, verifiedDisposition, evidence)

toolResult :: Value -> Maybe (Text, Maybe Int)
toolResult = parseMaybe $ withObject "tool output" \outer -> do
  outcome <- outer .: "outcome"
  code <-
    if outcome == ("completed" :: Text)
      then do
        tool <- outer .: "result"
        withObject "ToolRun" (fmap Just . (.: "exit")) =<< (tool .: "contents")
      else pure Nothing
  pure (outcome, code)

registered :: Settings -> Text -> IO Bool
registered config identifier = do
  let path = receiptPath config identifier
  exists <- doesFileExist path
  if exists
    then do
      receipt <- readJSON @Receipt path
      pure case receipt.phase of Registered _ -> True; _ -> False
    else pure False
