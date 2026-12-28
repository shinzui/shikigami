{-# LANGUAGE DataKinds #-}

module Shikigami.RepositoryEvidenceSpec (tests) where

import Control.Concurrent.Async (concurrently)
import Control.Exception (try)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Keiro.Workflow (WorkflowLeaseLost)
import Keiro.Workflow qualified as Keiro
import Keiro.Workflow.Instance (ClaimOutcome (..), claimInstance, releaseInstance)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (VerifiedIdentity), mkAgentPrincipal)
import Shikigami.Authority (allowAllForTests)
import Shikigami.Directory (Lifecycle (Active), PrincipalRecord (..), newDirectoryHandle, refreshDirectory, staticDirectorySource)
import Shikigami.Flow.RepositoryEvidence (EvidenceReader (..), ReadRequest (..))
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Repository
import Shikigami.Repository.Evidence
import Shikigami.Repository.Evidence.Runtime (EvidenceHost (..), EvidenceRun (..), admitEvidence, evidenceReader)
import Shikigami.Repository.Evidence.Store
import Shikigami.Workflow.Identity (knownWorkflowId, knownWorkflowName)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "RepositoryEvidence"
    [ testCase "an insert-once admission keeps its committed pin across a new owner" $
        withRun fixture \store first pin _ -> do
          commitAdmission store.pool first binding (Right pin) >>= (@?= Right pin)
          advanceOwner store first
          let next = first {owner = Just "new-worker"}
              other = pin {policyDigest = "different-policy"}
          lookupAdmission store.pool next.runId binding >>= (@?= Just (Right pin))
          commitAdmission store.pool next binding (Right other) >>= (@?= Right pin)
          commitAdmission store.pool next "wrong binding" (Right other) >>= (@?= Left RequestConflict)
          stale <- try @WorkflowLeaseLost (commitAdmission store.pool first binding (Right other))
          assertBool "previous owner is fenced" (either (const True) (const False) stale),
      testCase "receipt replay charges once, binds the raw request and projects metadata only" $
        withRun fixture \store fence pin path -> do
          _ <- commitAdmission store.pool fence binding (Right pin)
          let first = request "examples-first" "read-first"
              outcome = Right (file pin path 4)
          startRead store.pool fence binding pin first >>= (@?= Fresh 0 0)
          commitRead store.pool fence binding pin first (Just (EvidenceLimits 3 6 15)) outcome >>= (@?= outcome)
          startRead store.pool fence binding pin first >>= (@?= Replay outcome)
          startRead store.pool fence binding pin (first {requestDigest = "different-path", rawPath = "reviews/secret.md"}) >>= (@?= Replay (Left RequestConflict))
          startRead store.pool fence binding pin (request "examples-second" "read-second") >>= (@?= Fresh 1 4)
          projected <- right =<< runStoreIO store (runTransaction (inspectEvidenceTx fence.runId))
          case projected of
            Just (Nothing, Aeson.Object fields) -> do
              Keys.lookup "bytes" fields @?= Just (Aeson.toJSON (4 :: Int))
              Keys.lookup "files" fields @?= Just (Aeson.toJSON (1 :: Int))
              assertBool "raw body omitted" (not ("xxxx" `elem` strings (Aeson.Object fields)))
            _ -> assertFailure "expected public evidence receipt",
      testCase "concurrent distinct sites cannot overdraw the retained run-byte budget" $
        withRun fixture \store fence pin path -> do
          _ <- commitAdmission store.pool fence binding (Right pin)
          let budget = Just (EvidenceLimits 3 6 11)
              write site = commitRead store.pool fence binding pin (request site site) budget (Right (file pin path 6))
          (a, b) <- concurrently (write "examples-first") (write "examples-second")
          assertBool "one full success and one terminal byte refusal" $
            (a == Right (file pin path 6) && b == Left TotalBytesExceeded)
              || (b == Right (file pin path 6) && a == Left TotalBytesExceeded)
          startRead store.pool fence binding pin (request "examples-third" "third") >>= (@?= Replay (Left TotalBytesExceeded)),
      testCase "file-count exhaustion is distinct from per-file exhaustion" $
        withRun fixture \store fence pin path -> do
          _ <- commitAdmission store.pool fence binding (Right pin)
          let budget = Just (EvidenceLimits 1 6 15)
          commitRead store.pool fence binding pin (request "examples-first" "first") budget (Right (file pin path 6)) >>= (@?= Right (file pin path 6))
          commitRead store.pool fence binding pin (request "examples-second" "second") budget (Right (file pin path 0)) >>= (@?= Left FileCountExceeded),
      testCase "an oversized individual file has no charge or citation" $
        withRun fixture \store fence pin path -> do
          _ <- commitAdmission store.pool fence binding (Right pin)
          commitRead store.pool fence binding pin (request "examples-first" "first") (Just (EvidenceLimits 3 6 15)) (Right (file pin path 7)) >>= (@?= Left FileBytesExceeded)
          metadata <- right =<< runStoreIO store (runTransaction (inspectEvidenceTx fence.runId))
          case metadata of
            Just (Nothing, Aeson.Object fields) -> do
              Keys.lookup "files" fields @?= Just (Aeson.toJSON (0 :: Int))
              Keys.lookup "bytes" fields @?= Just (Aeson.toJSON (0 :: Int))
            _ -> assertFailure "oversized file did not retain its refusal",
      testCase "the run budget survives rotation and a reused site is distinct in the new generation" $
        withRun fixture \store fence pin path -> do
          _ <- commitAdmission store.pool fence binding (Right pin)
          let first = request "examples-first" "first-generation"
              budget = Just (EvidenceLimits 3 6 9)
          commitRead store.pool fence binding pin first budget (Right (file pin path 4)) >>= (@?= Right (file pin path 4))
          rotated <- right =<< runStoreIO store (Keiro.runWorkflow fence.workflow fence.runId (Keiro.continueAsNew () >> pure ()))
          rotated @?= Keiro.ContinuedAsNew
          advanceOwner store fence
          let next = fence {generation = 1, owner = Just "new-worker"}
              repeated = first {generation = 1, requestDigest = "next-generation"}
          startRead store.pool next binding pin repeated >>= (@?= Fresh 1 4)
          commitRead store.pool next binding pin repeated budget (Right (file pin path 5)) >>= (@?= Right (file pin path 5))
          startRead store.pool next binding pin (repeated {site = "examples-second"}) >>= (@?= Fresh 2 9),
      testCase "the site ceiling counts refusals and retains one terminal outcome" $
        withRun fixture \store fence pin _ -> do
          _ <- commitAdmission store.pool fence binding (Right pin)
          let site :: Int -> ReadRequest
              site ordinal = request ("examples-" <> Text.pack (show ordinal)) "fixture"
          mapM_ (\ordinal -> commitRead store.pool fence binding pin (site ordinal) Nothing (Left FileMissing) >>= (@?= Left FileMissing)) [1 :: Int .. 128]
          startRead store.pool fence binding pin (site 129) >>= (@?= Replay (Left SiteLimitExceeded))
          startRead store.pool fence binding pin (site 130) >>= (@?= Replay (Left SiteLimitExceeded))
          startRead store.pool fence binding pin (site 1) >>= (@?= Replay (Left FileMissing))
          metadata <- right =<< runStoreIO store (runTransaction (inspectEvidenceTx fence.runId))
          case metadata of
            Just (Nothing, Aeson.Object fields) -> case Keys.lookup "reads" fields of
              Just (Aeson.Array outcomes) -> length outcomes @?= 128
              _ -> assertFailure "missing retained read outcomes"
            _ -> assertFailure "missing run site accounting",
      testCase "current policy or grant changes prevent fresh acquisition and preserve committed reads" $
        withRun fixture \store fence pin path -> do
          principal <- right (mkAgentPrincipal "agent_evidence")
          agent <- right (mkAgentName "evidence")
          directory <- newDirectoryHandle (staticDirectorySource [PrincipalRecord (declarationCoordinate "agent_evidence") (declarationCoordinate "evidence") Active])
          _ <- right =<< refreshDirectory directory
          acquisitions <- newIORef (0 :: Int)
          let configured fileBytes includeGrant =
                case Aeson.fromJSON (settings fileBytes includeGrant) of
                  Aeson.Error err -> assertFailure err
                  Aeson.Success value ->
                    pure $
                      EvidenceHost value \_ -> do
                        modifyIORef' acquisitions (+ 1)
                        pure (Right (EvidenceProvider (const (pure (Right pin.repository.revision))) (\_ _ _ _ -> pure (Right (file pin path 4)))))
              run = EvidenceRun fence (VerifiedIdentity principal) agent "review" directory allowAllForTests
              first = request "examples-first" "read-first"
          original <- configured 6 True
          changed <- configured 5 True
          revoked <- configured 6 False
          admitted <- right =<< admitEvidence store.pool (Just original) run
          let reader host = evidenceReader store.pool (Just host) run admitted
          (reader original).read first >>= (@?= Right (file pin path 4))
          (reader changed).read first >>= (@?= Right (file pin path 4))
          (reader changed).read (request "examples-second" "second") >>= (@?= Left PolicyDenied)
          (reader revoked).read (request "examples-third" "third") >>= (@?= Left PolicyDenied)
          readIORef acquisitions >>= (@?= 2),
      testCase "admission refusal remains inspectable without a pin" $
        withRun fixture \store fence _ _ -> do
          commitAdmission store.pool fence binding (Left EvidenceDisabled) >>= (@?= Left EvidenceDisabled)
          outcome <- right =<< runStoreIO store (runTransaction (inspectEvidenceTx fence.runId))
          fmap fst outcome @?= Just (Just (refusalCode EvidenceDisabled))
          assertBool "refusal contains the projection" (isJust outcome)
    ]

withRun :: DatabaseFixture -> (KirokuStore -> RunFence -> EvidencePin -> RelativePath -> IO ()) -> IO ()
withRun fixture use =
  withShikigamiFreshDatabase fixture \connection ->
    withStore (defaultConnectionSettings connection) \store -> do
      revision <- right (mkRevision "0123456789abcdef0123456789abcdef01234567")
      path <- right (evidencePath "reviews/first.md")
      let workflow = knownWorkflowName "repository-evidence-test"
          runId = knownWorkflowId "pinned-run"
          pin = EvidencePin (RepoRef (repositoryId "mori://test/evidence") revision) "policy-digest"
      claimed <- right =<< runStoreIO store (claimInstance "initial-worker" 60 workflow runId)
      claimed @?= ClaimAcquired
      use store (RunFence workflow runId 0 (Just "initial-worker")) pin path

advanceOwner :: KirokuStore -> RunFence -> IO ()
advanceOwner store fence = do
  claimed <-
    right =<< runStoreIO store do
      releaseInstance "initial-worker" True fence.workflow fence.runId
      claimInstance "new-worker" 60 fence.workflow fence.runId
  claimed @?= ClaimAcquired

settings :: Int -> Bool -> Aeson.Value
settings fileBytes includeGrant =
  Aeson.object
    [ "repositories" .= [Aeson.object ["identity" .= repository, "source" .= ("/fixture/local-repo" :: Text)]],
      "policies" .= Aeson.object ["review" .= Aeson.object ["repository" .= repository, "ref" .= ("refs/heads/main" :: Text), "allow" .= (["reviews/"] :: [Text]), "limits" .= Aeson.object ["files" .= (3 :: Int), "fileBytes" .= fileBytes, "totalBytes" .= (15 :: Int)]]],
      "grants" .= [Aeson.object ["agent" .= ("evidence" :: Text), "principal" .= ("agent_evidence" :: Text), "policy" .= ("review" :: Text)] | includeGrant]
    ]
  where
    repository = "mori://test/evidence" :: Text

binding :: Text
binding = "exact-run-principal-agent-policy"

request :: Text -> Text -> ReadRequest
request site digest = ReadRequest 0 site digest "reviews/first.md"

file :: EvidencePin -> RelativePath -> Int -> EvidenceFile
file pin path bytes =
  EvidenceFile (mconcat (replicate bytes "x")) bytes (ContentReference pin.repository path "sha256:public-digest")

strings :: Aeson.Value -> [Text]
strings = \case
  Aeson.String value -> [value]
  Aeson.Array values -> foldMap strings values
  Aeson.Object fields -> foldMap strings fields
  _ -> []

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure
