{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}

-- | Journaled exact-file reads for compiled Flows.
module Shikigami.Flow.RepositoryEvidence
  ( RepositoryEvidence,
    readRepositoryFile,
    EvidenceReader (..),
    ReadRequest (..),
    EvidenceAbort (..),
    validReadSite,
    runRepositoryEvidence,
  )
where

import Control.Exception (Exception)
import Data.Aeson (FromJSON, ToJSON)
import Data.Char (isAsciiLower, isDigit)
import Data.List (nub)
import Data.Text (Text)
import Data.Text qualified as Text
import Effectful (Dispatch (Dynamic), DispatchOf, Eff, Effect, IOE, liftIO, (:>))
import Effectful.Dispatch.Dynamic (interpret, send)
import Effectful.Exception qualified as Exception
import GHC.Generics (Generic)
import Keiro.Workflow (StepName (..), Workflow, currentRunGeneration, step)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Repository.Evidence

data RepositoryEvidence :: Effect where
  ReadRepositoryFile :: Text -> Text -> RepositoryEvidence m (Either EvidenceRefusal EvidenceFile)

type instance DispatchOf RepositoryEvidence = Dynamic

-- | Read a file at a stable, pack-prefixed site. The path is checked as
-- supplied and cannot select a repository, ref or local checkout.
readRepositoryFile :: (RepositoryEvidence :> es) => Text -> Text -> Eff es (Either EvidenceRefusal EvidenceFile)
readRepositoryFile site path = send (ReadRepositoryFile site path)

data ReadRequest = ReadRequest
  { generation :: !Int,
    site :: !Text,
    requestDigest :: !Text,
    rawPath :: !Text
  }

data EvidenceReader = EvidenceReader
  { pin :: !EvidencePin,
    read :: !(ReadRequest -> IO (Either EvidenceRefusal EvidenceFile))
  }

newtype EvidenceAbort = EvidenceAbort EvidenceRefusal
  deriving stock (Show)
  deriving anyclass (Exception)

data JournaledRead = JournaledRead !Text !(Either EvidenceRefusal EvidenceFile)
  deriving stock (Generic)
  deriving anyclass (FromJSON, ToJSON)

validReadSite :: Text -> Bool
validReadSite site =
  Text.length site <= 64
    && case Text.splitOn "-" site of
      first : rest -> not (null rest) && Text.all isAsciiLower first && all validPart (first : rest)
      [] -> False
  where
    validPart part = not (Text.null part) && Text.all (\c -> isAsciiLower c || isDigit c) part

runRepositoryEvidence ::
  (Workflow :> es, IOE :> es) =>
  [Text] ->
  Maybe EvidenceReader ->
  Eff (RepositoryEvidence : es) a ->
  Eff es a
runRepositoryEvidence sites reader = interpret \_ -> \case
  ReadRepositoryFile site rawPath
    | not validInventory || site `notElem` sites ->
        Exception.throwIO (EvidenceAbort InvalidSite)
    | Just service <- reader -> do
        generation <- currentRunGeneration
        let digest = versionedDigest "shikigami.repository-evidence-read/1" (service.pin, generation, site, rawPath)
        JournaledRead retained outcome <- step (StepName ("repository-evidence-" <> site)) do
          JournaledRead digest <$> liftIO (service.read ReadRequest {generation, site, requestDigest = digest, rawPath})
        if retained /= digest
          then Exception.throwIO (EvidenceAbort RequestConflict)
          else case outcome of
            Left refusal | terminalRefusal refusal -> Exception.throwIO (EvidenceAbort refusal)
            _ -> pure outcome
    | otherwise -> pure (Left EvidenceDisabled)
  where
    validInventory = length sites <= 128 && nub sites == sites && all validReadSite sites
