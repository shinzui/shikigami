{-# LANGUAGE DataKinds #-}

module RepositoryEvidenceSpec (tests, evidenceLabels) where

import Control.Exception (try)
import Data.Aeson (Value (Null))
import Data.ByteString qualified as BS
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Text (Text)
import Data.Text qualified as Text
import Effectful (runEff)
import Effectful.Error.Static (runErrorNoCallStack)
import FlowPack.Examples.Body.RepositoryReview (firstReviewFile, repositoryReview, reviewSites)
import Keiro.Workflow qualified as Keiro
import Kiroku.Store.Connection (defaultConnectionSettings)
import Kiroku.Store.Effect (runStoreResource)
import Kiroku.Store.Effect.Resource (withKirokuStore)
import Kiroku.Store.Error (StoreError)
import Shibuya.Telemetry.Effect (runTracingNoop)
import Shikigami.Flow.RepositoryEvidence (EvidenceAbort (..), EvidenceReader (..), ReadRequest (..), readRepositoryFile, runRepositoryEvidence)
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Repository
import Shikigami.Repository.Evidence
import Shikigami.Repository.Evidence.Local (acquireLocalEvidence)
import Shikigami.Workflow.Identity (knownWorkflowId, knownWorkflowName)
import System.Directory (canonicalizePath, createDirectory, findExecutable)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createSymbolicLink)
import System.Process (callProcess, readProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "RepositoryEvidence"
    [ testCase "compiled evidence read journals raw committed text, length and SHA-256" $
        withSource \service pin ->
          withShikigamiFreshDatabase fixture \connection -> do
            let name = knownWorkflowName "examples.repository-evidence"
                runId = knownWorkflowId "read-pinned-file"
            result <-
              runEff
                . runTracingNoop
                . runErrorNoCallStack @StoreError
                . withKirokuStore (defaultConnectionSettings connection)
                . runStoreResource
                $ Keiro.runWorkflowWith Keiro.defaultWorkflowRunOptions name runId (runRepositoryEvidence reviewSites (Just service) firstReviewFile)
            path <- right (evidencePath "reviews/first.md")
            result @?= Right (Keiro.Completed (Right (EvidenceFile "one\n" 4 (ContentReference pin.repository path "sha256:2c8b08da5ce60398e1f19af0e5dccc744df274b826abe585eaba68c525434806")))),
      testCase "literal paths refuse symlinks, binary data and traversal while empty files count" $
        withSource \service _ -> do
          let readFileAt path = service.read (ReadRequest 0 "examples-review-first" "fixture" path)
          mapM_
            (\(path, refusal) -> readFileAt path >>= (@?= Left refusal))
            [ ("reviews/unknown.md", FileMissing),
              ("reviews/raw/private.md", PathDenied),
              ("reviews/raw/unknown.md", PathDenied),
              ("reviews-private/first.md", PathDenied),
              ("/reviews/first.md", InvalidPath),
              ("reviews/../first.md", InvalidPath),
              ("reviews//first.md", InvalidPath),
              ("reviews/./first.md", InvalidPath),
              ("reviews/.git/config", PathDenied),
              ("reviews/link.md", SymlinkRefused),
              ("reviews/symlink-parent/first.md", SymlinkRefused),
              ("reviews/binary.md", UnsupportedContent),
              ("reviews/invalid.md", UnsupportedContent)
            ]
          let digest = "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
          file <- right =<< readFileAt "reviews/empty.md"
          file.content @?= ""
          file.bytes @?= 0
          file.reference.digest @?= digest,
      testCase "an already journaled site rejects a different raw path before exposing its old body" $
        withSource \provider _ ->
          withShikigamiFreshDatabase fixture \connection -> do
            calls <- newIORef (0 :: Int)
            let name = knownWorkflowName "examples.repository-evidence"
                runId = knownWorkflowId "request-binding"
                service = provider {read = \request -> modifyIORef' calls (+ 1) >> provider.read request}
                drive path =
                  runEff
                    . runTracingNoop
                    . runErrorNoCallStack @StoreError
                    . withKirokuStore (defaultConnectionSettings connection)
                    . runStoreResource
                    $ Keiro.runWorkflowWith Keiro.defaultWorkflowRunOptions name runId
                      . runRepositoryEvidence reviewSites (Just service)
                    $ do
                      _ <- readRepositoryFile "examples-review-first" path
                      Keiro.awaitStep (Keiro.StepName "park") (pure ()) >>= \() -> pure ()
            drive "reviews/first.md" >>= (@?= Right Keiro.Suspended)
            rejected <- try @EvidenceAbort (drive "reviews/second.md")
            case rejected of
              Left (EvidenceAbort RequestConflict) -> pure ()
              _ -> assertFailure "journal replay accepted a different path"
            readIORef calls >>= (@?= 1)
    ]

evidenceLabels :: DatabaseFixture -> IO (Set Text)
evidenceLabels fixture =
  withSource \service _ ->
    withShikigamiFreshDatabase fixture \connection -> do
      let name = knownWorkflowName "examples.repository-evidence"
          runId = knownWorkflowId "repository-review-labels"
      result <-
        runEff
          . runTracingNoop
          . runErrorNoCallStack @StoreError
          . withKirokuStore (defaultConnectionSettings connection)
          . runStoreResource
          $ do
            _ <- Keiro.runWorkflowWith Keiro.defaultWorkflowRunOptions name runId (runRepositoryEvidence reviewSites (Just service) (repositoryReview Null))
            Keiro.loadStepIndex name runId 0
      Map.keysSet . Map.filterWithKey (\label _ -> not (Text.isPrefixOf "__" label)) <$> right result

withSource :: (EvidenceReader -> EvidencePin -> IO a) -> IO a
withSource use =
  withSystemTempDirectory "shikigami-repository-evidence" \directory -> do
    root <- canonicalizePath directory
    git <- findExecutable "git" >>= maybe (fail "Git is required by the evidence fixture") pure
    let command args = callProcess git (["-C", root] <> args)
        reviews = root </> "reviews"
    command ["init", "-q", "-b", "main"]
    createDirectory reviews
    createDirectory (reviews </> "raw")
    writeFile (reviews </> "first.md") "one\n"
    writeFile (reviews </> "second.md") "four\n"
    writeFile (reviews </> "third.md") "three\n"
    writeFile (reviews </> "raw" </> "private.md") "excluded sentinel"
    writeFile (reviews </> "empty.md") ""
    BS.writeFile (reviews </> "binary.md") "\NUL"
    BS.writeFile (reviews </> "invalid.md") (BS.singleton 255)
    createSymbolicLink "first.md" (reviews </> "link.md")
    createSymbolicLink "." (reviews </> "symlink-parent")
    command ["add", "--", "reviews"]
    command ["-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null", "-c", "user.name=Evidence", "-c", "user.email=evidence@example.test", "commit", "-qm", "committed evidence"]
    revision <- right . mkRevision . Text.strip . Text.pack =<< readProcess git ["-C", root, "rev-parse", "HEAD"] ""
    writeFile (reviews </> "first.md") "uncommitted sentinel\n"
    provider <- right =<< acquireLocalEvidence git root
    verified <- right =<< provider.resolve (FixedCommit revision)
    provider.resolve (Branch "refs/heads/main") >>= (@?= Right verified)
    rules <- right (mkEvidenceRules ["reviews/"] ["reviews/raw/"])
    let pin = EvidencePin (RepoRef (repositoryId "mori://fixture/evidence") verified) "fixed-evidence-policy"
        readAt request = case evidencePath request.rawPath of
          Left refusal -> pure (Left refusal)
          Right path
            | allowedPath rules path -> provider.readFile pin.repository path 6 15
            | otherwise -> pure (Left PathDenied)
    missing <- right (mkRevision "0000000000000000000000000000000000000000")
    firstPath <- right (evidencePath "reviews/first.md")
    provider.readFile (pin.repository {revision = missing}) firstPath 6 15 >>= (@?= Left PinnedSourceUnavailable)
    use (EvidenceReader pin readAt) pin

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure
