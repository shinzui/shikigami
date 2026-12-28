{-# LANGUAGE DataKinds #-}

-- | Never keep serving a previous policy when a replacement is unreadable,
-- invalid or rolled back.
module Shikigami.Inspection.Operations.Authority
  ( Scope (..),
    Operation (..),
    operationName,
    Target (..),
    permits,
    granted,
    Verifier,
    Snapshot (..),
    Entry (..),
    validSnapshot,
    eligible,
    fileVerifier,
    authenticate,
    revalidate,
    Fault (..),
  )
where

import Control.Concurrent.MVar
import Control.Exception (IOException, try)
import Control.Monad (guard, unless)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteArray (constEq)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Time (UTCTime, getCurrentTime)
import Data.Word (Word64)
import Shikigami.Inspection.Settings
import System.IO (IOMode (ReadMode), withBinaryFile)

data Fault = Invalid | Unauthorized | Forbidden | Missing | Conflict | TooLarge | Busy | Internal | Unavailable
  deriving stock (Eq, Show, Enum, Bounded)

data Operation = ListAgents | ReadAgent | ListRuns | ReadOverview | ReadRun | ReadRelations | ReadGraph | ReadEvidence | ReadUsage | ReadRoot | ReadCapacity | ReadAttention | ReadReview | DecideReview | Command | ReadReceipt | ReadAudit
  deriving stock (Eq, Ord, Show, Bounded, Enum)

operationName :: Operation -> Text
operationName = \case
  ListAgents -> "agents.list"
  ReadAgent -> "agents.read"
  ReadOverview -> "overview.read"
  ListRuns -> "runs.list"
  ReadRun -> "runs.read"
  ReadRelations -> "relations.read"
  ReadGraph -> "graph.read"
  ReadEvidence -> "evidence.read"
  ReadUsage -> "usage.read"
  ReadRoot -> "roots.read"
  ReadCapacity -> "capacity.read"
  ReadAttention -> "attention.read"
  ReadReview -> "reviews.read"
  DecideReview -> "reviews.decide"
  Command -> "commands.submit"
  ReadReceipt -> "receipts.read"
  ReadAudit -> "audit.read"

instance FromJSON Operation where
  parseJSON = withText "operation" \name -> maybe (fail "unknown operation") pure (find ((== name) . operationName) [minBound .. maxBound])

-- Nothing means explicitly unrestricted in the policy, and missing in
-- owner evidence. A restriction always requires positive owner evidence.
data Target = Target
  { agent :: !(Maybe Text),
    repository :: !(Maybe Text),
    objective :: !(Maybe Text),
    run :: !(Maybe Text)
  }
  deriving stock (Eq, Ord)

instance FromJSON Target where
  parseJSON = withObject "restrictions" \fields -> do
    guard (Keys.size fields == 4)
    target <- Target <$> fields .: "agent" <*> fields .: "repository" <*> fields .: "objective" <*> fields .: "run"
    guard (all valid (catMaybes [target.agent, target.repository, target.objective, target.run]))
    pure target

valid :: Text -> Bool
valid value = not (T.null (T.strip value)) && T.length value <= 512

data Scope = Scope
  { deployment :: !Text,
    revision :: !Word64,
    subject :: !Text,
    expires :: !UTCTime,
    operations :: !(Set Operation),
    restrictions :: !Target
  }
  deriving stock (Eq, Ord)

granted :: Scope -> Operation -> Bool
granted scope op = Set.member op scope.operations

permits :: Scope -> Operation -> Target -> Bool
permits scope op facts =
  granted scope op && all matches [(.agent), (.repository), (.objective), (.run)]
  where
    matches :: (Target -> Maybe Text) -> Bool
    matches field = maybe True (\expected -> field facts == Just expected) (field scope.restrictions)

data Entry = Entry !(InspectionCredential "operator") !Text !UTCTime !(Set Operation) !Target
  deriving stock (Eq)

instance FromJSON Entry where
  parseJSON = withObject "operator" \fields -> do
    guard (Keys.size fields == 5)
    entry@(Entry token subject _ _ _) <- Entry <$> fields .: "token" <*> fields .: "subject" <*> fields .: "expires" <*> fields .: "operations" <*> fields .: "restrictions"
    guard (valid subject && T.all (/= ',') (revealInspectionCredential token))
    pure entry

data Snapshot = Snapshot !Text !Word64 ![Entry] deriving stock (Eq)

instance FromJSON Snapshot where
  parseJSON = withObject "snapshot" \fields -> do
    guard (Keys.size fields == 3)
    snapshot@(Snapshot _ version entries) <- Snapshot <$> fields .: "deployment" <*> fields .: "revision" <*> fields .: "operators"
    let unique xs = Set.size (Set.fromList xs) == length entries
    unless (version > 0 && length entries <= 1024 && unique [revealInspectionCredential token | Entry token _ _ _ _ <- entries] && unique [subject | Entry _ subject _ _ _ <- entries]) (fail "invalid grant snapshot")
    pure snapshot

-- Retained receipt rows have no domain evidence. Root control requires
-- unrestricted receipt inspection as well as run and submission authority.
eligible :: Scope -> Bool
eligible scope = all (\op -> permits scope op (Target Nothing Nothing Nothing Nothing)) [ReadReceipt, ReadRun, Command]

validSnapshot :: InspectionSettings -> OperationsSettings -> Snapshot -> Bool
validSnapshot native settings (Snapshot deployment _ entries) =
  deployment == settings.deployment && all (\(Entry token _ _ _ _) -> revealInspectionCredential token `notElem` reserved) entries
  where
    reserved = revealInspectionCredential native.readToken : maybe [] (pure . revealInspectionCredential) native.writeToken

type Verifier = ByteString -> IO (Either Fault Scope)

fileVerifier :: InspectionSettings -> OperationsSettings -> IO Verifier
fileVerifier native settings = do
  latest <- newMVar (Nothing, Map.empty)
  let load = withBinaryFile settings.grantsFile ReadMode (\handle -> BS.hGet handle 1048577)
      verify state@(previous, retired) header = do
        bytes <- try @IOException load
        now <- getCurrentTime
        let active entries = Map.fromList [(revealInspectionCredential token, expires) | Entry token _ expires _ _ <- entries, expires > now]
            rotate snapshot@(Snapshot _ revision entries) = case previous of
              Just old@(Snapshot _ version prior)
                | old == snapshot -> Just (Map.filter (> now) retired)
                | version >= revision -> Nothing
                | otherwise -> do
                    let priorTokens = Map.union (active prior) (Map.filter (> now) retired)
                    guard (Map.size priorTokens <= 8192 && Map.disjoint priorTokens (active entries))
                    pure priorTokens
              Nothing -> Just Map.empty
        case bytes of
          Right raw
            | BS.length raw <= 1048576,
              Just snapshot@(Snapshot deployment revision entries) <- decodeStrict' raw,
              validSnapshot native settings snapshot,
              Just retained <- rotate snapshot -> do
                let matches (Entry token _ _ _ _) = constEq header ("Bearer " <> T.encodeUtf8 (revealInspectionCredential token))
                pure
                  ( (Just snapshot, retained),
                    case filter matches entries of
                      [Entry _ subject expires operations restrictions] | expires > now -> Right Scope {deployment, revision, subject, expires, operations, restrictions}
                      _ -> Left Unauthorized
                  )
          _ -> pure (state, Left Unavailable)
  pure (\header -> modifyMVar latest (\previous -> verify previous header))

authenticate :: Verifier -> [ByteString] -> IO (Either Fault Scope)
authenticate verify [header] = verify header
authenticate _ _ = pure (Left Unauthorized)

revalidate :: Verifier -> [ByteString] -> Scope -> IO (Either Fault ())
revalidate verify headers expected = do
  result <- authenticate verify headers
  pure do
    current <- result
    unless (current == expected) (Left Unauthorized)
