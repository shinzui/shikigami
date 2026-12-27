-- | The local operator's approval inbox (EP-8 M2 of MasterPlan 22).
--
-- An ask is one file, @<inbox>/<review-id>.json@, written atomically with
-- mode 0600 in a directory of mode 0700. It holds the review id, the prompt,
-- the absolute deadline and the approval token. A prompt over 1 MiB is cut
-- with a visible marker, and @promptBytes@ keeps its original size. Nothing else holds the token:
-- not the log, not the action record, not @runs show@. The operator resolves
-- an ask with @shikigami-local approvals resolve@, which reads the token,
-- resolves the approval and deletes the file.
module Shikigami.Agent.Approval.LocalInbox
  ( PendingApproval (..),
    localInboxNotifier,
    listPendingApprovals,
    readPendingApproval,
    inspectPendingApproval,
    matchesPendingApproval,
    removePendingApproval,
    pendingToken,
    localInboxDirectory,
  )
where

import Control.Exception (IOException, try)
import Data.Aeson (FromJSON (..), ToJSON, Value, withObject, (.!=), (.:), (.:?))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.List (isSuffixOf, sortOn)
import Data.Maybe (catMaybes)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (UTCTime, addUTCTime, getCurrentTime)
import Data.UUID qualified as UUID
import GHC.Generics (Generic)
import Keiro.Workflow.Awakeable (AwakeableId (..), awakeableIdText)
import Shikigami.Agent.Approval (ApprovalRequest (..), ReviewRequestId, reviewRequestIdText)
import Shikigami.Agent.Approval.Workflow (ApprovalNotificationError (..), ApprovalNotifier (..))
import Shikigami.Duration (durationTime)
import Shikigami.Output.Local (boundedLocalText)
import System.Directory (createDirectoryIfMissing, doesFileExist, listDirectory, removeFile, renameFile)
import System.FilePath ((</>))
import System.IO (IOMode (ReadMode), withBinaryFile)
import System.IO.Error (isDoesNotExistError)
import System.Posix.Files (getSymbolicLinkStatus, isRegularFile, setFileMode)

data PendingApproval = PendingApproval
  { reviewId :: !Text,
    -- | The ask, cut at 1 MiB with a marker line.
    prompt :: !Text,
    -- | The UTF-8 size of the whole ask, before any cut.
    promptBytes :: !Int,
    context :: !Value,
    deadline :: !UTCTime,
    askedAt :: !UTCTime,
    token :: !Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

-- | A file written before @promptBytes@ existed takes its stored prompt's size.
instance FromJSON PendingApproval where
  parseJSON = withObject "PendingApproval" \fields -> do
    prompt <- fields .: "prompt"
    PendingApproval
      <$> fields .: "reviewId"
      <*> pure prompt
      <*> fields .:? "promptBytes" .!= utf8Bytes prompt
      <*> fields .: "context"
      <*> fields .: "deadline"
      <*> fields .: "askedAt"
      <*> fields .: "token"

utf8Bytes :: Text -> Int
utf8Bytes = ByteString.length . Text.Encoding.encodeUtf8

localInboxNotifier :: FilePath -> ApprovalNotifier
localInboxNotifier inbox =
  ApprovalNotifier
    { recordPark = \_ _ _ _ -> pure (),
      postAsk = \reviewId awakeableId deadline request -> do
        now <- getCurrentTime
        createDirectoryIfMissing True inbox
        setFileMode inbox 0o700
        let pending =
              PendingApproval
                { reviewId = reviewRequestIdText reviewId,
                  prompt = boundedLocalText request.prompt,
                  promptBytes = utf8Bytes request.prompt,
                  context = request.context,
                  deadline = addUTCTime (durationTime deadline) now,
                  askedAt = now,
                  token = awakeableIdText awakeableId
                }
            path = inbox </> (Text.unpack pending.reviewId <> ".json")
            staging = path <> ".tmp"
        written <- try @IOException do
          Aeson.encodeFile staging pending
          setFileMode staging 0o600
          renameFile staging path
        pure (either (Left . TransientNotification . Text.pack . show) Right written)
    }

-- | Open asks, oldest first.
listPendingApprovals :: FilePath -> IO [PendingApproval]
listPendingApprovals inbox = do
  listed <- try @IOException (listDirectory inbox)
  case listed of
    Left _ -> pure []
    Right names -> do
      -- A file answered since the listing is no longer an open ask.
      decoded <- traverse (\name -> either (const Nothing) id <$> try @IOException (Aeson.decodeFileStrict' (inbox </> name))) [name | name <- names, ".json" `isSuffixOf` name]
      pure (sortOn (.askedAt) (catMaybes decoded))

readPendingApproval :: FilePath -> Text -> IO (Maybe PendingApproval)
readPendingApproval inbox reviewId = do
  let path = inbox </> (Text.unpack reviewId <> ".json")
  exists <- doesFileExist path
  if exists then Aeson.decodeFileStrict' path else pure Nothing

-- | One ask by its review id, telling an absent file, which an answer
-- removed, from an inbox or a file that cannot be read.
inspectPendingApproval :: FilePath -> Text -> IO (Either Text (Maybe PendingApproval))
inspectPendingApproval inbox reviewId =
  try @IOException (listDirectory inbox) >>= \case
    Left problem -> pure (Left ("the approval inbox " <> Text.pack inbox <> " cannot be read: " <> Text.pack (show problem)))
    Right _ ->
      try @IOException (Aeson.eitherDecodeFileStrict' path) >>= \case
        Left problem
          | isDoesNotExistError problem -> pure (Right Nothing)
          | otherwise -> pure (Left (Text.pack path <> " cannot be read: " <> Text.pack (show problem)))
        Right (Left problem) -> pure (Left (Text.pack path <> " is not a readable ask: " <> Text.pack problem))
        Right (Right ask) -> pure (Right (Just ask))
  where
    path = inbox </> (Text.unpack reviewId <> ".json")

removePendingApproval :: FilePath -> Text -> IO ()
removePendingApproval inbox reviewId = do
  _ <- try @IOException (removeFile (inbox </> (Text.unpack reviewId <> ".json")))
  pure ()

-- | @<state_dir>/approvals@.
localInboxDirectory :: FilePath -> FilePath
localInboxDirectory stateDirectory = stateDirectory </> "approvals"

pendingToken :: PendingApproval -> Maybe AwakeableId
pendingToken pending = AwakeableId <$> UUID.fromText pending.token

-- | An optional hint. Do not enumerate the directory or trust the file clock.
matchesPendingApproval :: FilePath -> ReviewRequestId -> AwakeableId -> IO Bool
matchesPendingApproval inbox review aid = do
  let identifier = reviewRequestIdText review
      path = inbox </> Text.unpack identifier <> ".json"
      limit = 2 * 1024 * 1024
  result <- try @IOException do
    status <- getSymbolicLinkStatus path
    if isRegularFile status
      then withBinaryFile path ReadMode (\handle -> ByteString.hGet handle (limit + 1))
      else pure ByteString.empty
  pure case result of
    Right bytes
      | ByteString.length bytes <= limit,
        Just ask <- Aeson.decodeStrict' bytes ->
          ask.reviewId == identifier && pendingToken ask == Just aid
    _ -> False
