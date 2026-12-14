{-# LANGUAGE DataKinds #-}

-- | Immutable coordinates and bounded results of repository evidence reads.
module Shikigami.Repository.Evidence
  ( EvidencePin (..),
    ContentReference (..),
    EvidenceFile (..),
    EvidenceRefusal (..),
    refusalCode,
    terminalRefusal,
    EvidenceSelector (..),
    EvidenceLimits (..),
    EvidenceRules,
    mkEvidenceRules,
    evidencePath,
    allowedPath,
    validateLimits,
    validBranch,
    validPolicyKey,
    EvidenceProvider (..),
  )
where

import Data.Aeson (FromJSON (..), ToJSON (..), Value (String), withText)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.Char (isAsciiLower, isControl, isDigit)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as UTF8
import GHC.Generics (Generic)
import Shikigami.Repository

data EvidencePin = EvidencePin
  { repository :: !RepoRef,
    policyDigest :: !Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data ContentReference = ContentReference
  { repository :: !RepoRef,
    path :: !RelativePath,
    digest :: !Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data EvidenceFile = EvidenceFile
  { content :: !Text,
    bytes :: !Int,
    reference :: !ContentReference
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data EvidenceRefusal
  = EvidenceDisabled
  | PolicyDenied
  | AuthorityDenied
  | InvalidPath
  | PathDenied
  | FileMissing
  | SymlinkRefused
  | UnsupportedContent
  | UnsupportedObjectFormat
  | SourceUnavailable
  | PinnedSourceUnavailable
  | FileCountExceeded
  | FileBytesExceeded
  | TotalBytesExceeded
  | SiteLimitExceeded
  | InvalidSite
  | RequestConflict
  deriving stock (Eq, Show, Enum, Bounded)

refusalCode :: EvidenceRefusal -> Text
refusalCode = \case
  EvidenceDisabled -> "repository-evidence-disabled"
  PolicyDenied -> "repository-evidence-policy-denied"
  AuthorityDenied -> "repository-evidence-authority-denied"
  InvalidPath -> "invalid-path"
  PathDenied -> "path-denied"
  FileMissing -> "file-missing"
  SymlinkRefused -> "symlink-refused"
  UnsupportedContent -> "unsupported-content"
  UnsupportedObjectFormat -> "unsupported-object-format"
  SourceUnavailable -> "source-unavailable"
  PinnedSourceUnavailable -> "pinned-source-unavailable"
  FileCountExceeded -> "file-count-exceeded"
  FileBytesExceeded -> "file-bytes-exceeded"
  TotalBytesExceeded -> "total-bytes-exceeded"
  SiteLimitExceeded -> "read-site-limit-exceeded"
  InvalidSite -> "invalid-read-site"
  RequestConflict -> "repository-evidence-request-conflict"

instance ToJSON EvidenceRefusal where
  toJSON = String . refusalCode

instance FromJSON EvidenceRefusal where
  parseJSON = withText "EvidenceRefusal" \code ->
    case filter ((== code) . refusalCode) [minBound .. maxBound] of
      [refusal] -> pure refusal
      _ -> fail "unknown repository evidence refusal"

terminalRefusal :: EvidenceRefusal -> Bool
terminalRefusal refusal =
  refusal `elem` [FileCountExceeded, FileBytesExceeded, TotalBytesExceeded, SiteLimitExceeded, InvalidSite, RequestConflict]

data EvidenceSelector = FixedCommit !Revision | Branch !Text
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data EvidenceLimits = EvidenceLimits
  { files :: !Int,
    fileBytes :: !Int,
    totalBytes :: !Int
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

instance FromJSON EvidenceLimits where
  parseJSON = Aeson.genericParseJSON Aeson.defaultOptions {Aeson.rejectUnknownFields = True}

validateLimits :: EvidenceLimits -> Bool
validateLimits limits =
  within 128 limits.files && within (64 * 1024) limits.fileBytes && within (4 * 1024 * 1024) limits.totalBytes
  where
    within ceilingValue value = value > 0 && value <= ceilingValue

data Rule = Exact !RelativePath | Subtree !RelativePath
  deriving stock (Eq, Show)

data EvidenceRules = EvidenceRules ![Rule] ![Rule]
  deriving stock (Eq, Show)

mkEvidenceRules :: [Text] -> [Text] -> Either EvidenceRefusal EvidenceRules
mkEvidenceRules allow deny
  | null allow || length allow > 128 || length deny > 128 = Left PolicyDenied
  | otherwise = EvidenceRules <$> traverse rule allow <*> traverse rule deny
  where
    rule raw = case Text.stripSuffix "/" raw of
      Nothing -> Exact <$> evidencePath raw
      Just base -> Subtree <$> evidencePath base

-- | Validate the spelling before constructing the shared normalized path.
evidencePath :: Text -> Either EvidenceRefusal RelativePath
evidencePath raw
  | BS.length (UTF8.encodeUtf8 raw) > 512 = Left InvalidPath
  | Text.any (\c -> isControl c || c == '\\') raw = Left InvalidPath
  | any (`elem` ["", ".", ".."]) components = Left InvalidPath
  | any ((`elem` reservedObservationComponents) . Text.toCaseFold) components = Left PathDenied
  | otherwise = either (const (Left InvalidPath)) Right (mkRelativePath raw)
  where
    components = Text.splitOn "/" raw

allowedPath :: EvidenceRules -> RelativePath -> Bool
allowedPath (EvidenceRules allow deny) path =
  not (any matches deny) && any matches allow
  where
    matches (Exact candidate) = candidate == path
    matches (Subtree parent) = (relativePathText parent <> "/") `Text.isPrefixOf` relativePathText path

validPolicyKey :: Text -> Bool
validPolicyKey key =
  not (Text.null key) && Text.length key <= 64 && Text.all (\c -> isAsciiLower c || isDigit c || c == '-') key

-- | The branch subset of Git's check-ref-format grammar. The full ref is
-- passed literally, and symbolic branch refs are refused by the host.
validBranch :: Text -> Bool
validBranch ref =
  "refs/heads/" `Text.isPrefixOf` ref
    && BS.length (UTF8.encodeUtf8 ref) <= 512
    && not (Text.isSuffixOf "." ref)
    && not (any (`Text.isInfixOf` ref) ["..", "@{"])
    && not (Text.any (\c -> isControl c || c `elem` (" ~^:?*[\\" :: String)) ref)
    && all validComponent (Text.splitOn "/" ref)
  where
    validComponent part = not (Text.null part || Text.isPrefixOf "." part || Text.isSuffixOf ".lock" part)

-- | Acquisition is separate from invocation so authority can bracket each.
-- A provider handle is scoped to exactly one approved local object database.
data EvidenceProvider = EvidenceProvider
  { resolve :: !(EvidenceSelector -> IO (Either EvidenceRefusal Revision)),
    readFile :: !(RepoRef -> RelativePath -> Int -> Int -> IO (Either EvidenceRefusal EvidenceFile))
  }
